#!/usr/bin/env python3
"""Clone extra public GitHub repositories beside the plugin checkout.

Usage:
  checkout-extra-repos.py <plugin-root> <extra-checkouts> [working-directory]

Each extra-checkouts entry is one of:
  owner/repo
  owner/repo@ref
  owner/repo@ref:path
  owner/repo:path

Entries are separated by commas or newlines. When path is omitted, the
repository is cloned beside the working directory, so ../<repo> resolves
from the directory that runs the build. Relative paths are resolved from
plugin-root. working-directory is relative to plugin-root and defaults to .
"""
from __future__ import annotations

import base64
import os
import re
import shutil
import subprocess
import sys
from pathlib import Path

ENTRY_RE = re.compile(
    r"^(?P<owner>[A-Za-z0-9_.-]+)/(?P<repo>[A-Za-z0-9_.-]+)"
    r"(?:@(?P<ref>[^:]+))?"
    r"(?::(?P<path>.+))?$"
)
SHA_RE = re.compile(r"^[0-9a-fA-F]{7,40}$")


def fail(message: str) -> None:
    print(f"::error::{message}", file=sys.stderr)
    print(f"ERROR: {message}", file=sys.stderr)
    raise SystemExit(1)


def parse_entries(raw: str) -> list[tuple[str, str, str | None, str | None]]:
    entries: list[tuple[str, str, str | None, str | None]] = []
    for chunk in re.split(r"[\n,]+", raw):
        item = chunk.strip()
        if not item:
            continue
        match = ENTRY_RE.fullmatch(item)
        if not match:
            fail(
                "Invalid extra-checkouts entry "
                f"{item!r}. Use owner/repo, owner/repo@ref, owner/repo:path, "
                "or owner/repo@ref:path."
            )
        owner = match.group("owner")
        repo = match.group("repo")
        ref = match.group("ref")
        path = match.group("path")
        if ref is not None:
            ref = ref.strip()
            if not ref:
                fail(f"extra-checkouts entry {item!r} has an empty ref.")
        if path is not None:
            path = path.strip()
            if not path:
                fail(f"extra-checkouts entry {item!r} has an empty path.")
        entries.append((owner, repo, ref, path))
    return entries


def resolve_working_directory(plugin_root: Path, working_directory: str) -> Path:
    relative = working_directory.strip() or "."
    candidate = Path(relative)
    if candidate.is_absolute():
        fail(f"working-directory {working_directory!r} must be relative to the plugin repository root.")
    resolved = (plugin_root / candidate).resolve()
    try:
        resolved.relative_to(plugin_root)
    except ValueError:
        fail(f"working-directory {working_directory!r} is outside the plugin repository.")
    if not resolved.is_dir():
        fail(f"working-directory does not exist: {resolved}")
    return resolved


def resolve_destination(
    plugin_root: Path,
    working_directory: Path,
    repo: str,
    path: str | None,
) -> Path:
    if path is None:
        destination = working_directory.parent / repo
    else:
        candidate = Path(path)
        if candidate.is_absolute():
            fail(f"extra-checkouts path {path!r} must be relative to the plugin repository root.")
        destination = plugin_root / candidate
    return destination.resolve()


def ensure_inside_workspace(destination: Path, workspace: Path) -> None:
    try:
        destination.relative_to(workspace)
    except ValueError:
        fail(
            f"Extra checkout destination {destination} is outside GITHUB_WORKSPACE "
            f"({workspace}). Check the plugin repository into a workspace subdirectory "
            "so sibling paths stay on the runner."
        )


def git_env(token: str | None) -> dict[str, str]:
    env = os.environ.copy()
    env["GIT_TERMINAL_PROMPT"] = "0"
    if token:
        # GitHub git HTTPS accepts Basic x-access-token credentials, not Bearer.
        basic = base64.b64encode(f"x-access-token:{token}".encode("utf-8")).decode("ascii")
        env["GIT_CONFIG_COUNT"] = "1"
        env["GIT_CONFIG_KEY_0"] = "http.https://github.com/.extraheader"
        env["GIT_CONFIG_VALUE_0"] = f"AUTHORIZATION: basic {basic}"
        env["EXTRA_CHECKOUT_TOKEN"] = token
        env["EXTRA_CHECKOUT_BASIC"] = basic
    return env


def scrub(text: str, env: dict[str, str]) -> str:
    cleaned = text
    for key in ("EXTRA_CHECKOUT_TOKEN", "EXTRA_CHECKOUT_BASIC"):
        secret = env.get(key)
        if secret:
            cleaned = cleaned.replace(secret, "[redacted]")
    return cleaned


def run_git(args: list[str], env: dict[str, str], cwd: Path | None = None) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["git", *args],
        cwd=cwd,
        env=env,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.PIPE,
        check=False,
    )


def git_detail(result: subprocess.CompletedProcess[str], env: dict[str, str]) -> str:
    return scrub((result.stderr or result.stdout).strip(), env)


def clone_repo(owner: str, repo: str, ref: str | None, destination: Path, env: dict[str, str]) -> None:
    url = f"https://github.com/{owner}/{repo}.git"
    destination.parent.mkdir(parents=True, exist_ok=True)
    if destination.exists():
        fail(f"Extra checkout destination already exists: {destination}")

    clone_args = ["clone", "--depth", "1"]
    if ref:
        clone_args.extend(["--branch", ref])
    clone_args.extend([url, str(destination)])
    cloned = run_git(clone_args, env)
    if cloned.returncode == 0:
        return

    if destination.exists():
        # A failed --branch clone can leave a partial directory behind.
        shutil.rmtree(destination)

    if not ref:
        fail(f"Failed to clone {owner}/{repo}: {git_detail(cloned, env)}")

    if SHA_RE.fullmatch(ref):
        # Abbreviated SHAs are not remote refs. Fetch full history, then check out.
        fallback = run_git(["clone", url, str(destination)], env)
        if fallback.returncode != 0:
            fail(f"Failed to clone {owner}/{repo}: {git_detail(fallback, env) or git_detail(cloned, env)}")
        checked_out = run_git(["checkout", "--detach", ref], env, cwd=destination)
        if checked_out.returncode != 0:
            fail(f"Failed to check out {owner}/{repo}@{ref}: {git_detail(checked_out, env)}")
        return

    # Full SHAs and some refs cannot be cloned with --branch. Fetch the ref after a default clone.
    fallback = run_git(["clone", "--depth", "1", url, str(destination)], env)
    if fallback.returncode != 0:
        fail(f"Failed to clone {owner}/{repo}: {git_detail(fallback, env) or git_detail(cloned, env)}")

    fetched = run_git(["fetch", "--depth", "1", "origin", ref], env, cwd=destination)
    if fetched.returncode != 0:
        fail(f"Failed to fetch {owner}/{repo}@{ref}: {git_detail(fetched, env)}")

    checked_out = run_git(["checkout", "--detach", "FETCH_HEAD"], env, cwd=destination)
    if checked_out.returncode != 0:
        fail(f"Failed to check out {owner}/{repo}@{ref}: {git_detail(checked_out, env)}")


def current_sha(destination: Path, env: dict[str, str]) -> str:
    result = run_git(["rev-parse", "HEAD"], env, cwd=destination)
    if result.returncode != 0:
        return "unknown"
    return result.stdout.strip()


def main() -> None:
    if len(sys.argv) not in {3, 4}:
        fail("Usage: checkout-extra-repos.py <plugin-root> <extra-checkouts> [working-directory]")

    plugin_root = Path(sys.argv[1]).resolve()
    raw = sys.argv[2]
    working_directory_input = sys.argv[3] if len(sys.argv) == 4 else "."
    if not plugin_root.is_dir():
        fail(f"Plugin root does not exist: {plugin_root}")

    workspace = Path(os.environ.get("GITHUB_WORKSPACE") or plugin_root.parent).resolve()
    working_directory = resolve_working_directory(plugin_root, working_directory_input)
    entries = parse_entries(raw)
    if not entries:
        print("No extra repositories to check out.")
        return

    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or None
    env = git_env(token)
    print(
        f"Checking out {len(entries)} extra repositor{'y' if len(entries) == 1 else 'ies'} "
        f"beside {working_directory}"
    )

    seen: set[Path] = set()
    for owner, repo, ref, path in entries:
        destination = resolve_destination(plugin_root, working_directory, repo, path)
        ensure_inside_workspace(destination, workspace)
        if destination == plugin_root or destination == working_directory:
            fail(f"Extra checkout destination {destination} overlaps the plugin repository.")
        if working_directory in destination.parents or destination in working_directory.parents:
            fail(f"Extra checkout destination {destination} overlaps the plugin working directory.")
        if destination in seen:
            fail(f"Duplicate extra checkout destination: {destination}")
        seen.add(destination)

        label = f"{owner}/{repo}" + (f"@{ref}" if ref else "")
        print(f"Cloning {label} into {destination}")
        clone_repo(owner, repo, ref, destination, env)
        print(f"Checked out {label} at {current_sha(destination, env)}")


if __name__ == "__main__":
    main()
