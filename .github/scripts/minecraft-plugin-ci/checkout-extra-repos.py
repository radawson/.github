#!/usr/bin/env python3
"""Clone extra public GitHub repositories beside the plugin checkout.

Usage:
  checkout-extra-repos.py <plugin-root> <extra-checkouts>

Each extra-checkouts entry is one of:
  owner/repo
  owner/repo@ref
  owner/repo@ref:path
  owner/repo:path

Entries are separated by commas or newlines. When path is omitted, the
repository is cloned to <plugin-root>/../<repo>, so ../<repo> resolves from
the plugin working directory. Relative paths are resolved from plugin-root.
"""
from __future__ import annotations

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


def resolve_destination(plugin_root: Path, repo: str, path: str | None) -> Path:
    if path is None:
        destination = plugin_root.parent / repo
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
        env["GIT_CONFIG_COUNT"] = "1"
        env["GIT_CONFIG_KEY_0"] = "http.https://github.com/.extraheader"
        env["GIT_CONFIG_VALUE_0"] = f"AUTHORIZATION: bearer {token}"
    return env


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
        detail = (cloned.stderr or cloned.stdout).strip()
        fail(f"Failed to clone {owner}/{repo}: {detail}")

    # SHAs and some refs cannot be cloned with --branch. Fetch the ref after a default clone.
    fallback = run_git(["clone", "--depth", "1", url, str(destination)], env)
    if fallback.returncode != 0:
        detail = (fallback.stderr or fallback.stdout or cloned.stderr).strip()
        fail(f"Failed to clone {owner}/{repo}: {detail}")

    fetched = run_git(["fetch", "--depth", "1", "origin", ref], env, cwd=destination)
    if fetched.returncode != 0:
        detail = (fetched.stderr or fetched.stdout).strip()
        fail(f"Failed to fetch {owner}/{repo}@{ref}: {detail}")

    checked_out = run_git(["checkout", "--detach", "FETCH_HEAD"], env, cwd=destination)
    if checked_out.returncode != 0:
        detail = (checked_out.stderr or checked_out.stdout).strip()
        fail(f"Failed to check out {owner}/{repo}@{ref}: {detail}")


def current_sha(destination: Path, env: dict[str, str]) -> str:
    result = run_git(["rev-parse", "HEAD"], env, cwd=destination)
    if result.returncode != 0:
        return "unknown"
    return result.stdout.strip()


def main() -> None:
    if len(sys.argv) != 3:
        fail("Usage: checkout-extra-repos.py <plugin-root> <extra-checkouts>")

    plugin_root = Path(sys.argv[1]).resolve()
    raw = sys.argv[2]
    if not plugin_root.is_dir():
        fail(f"Plugin root does not exist: {plugin_root}")

    workspace = Path(os.environ.get("GITHUB_WORKSPACE") or plugin_root.parent).resolve()
    entries = parse_entries(raw)
    if not entries:
        print("No extra repositories to check out.")
        return

    token = os.environ.get("GITHUB_TOKEN") or os.environ.get("GH_TOKEN") or None
    env = git_env(token)
    print(f"Checking out {len(entries)} extra repositor{'y' if len(entries) == 1 else 'ies'} beside {plugin_root}")

    seen: set[Path] = set()
    for owner, repo, ref, path in entries:
        destination = resolve_destination(plugin_root, repo, path)
        ensure_inside_workspace(destination, workspace)
        if destination == plugin_root or plugin_root in destination.parents:
            fail(f"Extra checkout destination {destination} overlaps the plugin repository.")
        if destination in seen:
            fail(f"Duplicate extra checkout destination: {destination}")
        seen.add(destination)

        label = f"{owner}/{repo}" + (f"@{ref}" if ref else "")
        print(f"Cloning {label} into {destination}")
        clone_repo(owner, repo, ref, destination, env)
        print(f"Checked out {label} at {current_sha(destination, env)}")


if __name__ == "__main__":
    main()
