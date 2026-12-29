#!/usr/bin/env bash
# Compile and test a Gradle or Maven plugin project.
# Usage: run-build.sh <gradle|maven> [extra build args...]
set -euo pipefail

tool="${1:-}"
shift || true

if [[ "$tool" != "gradle" && "$tool" != "maven" ]]; then
  echo "Usage: run-build.sh <gradle|maven> [extra build args...]" >&2
  exit 1
fi

if [[ "$tool" == "gradle" ]]; then
  if [[ -f gradlew ]]; then
    chmod +x gradlew
    cmd=(./gradlew)
  elif command -v gradle >/dev/null 2>&1; then
    cmd=(gradle)
  else
    echo "Gradle build requested, but neither ./gradlew nor a system gradle command is available." >&2
    exit 1
  fi
  echo "Running: ${cmd[*]} build $*"
  "${cmd[@]}" build "$@"
else
  if [[ -f mvnw ]]; then
    chmod +x mvnw
    cmd=(./mvnw)
  elif command -v mvn >/dev/null 2>&1; then
    cmd=(mvn)
  else
    echo "Maven build requested, but neither ./mvnw nor a system mvn command is available." >&2
    exit 1
  fi
  echo "Running: ${cmd[*]} -B verify $*"
  "${cmd[@]}" -B verify "$@"
fi
