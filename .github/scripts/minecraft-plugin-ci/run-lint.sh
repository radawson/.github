#!/usr/bin/env bash
# Report-only Java lint using the shared Checkstyle config.
# Usage: run-lint.sh <checkstyle-config-path>
# Always exits 0 so lint findings never fail CI.
set -uo pipefail

config="${1:-}"
if [[ -z "$config" || ! -f "$config" ]]; then
  echo "::warning::Shared Checkstyle config was not found; skipping lint."
  exit 0
fi

CHECKSTYLE_VERSION="${CHECKSTYLE_VERSION:-14.6.0}"
cache_dir="${RUNNER_TEMP:-/tmp}/checkstyle"
mkdir -p "$cache_dir"
jar="$cache_dir/checkstyle-${CHECKSTYLE_VERSION}-all.jar"
report_dir="$cache_dir/reports"
file_list="$cache_dir/java-files.txt"
rm -rf "$report_dir"
mkdir -p "$report_dir"

if [[ ! -f "$jar" ]]; then
  url="https://github.com/checkstyle/checkstyle/releases/download/checkstyle-${CHECKSTYLE_VERSION}/checkstyle-${CHECKSTYLE_VERSION}-all.jar"
  echo "Downloading Checkstyle ${CHECKSTYLE_VERSION}"
  if ! curl -fsSL "$url" -o "$jar"; then
    echo "::warning::Could not download Checkstyle ${CHECKSTYLE_VERSION}; skipping lint."
    exit 0
  fi
fi

find . -type f -name '*.java' \
  ! -path '*/build/*' \
  ! -path '*/target/*' \
  ! -path '*/.gradle/*' \
  ! -path '*/.git/*' \
  ! -path './.radawson-github-ci/*' \
  | sort > "$file_list"

file_count="$(wc -l < "$file_list" | tr -d ' ')"
if [[ "$file_count" -eq 0 ]]; then
  echo "No Java sources found to lint."
  if [[ -n "${GITHUB_STEP_SUMMARY:-}" ]]; then
    {
      echo "## Lint report"
      echo
      echo "No Java sources were found."
    } >> "$GITHUB_STEP_SUMMARY"
  fi
  exit 0
fi

echo "Running Checkstyle on ${file_count} Java file(s)"
batch=0
batch_files=()
flush_batch() {
  if [[ "${#batch_files[@]}" -eq 0 ]]; then
    return 0
  fi
  batch=$((batch + 1))
  # Checkstyle returns non-zero when it finds issues. Lint is report-only.
  java -jar "$jar" -c "$config" -f xml -o "$report_dir/batch-${batch}.xml" "${batch_files[@]}" || true
  batch_files=()
}

while IFS= read -r java_file; do
  batch_files+=("$java_file")
  if [[ "${#batch_files[@]}" -ge 80 ]]; then
    flush_batch
  fi
done < "$file_list"
flush_batch

python3 - "$report_dir" <<'PY'
import glob
import os
import sys
import xml.etree.ElementTree as ET

report_dir = sys.argv[1]
findings = []
for report in sorted(glob.glob(os.path.join(report_dir, "batch-*.xml"))):
    try:
        root = ET.parse(report).getroot()
    except ET.ParseError:
        continue
    for file_node in root.findall("file"):
        path = file_node.get("name") or ""
        rel = os.path.relpath(path) if path else ""
        for error in file_node.findall("error"):
            findings.append({
                "file": rel.replace("\\", "/"),
                "line": error.get("line") or "1",
                "column": error.get("column") or "1",
                "severity": error.get("severity") or "warning",
                "source": error.get("source") or "checkstyle",
                "message": error.get("message") or "Checkstyle finding",
            })

def escape(value: str) -> str:
    return (
        value.replace("%", "%25")
        .replace("\r", "%0D")
        .replace("\n", "%0A")
    )

print(f"Checkstyle reported {len(findings)} finding(s).")
# GitHub caps annotations; keep the rest in the job summary.
for finding in findings[:50]:
    print(
        f"::warning file={finding['file']},line={finding['line']},col={finding['column']},"
        f"title=Checkstyle::{escape(finding['message'])}"
    )

summary_path = os.environ.get("GITHUB_STEP_SUMMARY")
if summary_path:
    with open(summary_path, "a", encoding="utf-8") as fh:
        fh.write("## Lint report\n\n")
        fh.write("Checkstyle ran in report-only mode and does not fail the workflow.\n\n")
        fh.write(f"Findings: **{len(findings)}**\n\n")
        if findings:
            fh.write("| File | Line | Rule | Message |\n")
            fh.write("| --- | ---: | --- | --- |\n")
            for finding in findings[:200]:
                rule = finding["source"].rsplit(".", 1)[-1]
                message = finding["message"].replace("|", "\\|")
                fh.write(
                    f"| `{finding['file']}` | {finding['line']} | `{rule}` | {message} |\n"
                )
            if len(findings) > 200:
                fh.write(f"\nShowing 200 of {len(findings)} findings.\n")
        else:
            fh.write("No Checkstyle findings.\n")
PY

exit 0
