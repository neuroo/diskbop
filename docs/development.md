[← DiskBop](../README.md)

# Working on DiskBop

Use an Apple silicon Mac, macOS 14 or later and Xcode with a Swift 6 toolchain.
Select Xcode in **Settings → Locations → Command Line Tools**. Run the commands
below from the repository root.

## Build and run

```bash
swift build --only-use-versions-from-resolved-file
Scripts/build-app.sh
open dist/DiskBop.app
```

The package has no third-party dependencies. The build script wraps the app
and background helper in a sandboxed bundle, compiles the assets and signs it
locally. Use `Scripts/build-app.sh --debug` for a debug build.
[Distribution builds](releasing.md) use a Developer ID certificate.

## Tests

```bash
swift test --no-parallel
swift test --no-parallel -c release
swiftlint lint --strict
Scripts/test-release.sh
Scripts/package.sh
Scripts/verify-release.sh
```

Run tests serially because some suites share process state. The [CI
workflow](../.github/workflows/ci.yml) pins SwiftLint and runs analysis against
a compiler log. The packaging check mounts a private read-only copy of the
DMG, compares it with the ZIP and checks the signed sandbox entitlements of
both executables.

The following integration test mounts temporary disk images to exercise
copying, verification and ejection. Use a disposable folder for manual
cleanup tests.

```bash
DISKBOP_VOLUME_TESTS=1 swift test --no-parallel --filter OffloadVolumeTests
```

## Screenshots

The [tour](screenshots.md) uses ten screenshots of real SwiftUI and AppKit
views with fictional disks. Tests render the full set of views in both
appearances. Run them in a logged-in macOS session.

```bash
DISKBOP_SCREENSHOTS="$PWD/dist/screens" swift test --no-parallel --filter ScreenshotTests
```

Keep the complete renders under `dist/screens/` or in the CI artifact.
To update the tour, inspect the results and copy only the ten files listed
in `img/screenshots-v2/`. The README reuses three of those images. Keep real
filenames, paths and volume labels out of the samples.

## Performance

A capacity check reads free space without enumerating files. A scan reads
directory metadata in batches and stores names in packed bytes with numeric
fields in columns. A child index supports folder navigation. Filesystem events
refresh watched folders, with a new scan when changes are ambiguous.

On busy disks, consecutive updates are grouped for up to four seconds.
If macOS repeatedly drops file events, the next automatic full scan waits
according to the last scan’s size and duration, up to five minutes. A manual
rescan skips this delay. Background writes are limited to one index per
minute per disk, with a final save after a burst. If a scheduled save falls
during a refresh or memory pressure, the app and helper wait to save the
latest revision when work resumes.

The app and the optional background helper each load one replacement index
at a time. Notifications during a read trigger a check for newer data.
The helper releases watches immediately when you revoke access, even if a
memory warning has paused its index reads. The handoff tests cover repeated
notifications, rapid writes, ejection, and changes to folder access.

```bash
swift test --no-parallel --filter 'AgentReloadTests|AgentLoopTests|AgentBridgeTests|AgentStatusTests'
```

To limit memory, choose **Settings → Scanning → Limits → Stop after** and
rescan. Results can be partial. Under memory pressure the app pauses background
file work and releases derived data. Critical pressure also stops running
scans. An existing usable index can remain available.

```bash
Scripts/benchmark.sh
DISKBOP_BENCHMARK=1 swift test --no-parallel -c release --filter BrowsingTests
DISKBOP_MEMORY=1 swift test --no-parallel -c release --filter LargeRefreshTests
```

The default benchmark uses a synthetic tree. Pass a directory to
`Scripts/benchmark.sh` to measure a particular disk. The memory test changes
a five-million-entry fixture while switching views. Set
`DISKBOP_MEMORY_UPDATES=180` for a longer run. The test process can use
substantial memory.

Record the Mac, disk type, filesystem, item count, cache state and system
load. Report first scans, refreshes and queries on an existing index
separately. A fast filter says little about the time to read a disk.

Use `Scripts/measure-idle.sh 60 DiskBop` to sample the running app, or
substitute `DiskBopAgent` to sample the helper. Measure capacity-only watching
separately from indexing a changing folder. The script converts Mach ticks
using the host timebase and reports CPU usage as a percentage of one core.

## Source map

| Path | Responsibility |
| --- | --- |
| [DiskBopCore](../Sources/DiskBopCore/) | Scanner, index, events, queries, storage classification and history |
| [DiskBopKit](../Sources/DiskBopKit/) | SwiftUI and AppKit views, disk access, file actions and state |
| [DiskBopAgentCore](../Sources/DiskBopAgentCore/) | Optional background indexing |
| [DiskBop](../Sources/DiskBop/) and [DiskBopAgent](../Sources/DiskBopAgent/) | App and helper entry points |
| [DiskBopFixtures](../Sources/DiskBopFixtures/) and [Tests](../Tests/) | Sample disks, regression tests and benchmarks |
| [App](../App/) and [Scripts](../Scripts/) | Bundle resources, entitlements, builds and packaging |

## Design notes

[Research](product-research.md) · [Business case](business-case-v2.md) ·
[UX proposals](mvp-ux-v2.md) · [Disk watching](disk-watching-v3.md) ·
[History](memory-drawer-weather-v4.md) · [Media](media-reel-sift-offload-v4.md) ·
[App artwork](avatar.md)

The design notes include proposals for pricing, distribution and features.
Use the README and release notes for the behavior of the current preview.
