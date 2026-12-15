# DiskBop and your data

DiskBop works locally. It has no accounts, analytics, crash upload service,
advertising or update checker. The sandboxed build has no incoming or outgoing
network entitlement. Its release checks inspect the entitlements and direct
network library links of both the app and its optional helper.

## Choosing what to share with the app

A drive's free-space reading is independent of its file list. You can watch
capacity without selecting a folder. To see the files, choose a folder or disk
in the macOS picker. The standard build asks macOS for read and write access
to what you select. A security-scoped bookmark lets it request that access
again on a later launch. macOS can still refuse access to parts of a disk.

DiskBop sends unlocking requests to Disk Utility. It does not collect disk
passwords. When you select a network volume or an item managed by a cloud
provider, macOS or the provider may communicate with its server.

## What gets read

- The scanner reads directory entries and filesystem metadata, including names,
  paths, sizes, timestamps, file types and identifiers. Hidden items can be in
  the index even when hidden in the view. Watched folders use filesystem
  events to identify changes. An optional login helper keeps eligible indexes
  current when the main window is closed.
- AI & coding classifies known folder and file names in the scan. The report
  does not parse prompts, chats, settings, API keys or source code. Names alone
  can reveal project names and the tools you use.
- Media can ask Spotlight for metadata such as dates, camera and dimensions.
  **Read dates from the files** opens photo and video headers in the chosen
  folder. On-screen thumbnails and Quick Look use macOS preview services.
  DiskBop skips automatic previews for known cloud-only items.
- **Find duplicates** compares sizes and reads candidate files to verify
  matching contents. Looking for related app data uses bundle identifiers and
  checks Library locations the app can access.
- **Move to a disk** reads the original, writes a copy and verifies the copy.
  Incomplete transfers can leave temporary files on the destination. Recovery
  uses a record of the specific temporary file created by that operation.

## What gets saved

In the standard build, settings and local state live in the app container
under `~/Library/Containers/info.neuroo.DiskBop/Data/`. Preview builds with a
different bundle identifier have their own container. Local files in
`Library/Application Support/DiskBop/` may include the following.

| Location | Information |
| --- | --- |
| `disks.json` | Volume identities, last readings, watch settings, bookmarks, notes, folder allowances and custom tool labels |
| `Indexes/` | File indexes, stored media metadata, filesystem event cursors and helper status |
| `History/` | Capacity samples, daily folder summaries, changed file paths, sizes, dates and pinned days |
| `Maps/` | Local copies of disk maps you opened |
| `Operations/` | Information needed to recover an interrupted transfer on eligible destinations |

Index files and history contain readable names and paths. DiskBop does not
persist those indexes, media tables or file histories for volumes it recognizes
as encrypted. File results for those volumes are dropped on lock or disconnect.
Drive labels, notes, bookmarks and last readings may still be kept. Read-only
mounted disk images are temporary and do not get a new saved drive record.

Low-space and rapid-growth notifications are optional. A notification can show
a disk name and capacity information wherever macOS displays notifications.

## Your choices

- Pause file updates to keep capacity monitoring. Turn Watch off to stop watching
  that disk. The optional helper and notifications can be disabled in Settings.
- Turning history off stops new history writes. Use the storage controls to
  clear existing history or forget a disk. These actions affect DiskBop's
  records. They leave the drive's files in place.
- An exported disk map contains the scan location, file names and metadata.
  A list of flagged items can contain paths and sizes. These files are saved
  where you choose. Protect them as you would a directory listing.
- DiskBop never runs automatic cleanup or empties the Trash. Moving an item
  uses the system Trash and can affect synced folders and other devices.
  Inspect the complete path and folder contents before confirming.
