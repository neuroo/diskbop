# DiskBop

DiskBop shows where the space went on your Mac and external drives. Start with
a free-space reading, open a folder to see what’s big, then choose what belongs
in the Trash.

**[Private preview](https://github.com/neuroo/diskbop/releases)** · Apple silicon · macOS 14 or later · Swift 6 · MIT

[Release notes](docs/releases/2026.12.15.md) · [Build from source](#build-and-test) · [CI](https://github.com/neuroo/diskbop/actions/workflows/ci.yml)

<img src="img/screenshots-v2/01-your-disks-light.png" width="900" alt="DiskBop showing free space on the startup disk and an external SSD, its five largest folders and disconnected drives">

## Start with a disk

- **Just watch free space.** Turn on Watch from Overview. Capacity has its own
  timestamp and works without giving DiskBop access to files. The menu bar
  shows the last reading. Low-space and rapid-growth alerts are optional.
- **Explore Macintosh HD.** Select the disk and choose the disk itself or a
  folder in the macOS picker. You can start small and expand access later.
  System restrictions still apply. The scan details show skipped folders, the
  current limit and how to try a narrower scan.
- **Bring a drive back.** After you eject a physical drive, its card retains the
  last reading. Open Disk Utility to unlock encrypted drives. Read-only disk
  images such as application installers disappear when unmounted. Writable
  images and read-only physical drives follow the usual disk rules.

<img src="img/screenshots-v2/42-explore-disk-light.png" width="900" alt="Disk access choices for a Mac">
<img src="img/screenshots-v2/04-menu-light.png" width="300" alt="Free space and the time of the last reading in the menu bar">

## Find large and old files

**Space** puts the largest folders beside the largest individual files within
them. Select a folder to drill down. **Files** lets you narrow the list by
name, size, kind and last modification date. A file can be read often without
being modified. Age alone is a poor reason to remove it.

<img src="img/screenshots-v2/29-root-light.png" width="900" alt="Folders ranked by size alongside individual large files">
<img src="img/screenshots-v2/03-filtered-light.png" width="900" alt="Files at least one GiB in size and last modified over a year ago">

**Map** draws files and folders by allocated size. Click a rectangle to inspect
it, open a folder to explore further, or right-click for actions. A grouped
rectangle opens its list. It cannot be trashed as a group.

<img src="img/screenshots-v2/40-map-selection-light.png" width="900" alt="A selected file on the storage map with its path and available actions">

**Changes** shows recent growth and daily comparisons when history is enabled.
**Media** groups photos and videos by date. **Duplicates** compares the contents
of eligible local files when you start a check. Saved disk maps can be opened
and searched without the original disk. Treat an exported map as private.

**Compare** uses the two disks you pick. Choose a total to open the matching
files and see the other disk’s name in the **Elsewhere** filter. A match means
the name, size and modification date agree. Check the contents before relying
on a copy, especially when looking at a saved list from a disconnected disk.

## AI & coding

Choose **AI & coding** or press **⌘8**. An existing scan can reveal storage
used by Codex, Claude Code, Cursor, GitHub Copilot, Gemini CLI, Ollama and other
tools. Switch between tools and categories, or open **All files** and search
across tools. Hidden folders are included here. Recognition uses known paths
and names and may miss a custom installation. Use **Tool folders** to label a
folder inside the current scan.

<img src="img/screenshots-v2/32-ai-coding-light.png" width="900" alt="Codex worktrees, sessions, caches, logs, backups and settings broken down by size">

Worktrees may contain uncommitted changes. Chats, checkpoints, model weights,
databases and settings may be expensive or impossible to replace. The bulk
review only offers eligible local files in recognized cache and log locations.
It starts with nothing selected. You can inspect other files individually.
Close the relevant tool before removing data it might still be using.

<img src="img/screenshots-v2/33-ai-review-dark.png" width="720" alt="Reviewing older cache and log files individually">

## Review before moving

Use **Add to review** to collect items, or **Move to Trash…** for a single
item. Direct moves ask for confirmation. A folder includes its hidden contents.
DiskBop checks the target again and reports failures. The system Trash stays
under your control. Emptying it in Finder is a separate decision.

**Move to a disk** copies to a chosen destination, verifies the copy and only
then attempts to move the original to the Trash. Existing destination files
are preserved. Keep a backup of anything irreplaceable.

Free space and the sum of file sizes can differ. The view covers the selected
scan and may be partial. Shared storage, APFS snapshots, other volumes,
purgeable space and items in the Trash affect how much space actually returns.

## Performance and privacy

The fast scanner reads directory metadata in batches. The index stores names
as packed bytes and numeric fields in columns. A separate child index supports
navigation. Watched folders use filesystem events. Missing or ambiguous events
trigger a fresh check. Capacity-only watching skips this work entirely.

The default ceiling is five million entries per scan. Higher limits consume
more memory. Use **Settings → Limits** or scan a smaller folder if needed.
When macOS signals memory pressure, DiskBop pauses background file work and
releases derived data. Critical pressure also stops active scans. A usable
previous index remains available.

DiskBop has no account, analytics or built-in network service. The signed
sandbox permissions and local data formats are described in [Privacy](PRIVACY.md).
The [screenshot gallery](img/screenshots-v2/) uses fictional disks and files.

## Build and test

Use an Apple silicon Mac with Xcode and its command line tools selected.
There are no third-party package dependencies.

```bash
swift test --no-parallel
swift test --no-parallel -c release
Scripts/build-app.sh
open dist/DiskBop.app
```

The standard local build is sandboxed and ad hoc signed. This preview has no
Developer ID notarization or Mac App Store distribution approval. Build from
source for local development.

```bash
swiftlint lint --strict
Scripts/package.sh
Scripts/verify-release.sh
DISKBOP_SCREENSHOTS="$PWD/img/screenshots-v2" swift test --no-parallel --filter ScreenshotTests
DISKBOP_VOLUME_TESTS=1 swift test --no-parallel --filter OffloadVolumeTests
DISKBOP_MEMORY=1 swift test --no-parallel -c release --filter LargeRefreshTests
Scripts/benchmark.sh
```

The volume tests mount temporary disk images and exercise copy, verification
and ejection. The memory test switches views while changing a five-million-entry
fixture and reads the process footprint from macOS. Set
`DISKBOP_MEMORY_UPDATES=180` for a longer run. Run performance tests on
a quiet machine and record the hardware, storage and cache state with results.

## Releases

Each [GitHub release](https://github.com/neuroo/diskbop/releases) has a DMG, a ZIP
and `SHA256SUMS`. Both archives contain the same app. Download all three files
into a folder and run `shasum -a 256 -c SHA256SUMS` there to check the downloads.

Use `Scripts/bump-version.sh` to set the date in `VERSION`. A second build on
the same day adds a counter, for example `2026.12.15.2`. Add the highlights to
`docs/releases/<version>.md`, commit the changes and push the branch for CI.

- **Prepare a preview** by running the [Release workflow](https://github.com/neuroo/diskbop/actions/workflows/release.yml)
  on the tested commit with the version in `VERSION`. Manual runs create or
  update a draft prerelease and leave it unpublished.
- **Verify** with `Scripts/test-release.sh` for offline workflow checks and
  `Scripts/verify-release.sh` for package and signature checks. With packages in
  `dist` and GitHub CLI signed in, `Scripts/github-release.sh --check` previews
  the release notes and checks the remote target without editing the draft.
- **Publish** by pushing an annotated `v<version>` tag for the approved commit.
  Only a tag build signed with Developer ID and notarized by Apple can publish
  automatically. The workflow compares the SHA-256 digests on GitHub with the
  local files before publishing. Without both, the release stays in draft.

## Source and design

| Path | Contents |
| --- | --- |
| `Sources/DiskBopCore` | Scan engines, packed index, events, queries, storage classification and history |
| `Sources/DiskBopKit` | SwiftUI and AppKit views, disk access, file actions and state |
| `Sources/DiskBopAgentCore` | Optional background indexing while the main app is closed |
| `Sources/DiskBop` and `Sources/DiskBopAgent` | App and helper entry points |
| `Sources/DiskBopFixtures` and `Tests` | Reproducible sample disks, tests and measurements |
| `App` and `Scripts` | Bundle resources, entitlements, build and packaging |

The [research](docs/product-research.md), [business case](docs/business-case-v2.md),
[UX proposals](docs/mvp-ux-v2.md), [disk watching notes](docs/disk-watching-v3.md),
[history design](docs/memory-drawer-weather-v4.md),
[media design](docs/media-reel-sift-offload-v4.md) and [avatar](docs/avatar.md)
document the design process. Pricing and distribution plans are proposals.

[MIT license](LICENSE)
