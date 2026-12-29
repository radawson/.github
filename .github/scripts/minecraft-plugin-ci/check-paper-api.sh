#!/usr/bin/env bash
# Verify that a project resolves io.papermc.paper:paper-api at the expected version.
# Usage: check-paper-api.sh <gradle|maven> <paper-api-version>
#
# Exit codes:
#   0  matching Paper API found, or no Paper API dependency found (warning)
#   1  Paper API found but no resolved version matches, or resolution failed
set -euo pipefail

tool="${1:-}"
expected="${2:-}"

if [[ "$tool" != "gradle" && "$tool" != "maven" ]]; then
  echo "Usage: check-paper-api.sh <gradle|maven> <paper-api-version>" >&2
  exit 1
fi
if [[ -z "$expected" ]]; then
  echo "paper-api-version is required." >&2
  exit 1
fi

workdir="$(pwd)"
report_dir="${RUNNER_TEMP:-/tmp}/paper-api-check"
mkdir -p "$report_dir"
found_file="$report_dir/found-versions.txt"
: > "$found_file"

warn() {
  local message="$1"
  echo "::warning::$message"
  echo "WARNING: $message"
}

fail() {
  local message="$1"
  echo "::error::$message"
  echo "ERROR: $message" >&2
  exit 1
}

gradle_cmd() {
  if [[ -f gradlew ]]; then
    chmod +x gradlew
    echo ./gradlew
  elif command -v gradle >/dev/null 2>&1; then
    echo gradle
  else
    fail "Gradle Paper API check requested, but neither ./gradlew nor a system gradle command is available."
  fi
}

maven_cmd() {
  if [[ -f mvnw ]]; then
    chmod +x mvnw
    echo ./mvnw
  elif command -v mvn >/dev/null 2>&1; then
    echo mvn
  else
    fail "Maven Paper API check requested, but neither ./mvnw nor a system mvn command is available."
  fi
}

# Record unique resolved versions from dependency output.
record_versions_from_output() {
  local output_file="$1"
  python3 - "$output_file" "$found_file" <<'PY'
import re
import sys

src, dest = sys.argv[1], sys.argv[2]
text = open(src, encoding="utf-8", errors="replace").read()
versions = []
coord = re.compile(
    r"io\.papermc\.paper:paper-api:(?:jar:)?([^\s:]+)(?::[^\s]+)?"
)

for line in text.splitlines():
    if "io.papermc.paper:paper-api:" not in line:
        continue
    # Gradle conflict lines look like: paper-api:requested -> resolved
    # Only the resolved version is authoritative.
    if "->" in line:
        resolved = line.split("->", 1)[1].strip().split()[0]
        versions.append(resolved)
        continue
    for match in coord.finditer(line):
        versions.append(match.group(1))

cleaned = []
seen = set()
for raw in versions:
    version = raw.strip().strip("{}")
    version = version.split(" ")[0]
    if version.startswith("{") or version in {"FAILED", "(n)"}:
        continue
    if ":" in version:
        # leftover Maven coordinates
        continue
    if version not in seen:
        seen.add(version)
        cleaned.append(version)

with open(dest, "a", encoding="utf-8") as fh:
    for version in cleaned:
        fh.write(version + "\n")
PY
}

version_matches() {
  local version="$1"
  local prefix="$2"
  python3 - "$version" "$prefix" <<'PY'
import sys
version, prefix = sys.argv[1], sys.argv[2]
if version == prefix:
    sys.exit(0)
if version.startswith(prefix) and len(version) > len(prefix) and version[len(prefix)] in ".+-_":
    sys.exit(0)
sys.exit(1)
PY
}

collect_gradle() {
  local gradle
  gradle="$(gradle_cmd)"
  local projects_out="$report_dir/gradle-projects.txt"
  if ! "$gradle" -q projects --console=plain >"$projects_out" 2>"$report_dir/gradle-projects.err"; then
    echo "Gradle project listing failed:" >&2
    cat "$report_dir/gradle-projects.err" >&2 || true
    fail "Could not list Gradle projects while checking the Paper API dependency."
  fi

  local -a projects=(":")
  while IFS= read -r line; do
    if [[ "$line" =~ Project\ \'(:[^\']+)\' ]]; then
      projects+=("${BASH_REMATCH[1]}")
    fi
  done < "$projects_out"

  echo "Gradle projects to inspect: ${projects[*]}"

  local project
  local failed=0
  for project in "${projects[@]}"; do
    local task="dependencies"
    if [[ "$project" != ":" ]]; then
      task="${project}:dependencies"
    fi
    local project_slug="${project#:}"
    project_slug="${project_slug//\//_}"
    local out="$report_dir/gradle-${project_slug:-root}.txt"
    echo "Resolving Gradle dependencies for project ${project}"
    if ! "$gradle" -q "$task" --console=plain >"$out" 2>"$out.err"; then
      echo "Dependency resolution failed for Gradle project ${project}:" >&2
      cat "$out.err" >&2 || true
      failed=1
      continue
    fi
    record_versions_from_output "$out"
  done

  if [[ "$failed" -eq 1 && ! -s "$found_file" ]]; then
    fail "Gradle dependency resolution failed before any io.papermc.paper:paper-api dependency could be verified."
  fi
  if [[ "$failed" -eq 1 ]]; then
    warn "Some Gradle projects failed dependency resolution. Paper API versions were taken from the projects that resolved."
  fi
}

collect_maven() {
  local mvn
  mvn="$(maven_cmd)"
  local reactor_out="$report_dir/maven-reactor.txt"

  echo "Resolving Maven dependencies for the full reactor"
  if "$mvn" -B dependency:tree -Dincludes=io.papermc.paper:paper-api -DoutputType=text >"$reactor_out" 2>"$reactor_out.err"; then
    record_versions_from_output "$reactor_out"
    # Also keep the unfiltered tree in case includes hid a resolved version format.
    return 0
  fi

  echo "Full Maven reactor dependency tree failed; retrying each module independently."
  cat "$reactor_out" >&2 || true
  cat "$reactor_out.err" >&2 || true

  local failed=0
  local resolved_any=0
  while IFS= read -r -d '' pom; do
    local module_dir
    local out
    module_dir="$(dirname "$pom")"
    local module_slug
    module_slug="$(echo "$module_dir" | tr '/.' '__')"
    out="$report_dir/maven-${module_slug}.txt"
    echo "Resolving Maven dependencies in ${module_dir}"
    if "$mvn" -B -f "$pom" dependency:tree -Dincludes=io.papermc.paper:paper-api -DoutputType=text >"$out" 2>"$out.err"; then
      resolved_any=1
      record_versions_from_output "$out"
    else
      echo "Dependency resolution failed for Maven module ${module_dir}:" >&2
      cat "$out.err" >&2 || true
      failed=1
    fi
  done < <(find . -name pom.xml ! -path '*/target/*' ! -path './.radawson-github-ci/*' -print0)

  if [[ "$resolved_any" -eq 0 ]]; then
    fail "Maven dependency resolution failed in every module, so the Paper API version could not be verified."
  fi
  if [[ "$failed" -eq 1 && ! -s "$found_file" ]]; then
    fail "Maven dependency resolution failed in one or more modules before any io.papermc.paper:paper-api dependency could be verified."
  fi
  if [[ "$failed" -eq 1 ]]; then
    warn "Some Maven modules failed dependency resolution. Paper API versions were taken from the modules that resolved."
  fi
}

if [[ "$tool" == "gradle" ]]; then
  collect_gradle
else
  collect_maven
fi

mapfile -t versions < <(awk 'NF && !seen[$0]++' "$found_file")

if [[ "${#versions[@]}" -eq 0 ]]; then
  warn "No io.papermc.paper:paper-api dependency was found in ${workdir}. Skipping Paper API version check."
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
      echo "## Paper API check"
      echo
      echo "No \`io.papermc.paper:paper-api\` dependency was found. This is a warning, not a failure."
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi

echo "Resolved Paper API versions:"
printf '  - %s\n' "${versions[@]}"

matched=()
unmatched=()
for version in "${versions[@]}"; do
  if version_matches "$version" "$expected"; then
    matched+=("$version")
  else
    unmatched+=("$version")
  fi
done

if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo "## Paper API check"
    echo
    echo "Expected version prefix: \`$expected\`"
    echo
    echo "Resolved \`io.papermc.paper:paper-api\` versions:"
    for version in "${versions[@]}"; do
      echo "- \`$version\`"
    done
  } >> "$GITHUB_STEP_SUMMARY"
fi

if [[ "${#matched[@]}" -eq 0 ]]; then
  fail "Resolved Paper API version(s) (${versions[*]}) do not start with expected paper-api-version '${expected}'."
fi

echo "Paper API check passed. Matching version(s): ${matched[*]}"
if [[ "${#unmatched[@]}" -gt 0 ]]; then
  warn "Additional Paper API version(s) were resolved that do not start with '${expected}': ${unmatched[*]}"
fi
if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
  {
    echo
    echo "Result: matching Paper API version found."
  } >> "$GITHUB_STEP_SUMMARY"
fi
