#!/usr/bin/env bash
# Copy built plugin jars into a staging directory for artifact upload.
# Usage: collect-jars.sh <gradle|maven> <destination-directory>
set -euo pipefail

tool="${1:-}"
dest="${2:-}"

if [[ "$tool" != "gradle" && "$tool" != "maven" ]]; then
  echo "Usage: collect-jars.sh <gradle|maven> <destination-directory>" >&2
  exit 1
fi
if [[ -z "$dest" ]]; then
  echo "Destination directory is required." >&2
  exit 1
fi

mkdir -p "$dest"

is_excluded_jar() {
  local name="$1"
  case "$name" in
    *-sources.jar|*-javadoc.jar|*-tests.jar) return 0 ;;
    original-*.jar) return 0 ;;
    *) return 1 ;;
  esac
}

copied=0
if [[ "$tool" == "gradle" ]]; then
  while IFS= read -r -d '' jar; do
    base="$(basename "$jar")"
    if is_excluded_jar "$base"; then
      continue
    fi
    rel="${jar#./}"
    target="$dest/${rel//\//__}"
    cp "$jar" "$target"
    copied=$((copied + 1))
    echo "Collected $rel"
  done < <(find . -type f -path '*/build/libs/*.jar' ! -path './.radawson-github-ci/*' -print0)
else
  while IFS= read -r -d '' jar; do
    base="$(basename "$jar")"
    if is_excluded_jar "$base"; then
      continue
    fi
    rel="${jar#./}"
    target="$dest/${rel//\//__}"
    cp "$jar" "$target"
    copied=$((copied + 1))
    echo "Collected $rel"
  done < <(find . -type f -path '*/target/*.jar' ! -path '*/target/*/*' ! -path './.radawson-github-ci/*' -print0)
fi

if [[ "$copied" -eq 0 ]]; then
  echo "No built jars were found to upload."
  exit 0
fi

echo "Collected $copied jar(s) into $dest"
