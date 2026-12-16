<p align="center">
  <img src="App/AppIcon.iconset/icon_256x256.png" width="104" alt="DiskBop’s smiling hard drive">
</p>
<h1 align="center">DiskBop</h1>
<p align="center"><strong>See what’s filling your Mac and external drives. Choose what to keep.</strong></p>
<p align="center">
  <a href="#get-diskbop">Get DiskBop</a> ·
  <a href="docs/screenshots.md">10 screenshots</a> ·
  <a href="#ai-and-coding-tools">AI &amp; coding</a> ·
  <a href="PRIVACY.md">Privacy</a> ·
  <a href="#build-and-test">Build from source</a>
</p>

<a href="docs/screenshots.md#1-start-with-the-drive-that-needs-attention"><img src="img/screenshots-v2/01-your-disks-light.png" width="872" alt="Overview shows the low-space warning for Macintosh HD, growth on Studio drive and two disconnected drives."></a>

DiskBop puts free space in your menu bar. When a disk starts filling up,
open it to see which folders grew, inspect individual files and decide what
to move to the Trash. Everything runs locally on your Mac.

## Get DiskBop

**Apple silicon · macOS 14 Sonoma or later · [MIT license](LICENSE)**

DiskBop is in preview. [Build it locally](#build-and-test) or check
[GitHub Releases](https://github.com/neuroo/diskbop/releases) for a build
marked **Developer ID signed and notarized**. Open the DMG and drag DiskBop
to Applications. The ZIP contains the same app.

## Watch a drive without scanning it

Choose **Watch free space** on Overview. DiskBop checks capacity without
opening your files or asking for folder access. The [menu bar](docs/screenshots.md#2-watch-free-space-from-the-menu-bar)
shows the last check and, once there’s enough history, an estimate of how
long the remaining space might last.

Set alerts for low space or rapid growth. Eject a removable drive from the
menu and its last reading stays in **Disk library**. Read-only installer
images disappear when you eject them.

## Find the files taking up space

Select **Macintosh HD** or an external disk, then choose the disk or a folder
in the macOS picker. **Space** ranks folders by size. If macOS skips a protected
location, **Scan details** shows what’s missing.

Open **Map** with **⌘2**. Larger rectangles take more space. Select a file
to see its path, reveal it in Finder, add it to Review or move it to the Trash.
Here, `Conference recording.mov` takes 2.4 GiB.

<a href="docs/screenshots.md#5-pick-a-file-on-the-map"><img src="img/screenshots-v2/40-map-selection-light.png" width="872" alt="The map highlights a 2.4 GiB recording and shows the path and three file actions."></a>

Looking for [large, older files](docs/screenshots.md#6-find-large-files-by-age)?
Open **Files** with **⌘3**. Set **Last changed** to **More than 1 year ago**
and **File size** to at least **1 GiB**. A file can be old and still be in use.
The filter uses the date it was last modified.

## AI and coding tools

Open **AI & coding** with **⌘8** to see how much space Codex, Claude Code,
Cursor, GitHub Copilot, Gemini CLI, Ollama and other tools use. DiskBop
recognizes paths in your scan, including hidden folders. It doesn’t read
your prompts.

<a href="docs/screenshots.md#7-separate-caches-from-project-work"><img src="img/screenshots-v2/32-ai-coding-light.png" width="872" alt="Coding tool storage broken down by tool, with Codex workspaces, sessions, caches and logs shown separately."></a>

In this example, 7.5 GiB of Codex’s 12.2 GiB is in worktrees and workspaces.
They can contain uncommitted code. Bulk review offers only eligible older
caches and logs, with nothing preselected. Quit the tool before removing files
it may still be using.

## Review before moving

[Add to Review](docs/screenshots.md#9-check-what-will-go-to-the-trash) collects items
as you browse. You can check full paths and warnings about folders, libraries,
cloud-only files and hidden selections. A direct **Move to Trash…** asks for
confirmation.

Need to keep a file? [Move to a disk…](docs/screenshots.md#10-keep-a-file-on-another-disk)
copies it to another drive and verifies the copy before trying to move the
original to the Trash. Files in the Trash still take space. Check the result
in Finder before emptying it.

[Take the 10-screenshot tour →](docs/screenshots.md)

## More ways to explore

| You want to… | Open |
| --- | --- |
| Find what grew this week | [Changes](docs/screenshots.md#3-see-what-grew) to compare saved readings and open the folders that grew. |
| See what’s on a disconnected drive | **Disk library** to check a last scan or open a saved map. |
| Clear out old recordings | **Media** to sort by size and find videos you haven’t opened in a year. |
| Check whether two files have the same contents | [Duplicates](docs/screenshots.md#8-choose-which-copy-to-keep) to compare eligible local files. **Compare** across disks uses name, size and date only. |
| Unlock an encrypted disk | **Open Disk Utility** to unlock it in macOS. DiskBop never asks for the password. |

## Privacy and performance

DiskBop has no account, analytics or built-in network service. The sandboxed
app requests read and write access to the locations you select. Saved maps
can include private filenames. See [what DiskBop reads and stores](PRIVACY.md).

The scanner reads metadata in batches. Filters and the map use an in-memory
index. Watched folders use filesystem events. The default limit is five million
entries per scan. Choose a lower limit in **Settings → Scanning → Limits** or
scan one folder at a time to use less memory. [How to measure performance](docs/development.md#performance)

## Build and test

On an Apple silicon Mac with Xcode and Swift 6, run these commands from the
repository root. There are no third-party Swift package dependencies.

```bash
Scripts/build-app.sh
open dist/DiskBop.app
```

Local builds use the App Sandbox and an ad hoc signature by default.

```bash
swift test --no-parallel
swift test --no-parallel -c release
```

[Developer guide](docs/development.md) · [CI](https://github.com/neuroo/diskbop/actions/workflows/ci.yml) · [App artwork](docs/avatar.md)

## Releases

Each release includes a DMG, a ZIP and `SHA256SUMS`. To verify both downloads,
put the three files in one folder and run `shasum -a 256 -c SHA256SUMS` there.

[Release notes](docs/releases/) · [Signing, notarization and release checks](docs/releasing.md)
