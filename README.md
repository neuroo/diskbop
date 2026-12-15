<p align="center">
  <img src="App/AppIcon.iconset/icon_256x256.png" width="104" alt="DiskBop’s smiling hard drive">
</p>
<h1 align="center">DiskBop</h1>
<p align="center"><strong>See what’s filling your Mac and external drives. Choose what to keep.</strong></p>
<p align="center">
  <a href="#get-diskbop">Get DiskBop</a> ·
  <a href="docs/screenshots.md">Screenshots</a> ·
  <a href="#ai-and-coding-tools">AI &amp; coding</a> ·
  <a href="PRIVACY.md">Privacy</a> ·
  <a href="#build-and-test">Build from source</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/screenshots-v2/01-your-disks-dark.png">
  <img src="img/screenshots-v2/01-your-disks-light.png" alt="Overview shows 17.1 GiB free on Macintosh HD, a growing Footage folder on Studio drive and two disconnected drives." width="872">
</picture>

DiskBop puts free space in your menu bar. When a disk starts filling up, open
it to see which folders grew, inspect individual files and move the ones you
choose to the Trash. Everything runs locally on your Mac.

## Get DiskBop

**Apple silicon · macOS 14 Sonoma or later · [MIT license](LICENSE)**

DiskBop is in preview. [Build it locally](#build-and-test) or check
[GitHub Releases](https://github.com/neuroo/diskbop/releases) for a build
marked **Developer ID signed and notarized**. Open the DMG and drag DiskBop
to Applications. The ZIP contains the same app.

## Watch a drive without scanning it

<table>
  <tr>
    <td width="60%" valign="middle">
      <p>In <strong>Overview</strong>, choose <strong>Watch free space</strong>.
      DiskBop checks capacity without opening your files or asking for folder access.
      The menu shows when it last checked.</p>
      <p>Turn on alerts for low space or rapid growth. With enough history, DiskBop
      estimates how long the remaining space might last at the current rate.</p>
      <p>Eject a drive from the menu. Its last reading stays in your disk library.
      Read-only installer images disappear when you eject them.</p>
    </td>
    <td align="center">
      <picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/screenshots-v2/17-menu-weather-dark.png">
  <img src="img/screenshots-v2/17-menu-weather-light.png" alt="Menu bar showing the last capacity check, a growth forecast and an eject button." width="284">
</picture>
    </td>
  </tr>
</table>

## Find the files taking up space

Select **Macintosh HD** or an external disk. Choose the disk itself or just
one folder in the macOS picker. **Space** ranks the folders and shows the
largest files inside each one. If macOS skips a protected folder, open
[Scan details](docs/screenshots.md#disks-and-access) to see what’s missing.

### Start with the map

Press **⌘2** to open **Map**. Bigger rectangles take more space. Here,
`Conference recording.mov` takes 2.4 GiB. Select it to see its full path,
show it in Finder, add it to a review or move it to the Trash. Open a folder
to explore its contents.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/screenshots-v2/40-map-selection-dark.png">
  <img src="img/screenshots-v2/40-map-selection-light.png" alt="Storage map with Conference recording.mov selected and its Finder, review and Trash actions visible." width="872">
</picture>

### Find large files you haven’t changed lately

Open **Files** with **⌘3**. Set **Last changed** to **More than 1 year ago**
and **File size** to **1 GiB** or larger. On this sample drive, five files
match. The date tells you when each file was last modified. You may still
open or use it regularly.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/screenshots-v2/03-filtered-dark.png">
  <img src="img/screenshots-v2/03-filtered-light.png" alt="Five files match the size and date filters. Two selected items total 10.6 GiB." width="872">
</picture>

## AI and coding tools

Open **AI & coding** with **⌘8** to see how much space Codex, Claude Code,
Cursor, GitHub Copilot, Gemini CLI, Ollama and other tools use. Switch between
tools and data types, or search across **All files**. DiskBop recognizes
paths in your scan, including hidden folders. It doesn’t read your prompts.

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/screenshots-v2/32-ai-coding-dark.png">
  <img src="img/screenshots-v2/32-ai-coding-light.png" alt="AI and coding storage by tool. Codex uses 12.2 GiB, with worktrees, sessions, caches and logs listed separately." width="872">
</picture>

Of the 12.2 GiB used by Codex here, 7.5 GiB is in worktrees. Those can contain
uncommitted code. The [bulk review](docs/screenshots.md#ai-and-coding) offers
only eligible older caches and logs, with nothing preselected. Quit the tool
before removing files it may still be using.

## Review before moving

<table>
  <tr>
    <td width="45%" valign="middle">
      <p><strong>Add to Review</strong> collects items as you browse. The review
      shows full paths and warns about hidden selections, libraries, folders and
      cloud-only files. A direct <strong>Move to Trash…</strong> asks for confirmation.</p>
      <p>Need to keep a file? <strong>Move to a disk…</strong> copies it to the
      destination and verifies the copy before trying to put the original in
      the Trash.</p>
      <p>Files in the Trash still take space. Check the result in Finder before
      emptying it.</p>
    </td>
    <td align="center">
      <picture>
  <source media="(prefers-color-scheme: dark)" srcset="img/screenshots-v2/27-review-dark.png">
  <img src="img/screenshots-v2/27-review-light.png" alt="Review for four items, including a folder, a Photos library and one item hidden by the current filters." width="480">
</picture>
    </td>
  </tr>
</table>

## More ways to explore

| You want to… | Open |
| --- | --- |
| Find what grew this week | [Changes](docs/screenshots.md#files-and-history) to compare saved readings and open the folders that grew. |
| See what’s on a disconnected drive | [Disk library](docs/screenshots.md#disks-and-access) to check a last scan or open a saved map. |
| Clear out old recordings | [Media](docs/screenshots.md#photos-and-video) to sort by size and find videos you haven’t opened in a year. |
| Check whether two files have the same contents | [Duplicates](docs/screenshots.md#review-and-transfer) to compare eligible local files. **Compare** across disks uses name, size and date only. |
| Unlock an encrypted disk | [Open Disk Utility](docs/screenshots.md#disks-and-access) to unlock it in macOS. DiskBop never asks for the password. |

[Browse all 48 screens in light and dark mode →](docs/screenshots.md)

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
