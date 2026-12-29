#!/usr/bin/env bash
# Detect Gradle vs Maven for a Minecraft plugin project.
# Usage: detect-build-tool.sh <auto|gradle|maven> [working-directory]
set -euo pipefail

requested="${1:-auto}"
workdir="${2:-.}"

if [[ ! -d "$workdir" ]]; then
  echo "Working directory does not exist: $workdir" >&2
  exit 1
fi

cd "$workdir"

has_gradle=0
has_maven=0

if [[ -f gradlew || -f build.gradle || -f build.gradle.kts || -f settings.gradle || -f settings.gradle.kts ]]; then
  has_gradle=1
fi
if [[ -f mvnw || -f pom.xml ]]; then
  has_maven=1
fi

case "$requested" in
  auto)
    if [[ "$has_gradle" -eq 1 ]]; then
      echo gradle
    elif [[ "$has_maven" -eq 1 ]]; then
      echo maven
    else
      echo "Could not detect Gradle or Maven in $(pwd). Expected gradlew, build.gradle(.kts), mvnw, or pom.xml." >&2
      exit 1
    fi
    ;;
  gradle)
    if [[ "$has_gradle" -ne 1 ]]; then
      echo "build-tool is gradle, but no Gradle wrapper or build.gradle(.kts) was found in $(pwd)." >&2
      exit 1
    fi
    echo gradle
    ;;
  maven)
    if [[ "$has_maven" -ne 1 ]]; then
      echo "build-tool is maven, but no Maven wrapper or pom.xml was found in $(pwd)." >&2
      exit 1
    fi
    echo maven
    ;;
  *)
    echo "Unsupported build-tool '$requested'. Use auto, gradle, or maven." >&2
    exit 1
    ;;
esac
