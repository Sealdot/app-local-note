# Development and verification

## Build and run

Run these commands from a clone of this repository on macOS. The declared
minimum is macOS 11 with Swift 5.4 Command Line Tools; a full Xcode installation
is not needed for the direct compiler scripts. No third-party runtime
dependencies are required.

```sh
git clone https://github.com/Sealdot/app-local-note.git
cd app-local-note
./scripts/package-app.sh
open build/LocalNote.app
```

`package-app.sh` calls `build.sh release`, compiles arm64 and x86_64 targets,
combines them with `lipo`, bundles resources, and ad-hoc signs the application.
Expected output is `Packaged build/LocalNote.app`. The first interactive launch opens the menu bar popover. There is no Dock icon or main window.

For a host-architecture debug executable:

```sh
./scripts/build.sh
./build/bin/LocalNote
```

With full Xcode, the Swift Package can also be built with `swift build`. That
alternate route was not exercised during the README review.

## Check changes

```sh
./scripts/test.sh
./scripts/verify.sh
```

Use `./scripts/test.sh --background` or `./scripts/verify.sh --background` to
exclude tests that open windows and exercise the system pasteboard. The
default still includes those tests. The isolated launch smoke passes
`--background` to keep the first-run popover closed.

`performance-smoke.sh` runs the existing performance fixtures and launches the
packaged binary through `smoke-app-isolated.sh`. It uses a temporary home/data
directory, blocks network and Keychain services, denies access to the real
Local Note data/preferences, and terminates only its own child PID. Evidence
and logs remain in ignored `build/isolated-launch.*` directories. On macOS
it requires `sandbox-exec`; it fails rather than launching without isolation.
The same smoke helper accepts an extracted Release `.app` path.

```sh
./scripts/performance-smoke.sh
```

`test.sh` compiles and runs the core and application regressions. `verify.sh`
runs tests, packages the app, checks plist/signature/architectures/resources,
and scans for credential patterns. The performance smoke run is required for
contributions by [CONTRIBUTING.md](../CONTRIBUTING.md); historical measurements
in [performance.md](performance.md) are not current-version benchmarks or
cross-device guarantees.

## Current release

[v0.3.0 / build 4](releases/v0.3.0.md) adds day-level recovery, explicit
sync consent, clearer date navigation and Markdown export. Validate the
downloaded archive using the [installation guide](installation.md).

## v0.2.1 patch release

Version 0.2.1 / build 3 contains the accepted trailing-newline paste and
cross-row Delete fixes. See [patch notes and validation scope](releases/v0.2.1.md)
and the existing [historical acceptance summary](test-plan.md). Distribution remains
ad-hoc signed and not Apple notarized. The snapshot below is historical.

## Release state checked on 2026-09-28

- GitHub default branch: `main`; homepage README: root `README.md`.
- Application-source baseline, remote `main`, and release tag `v0.2.0`:
  `e342c66a2465ccd5ef84e1223221fbda48fa8acc`. Documentation updates live on
  `codex/readme-docs`; this source baseline is not the README
  update commit.
- [v0.2.0](https://github.com/Sealdot/app-local-note/releases/tag/v0.2.0) is a
  published, non-prerelease GitHub release, dated 2026-09-26. It contains
  `LocalNote-macOS.zip` and `LocalNote-macOS.zip.sha256`.
- The downloaded ZIP checksum passed; its binary has both arm64 and x86_64
  slices, bundle version 0.2.0, and minimum system version 11.0. Its ad-hoc
  signature verified. No Developer ID/notarized distribution is offered.
- Local packaging and the existing test suite passed on Apple Silicon,
  macOS 14.2.1, Swift 5.4 Command Line Tools. Intel/macOS 11 launch checks and
  live Notion validation were not performed.

`archive-release.sh` produces a local ZIP/checksum after verification; it does
not upload a release. Do not treat packaging as authorization to publish.

## Find engineering context

- [Architecture](architecture.md): native lifecycle, storage, sync, and budgets.
- [Test plan](test-plan.md): regression cases and synchronization fixtures.
- [Calendar design](calendar-overview.md): summaries and activity levels.
- [Appearance acceptance](theme-appearance-p0.md) and [historical design QA](../design-qa.md).
- [Outline hierarchy QA](design-qa-outline-hierarchy.md).
- [Milestones / deferred scope](implementation-plan.md): historical progress,
  not a promise that deferred capabilities already exist.
- [Icon rationale](icon-design.md): brand asset provenance.
- [README media and QA](readme-media.md): demonstration source, reproduction,
  recording instructions, and verification limits.

Read [CONTRIBUTING.md](../CONTRIBUTING.md) before submitting a change and
[SECURITY.md](../SECURITY.md) before using credentials or work records.
