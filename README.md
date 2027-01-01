# radawson/.github

Shared GitHub configuration and reusable GitHub Actions workflows for radawson Minecraft plugin repositories.

## Minecraft plugin CI

The reusable workflow at [`.github/workflows/minecraft-plugin-ci.yml`](.github/workflows/minecraft-plugin-ci.yml) builds Paper plugins, checks the resolved Paper API version, and runs report-only Java linting.

A sample caller lives at [`workflow-templates/minecraft-plugin-ci.yml`](workflow-templates/minecraft-plugin-ci.yml).

### Add the workflow to a plugin repository

1. Copy `workflow-templates/minecraft-plugin-ci.yml` into the plugin repository as `.github/workflows/minecraft-plugin-ci.yml`.
2. Adjust the `with:` inputs if the project needs a different Java version, Paper API prefix, build tool, extra build arguments, working directory, or extra sibling checkouts.
3. Commit the caller workflow. Pushes and pull requests targeting `dev` or `main` will call:

```yaml
uses: radawson/.github/.github/workflows/minecraft-plugin-ci.yml@main
```

The reusable workflow must be present on `main` in this repository before callers that pin `@main` can use it.

Minimal caller:

```yaml
name: Minecraft plugin CI

on:
  push:
    branches: [dev, main]
  pull_request:
    branches: [dev, main]

jobs:
  ci:
    uses: radawson/.github/.github/workflows/minecraft-plugin-ci.yml@main
```

Override inputs when needed:

```yaml
jobs:
  ci:
    uses: radawson/.github/.github/workflows/minecraft-plugin-ci.yml@main
    with:
      java-version: "25"
      paper-api-version: "26.3"
      build-tool: gradle
      build-args: "--refresh-dependencies"
      working-directory: "."
      lint: true
```

Gradle composite builds that expect a sibling checkout, such as `includeBuild("../clockworx-data")`, can ask the workflow to clone that repository before Gradle runs:

```yaml
jobs:
  ci:
    uses: radawson/.github/.github/workflows/minecraft-plugin-ci.yml@main
    with:
      java-version: "25"
      paper-api-version: "26.3"
      extra-checkouts: radawson/clockworx-data
```

### Inputs

| Input | Default | Description |
| --- | --- | --- |
| `java-version` | `25` | Temurin Java version passed to `actions/setup-java`. |
| `paper-api-version` | `26.3` | Expected prefix of the resolved `io.papermc.paper:paper-api` version. |
| `build-tool` | `auto` | `auto`, `gradle`, or `maven`. Auto-detect looks for Gradle files first (`gradlew`, `build.gradle`, `build.gradle.kts`, `settings.gradle`, `settings.gradle.kts`) and uses Maven only when no Gradle files are present. |
| `build-args` | `""` | Extra arguments appended to `./gradlew build` or `mvn -B verify`. |
| `working-directory` | `.` | Project directory relative to the repository root. |
| `lint` | `true` | When `true`, run report-only Checkstyle. Lint findings never fail the workflow. |
| `artifact-name` | `""` | Optional upload name for built jars. Leave empty to generate a unique `plugin-jars-…` name. Set this when calling the workflow more than once in the same run if you want a stable download name. |
| `extra-checkouts` | `""` | Extra public GitHub repositories to clone before the build. Empty means no extra clones. |

### Extra checkouts

`extra-checkouts` is a comma- or newline-separated list. Each entry is one of:

- `owner/repo` — clone the default branch beside the working directory
- `owner/repo@ref` — clone a branch, tag, or commit, including a full or abbreviated SHA
- `owner/repo:path` — clone the default branch to `path`
- `owner/repo@ref:path` — clone `ref` to `path`

`path` is relative to the plugin repository root. The default path is `../<repo>` from `working-directory`, so a local layout that already uses `../clockworx-data` works in CI without changing Gradle files.

`actions/checkout` can only write inside `GITHUB_WORKSPACE`. A plugin checked out at the workspace root has no sibling directory inside that workspace. When `extra-checkouts` is set, the workflow therefore checks the plugin repository into a subdirectory named after the repository (`$GITHUB_WORKSPACE/<repo>`), clones extras beside the working directory, and runs the build from that working directory. Callers that omit `extra-checkouts` keep the original workspace-root checkout. Lint annotations stay relative to the plugin repository root.

The extra clones use the default `GITHUB_TOKEN` and are intended for public repositories. They run in the build, Paper API, and lint jobs.

Example with an explicit ref, and with two repositories:

```yaml
extra-checkouts: radawson/clockworx-data@main
```

```yaml
extra-checkouts: |
  radawson/clockworx-data
  radawson/other-lib@dev:../other-lib
```

### Jobs

**Build and test** checks out the plugin repository, installs Temurin Java with Gradle or Maven caching, then runs:

- Gradle: `./gradlew build` (falls back to a system `gradle` if the wrapper is missing)
- Maven: `mvn -B verify` (uses `./mvnw` when present)

Built jars from `**/build/libs/*.jar` or `**/target/*.jar` are uploaded as a workflow artifact. Sources, javadoc, and test jars are omitted. The default artifact name is unique within a workflow run so repeated or matrix calls do not collide.

**Paper API check** resolves dependencies with the same build tool and searches every module:

- Gradle: lists projects, then runs `dependencies` for the root project and each subproject
- Maven: runs `dependency:tree` for the reactor, then retries module by module if the full reactor cannot resolve

The job looks for `io.papermc.paper:paper-api` and requires at least one resolved version to match `paper-api-version`. Gradle conflict lines such as `paper-api:requested -> resolved` are judged by the resolved version only. A version matches when it equals the prefix or continues with `.`, `-`, `+`, or `_`. For example, `26.3` matches `26.3.build.273-stable` and does not match `26.4.1.build.12-stable`.

If Paper API is resolved but no version matches the prefix, the job fails with the versions that were found. If no `paper-api` dependency is found at all, the job emits a warning and succeeds. That keeps API-only or non-Paper modules from blocking CI while still catching an accidental Spigot-only or wrong-version Paper dependency when Paper API is present.

**Lint** runs Checkstyle with the bundled config at [`.github/checkstyle/minecraft-plugin-checks.xml`](.github/checkstyle/minecraft-plugin-checks.xml). No per-repo Checkstyle file is required. The lint job uses Java 25 so Checkstyle can run even when the project builds on an older JDK. Findings are written as GitHub annotations and a job summary, with paths relative to the repository root. The lint job uses `continue-on-error` and the lint script exits 0, so style issues do not fail CI.

### Paper API check details

The check uses resolved dependency output, not a text search of `pom.xml` or `build.gradle.kts`. That matters for Maven version ranges, Gradle conflict resolution, and multi-module layouts.

Citizens-style Maven reactors often declare Paper API in one module and Spigot/NMS artifacts in others. The check inspects every module and succeeds when any resolved Paper API version matches the expected prefix. Extra Paper API versions that do not match are reported as warnings.

Gradle `compileOnly("io.papermc.paper:paper-api:…")` dependencies are included because the check reads the full `dependencies` report, not only the runtime classpath.

Set `paper-api-version` to the prefix the repository actually targets. A project that resolves `26.4.1.build.93-beta` matches `26.4` and `26.4.1`, and fails the default `26.3`.

### Limitations

The build job runs the project's normal Gradle or Maven lifecycle. Repositories that depend on locally installed artifacts, such as `org.spigotmc:spigot` from BuildTools, still need those artifacts available in CI. The shared workflow does not install Spigot or Paper server jars.

`extra-checkouts` clones public GitHub repositories only. Private sibling repositories are out of scope for this input.

The sample caller pins the reusable workflow to `@main`. After this workflow lands on `dev`, merge or cherry-pick it to `main` before plugin repositories that copy the sample can call it.
