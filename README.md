# DiskBop

A macOS app that watches your disks, shows what is taking up space on them, and
lets you review what can go. Apple silicon, macOS 14+, Swift 6, no dependencies.

**Keep an eye on your disks. See what takes up space. Review what can go.**

<img src="img/screenshots/01-your-disks-light.png" width="900" alt="DiskBop's Your disks screen: four cards showing an internal disk, an external SSD, a locked encrypted disk and a disconnected backup drive">

## What it does

Open to **Your disks**: every disk DiskBop knows about, how much room each has
left, and the state it is in — watching, updating files, paused, locked or
disconnected. Two freshness labels sit under each one, and they are deliberately
separate: *space checked just now* is a system reading that costs microseconds,
*files updated 8 minutes ago* is the age of the file inventory, which took a walk
of the tree.

Open a disk and walk down it. Every folder shows the total of everything below
it, largest first, so following the space is a matter of clicking the biggest
row — with breadcrumbs, arrow keys, and Return to go in. It is all reading an
index held in memory, so it is instant.

Set a filter and the same folder is searched instead of listed: **last
changed**, **minimum size**, **kind**, **search**, recursive over wherever you
are standing. Move anything to the Trash from the row itself, or tick several
and review the full list with complete paths first. Sizes are **KiB, MiB and
GiB** — powers of 1024, because that is what the numbers underneath are.

<img src="img/screenshots/03-filtered-light.png" width="900" alt="A disk's files filtered to items larger than 1 GB last changed more than a year ago, with two chosen for review">

Four screens share that location. **Files** is the list above. **Changes** shows
what grew and shrank since a day you pick, what disappeared in the last week —
including where something *moved to*, rather than reporting it gone — and one
grouped entry for whatever happened while DiskBop was not running, which
carries the window it could have happened in rather than a time it did not
witness. **Strata** stacks the disk by the year things were last changed — the
anti-treemap, because where the bytes are matters less than how long they have
been sitting there. **Media** is the Reel.

A disk that is filling says so in words, and then says what is doing it:
*"Filling up. About 12 days of room at this week's rate. Most of it: Footage,
+2.5 GiB this week."* Only when one folder accounts for at least 30% of the
growth; otherwise it says the growth is spread about, because naming a folder
that is not the reason is worse than naming none.

### The Reel

Photos and videos are where the bytes are, and they are the one kind of file
nobody can decide about from a name and a size. The Reel shows the biggest ones
as pictures, across the whole disk, grouped by **event** — runs of shots with no
gap over a day, which is how people remember them.

<img src="img/screenshots/19-media-light.png" width="900" alt="The Media tab showing a July 2019 trip as a grid of photos, with the sentence saying all eight are also on another disk">

*The cells are empty in this picture because it is rendered from sample data
that has no photographs in it. In the app each one is a preview macOS made of
the real file — except for anything that lives only in iCloud, which shows a
cloud instead, because asking for a preview of one would download it.*

Beside every event is the sentence that makes a decision possible: **"All 8 are
also on Travel backup, last seen 10 September."** DiskBop is the only thing on
the Mac that knows what is on the drives in the drawer, and that is the fear
that stops every cleanup. It is a match on name, size and date, and it says so
every time it appears.

Then **Sift** — one picture at a time, ← → to move, Space to choose, K to mark
as seen — and **Offload**, which copies an event to another disk, reads both
copies back and compares them, and only then moves the originals to the Trash.
The drive goes back in the drawer with a note saying where it is, and the search
still finds the trip while it is unplugged.

### The same file twice

Everything else in DiskBop compares names, sizes and dates and says so. Finding
real duplicates cannot work that way, so **Duplicates** is the one screen that
reads what is inside a file — and only when you press the button that says it
will. It reads as little as it can: files of different sizes are ruled out from
the index without being opened, then the first and last 64 KiB of what is left,
and only then the whole of what still matches. Nothing is reported as identical
on a sample alone.

What makes that answer worth more than a duplicate finder's is what DiskBop
already knows about the copies that *are not really copies*. A hard link's
second name, a file duplicated in Finder — an APFS clone — and a symbolic link
all look identical to anything that reads bytes, and deleting one frees
**nothing**. Those are separated out and labelled rather than counted as space
you can get back, so "keeping one frees 41 GiB" is a figure you can act on.

The Reel shows pictures, Offload reads files, and Duplicates compares them,
which are the only three things in DiskBop that ever look inside one. Both happen in front of you, both are
named on the button, and the scanner's promise is unchanged: see
[PRIVACY.md](PRIVACY.md).

## Speed

The scanner is the point of this app, so here are the numbers and how to
reproduce them.

```bash
Scripts/benchmark.sh                  # a synthetic tree on this disk
Scripts/benchmark.sh /Volumes/Studio  # real media
```

On an Apple M1 Max, macOS 26.6, internal APFS SSD, warm cache, over a synthetic
tree of **100,563 entries**. Best of three runs, because noise on a shared
machine only ever makes a run slower — the script prints the load average and
says so when the host is too busy to call a run a measurement:

| Engine | Time | Entries/second |
| --- | --- | --- |
| `getattrlistbulk`, 1 worker | 0.107 s | 937,000 |
| `getattrlistbulk`, 2 workers | 0.069 s | 1,451,000 |
| **`getattrlistbulk`, 4 workers** | **0.048 s** | **2,101,000** |
| `getattrlistbulk`, 8 workers | 0.045 s | 2,214,000 |
| `FileManager` enumerator | 1.074 s | 94,000 |

**22× a tuned `FileManager` walk**, and the comparison is a fair one: the
enumerator prefetches the same properties and is not asked for the two keys that
would cripple it (`isUbiquitousItemKey` alone costs fifteen times the whole
walk — measured, and the reason it is not in the fallback engine either).

Four workers is the shipped default for solid state. Eight is within the noise
of four here and would be a bad default anyway: on a spinning disk one worker is
not a limitation but the fast answer, and `MediaProbe` asks the I/O registry
which kind of disk it is rather than guessing from whether it is external.

Everything after the first scan is faster still:

| | |
| --- | --- |
| A thousand files appearing in one folder | **8.2 ms** to refresh, against 46 ms to rescan the tree |
| The parent-to-children map a refresh needs, at 3M entries | **0.03 ms**, patched — against 23 ms to rebuild it |
| Reopening a disk with a million entries indexed | **20.6 ms** to load, 57 MB on disk |
| Filtering a million entries by age and size | **2.6 ms** |
| Searching a million names for a substring | **5.1 ms** |
| Sorting a million entries oldest-first | 22 ms |
| Index held in memory | 56.5 bytes per entry |

And the screens built on top of it, over a million-entry tree with 99,680
photos and videos in it — the size the budgets were written against, so the
figures can be read against them directly:

| | |
| --- | --- |
| The Reel's first paint, all of it | **99 ms** — the set, the roll, every chip's count and the events |
| Clicking a lens chip afterwards | **3.7 ms** |
| A lens and a sort, on their own | 6.9 ms |
| The roll of months, and the sources table | 2.5 ms and 4.8 ms |
| Grouping into events | 32 ms |
| Grouping the same shot at other sizes | 13 ms |
| The media table, read from disk | 11 ms for 4.3 MB |
| The strata pass | **4.6 ms** |
| One timeline step: load, diff, list | 0.4 ms |
| A day's directory snapshot, written | 0.4 ms |
| Twenty-three days of history, loaded | 1.9 ms |
| A week of what disappeared | 4.0 ms |
| Twenty allowances, measured | 0.05 ms |
| The weather | 0.01 ms |
| Searching five drawer disks at once | 24 ms from their files, **5.2 ms** once loaded |
| One disk's twins table | 16 ms, off the main thread |

The benchmark prints each figure against the budget the spec set for it, so a
run says plainly which promises it kept. **All of them, now.** Three were not,
and each was slow for a different reason: the strata pass walked a tree it did
not need to walk, the twins table scattered a million entries across two arrays
where one would do, and the drawer's search tried its needle at every offset of
every name instead of skipping ahead. 6.7 → 4.6 ms, 30 → 16 ms, and 14.7 → 5.2
ms. The two that replaced an obvious implementation with a subtler one are each
held against the obvious one by a test.

And it costs almost nothing while it sits there. Two measurements, because only
one of them is the working state — watching a three-million-entry home folder
*while builds are running in it* costs **0.27% of a core**, and settles back to
the figure below when the writes stop (`Scripts/measure-idle.sh`):

```
  timer fires           0         0.0/s  (interrupt wakeups)
  cpu time           0.00 ms   0.0000% of one core
  billed energy      0.00 mJ    0.000 mW
```

There is no polling anywhere in the app. Watching is FSEvents, which wakes the
process only when something changes; the single repeating timer is a capacity
check every five minutes, with a minute of tolerance so the system folds it into
a wake-up it was making anyway — and there is no timer at all unless an internal
disk is being watched.

DiskBop can also keep those file lists current while it is closed, with a small
background helper that reads names, sizes and dates exactly as the app does and
stops on its own when there is nothing to watch. It is **off until you ask for
it**, it has no networking either — the build checks both binaries — and on a
disk nobody is touching it costs *nothing at all*: no timer, no heartbeat, no
wake-ups. Whether it is running is a lock the kernel already tracks, so there
is nothing it has to write to keep saying so.

A warm run on an SSD says nothing about a cold run on a hard disk. Record the
hardware, the filesystem and the state of the cache beside any figure that
leaves your machine.

### How

- **One syscall per few hundred files, not one per file.** `getattrlistbulk`
  returns directory entries *with* their sizes, dates and identities attached.
  `readdir` plus a `stat` each is the obvious alternative and is a syscall per
  entry.
- **Subdirectories are opened relative to their parent** with `openat`, so no
  path is ever built or re-walked. Parent descriptors are kept alive by ARC and
  closed the moment the last pending child is opened.
- **Names go into one packed byte blob** and the index is columns, not records.
  A filter reads the two or three columns it needs instead of dragging whole
  records through the cache — which is what keeps a million-entry filter inside
  a frame.
- **Reading runs on dedicated threads, assembling on one.** Reading blocks;
  assembling does not, and keeping it single-threaded is what lets the index be
  written without a lock.
- **Changes are patched, not rescanned** — and so is the map that makes them
  possible. Walking *down* a tree needs a parent-to-children index, and
  rebuilding it on every refresh cost 23 ms on a three-million-entry disk
  **whatever changed**. It is patched alongside the nodes a refresh appends
  now: 0.03 ms, and the cost finally scales with the change rather than with
  the disk.
- **The calendar is asked once, not a million times.** `Calendar.component(.year:)`
  costs about 300 nanoseconds, which is nothing once and three hundred
  milliseconds over a million files; the year boundaries are tabulated by day
  and the strata pass reads an array instead.
- **A screen's cost is what the screen does, not what its first line does.**
  The Reel's "first paint" was benchmarked as the one call that builds its
  list — 84 ms — while the tab also counted twelve lens chips and grouped
  everything into events before drawing: 352 ms in total. Counting now walks
  the items once instead of running twelve filters and twelve sorts, and the
  same-shot grouping keys off the bytes of a name rather than building a
  lowercased String and an array per photo. 352 ms → 193 ms, for two hundred
  thousand photos and videos. Clicking a lens chip used to repeat all of it;
  events belong to the location rather than to the lens, so a chip narrows
  them with a set lookup instead — 250 ms → **7 ms**. **Benchmark the screen,
  not the function you happen to have written.**
- **What a scan asks the filesystem for is measured, not assumed.** The clone
  id that tells two duplicated videos apart is free; its reference count, which
  sounds just as innocent, costs **half the scan speed** — 2,120,000 entries/s
  against 1,220,000, on the same tree, three runs each. DiskBop asks for the id
  and counts the copies it can see.

The [engineering notes](CLAUDE.md) have the rest, including the two things about
the kernel's record layout that are not what the headers suggest.

## The look

<img src="img/screenshots/08-artwork-light.png" width="900" alt="The DiskBop mascot beside the three disk-card icons, shown at every size the app uses them">

Every colour in the app was sampled off the avatar rather than invented — the
violet is the character's own leg, the navy behind dark mode is the backdrop it
was drawn on, the wash behind each disk icon is the iridescence on its rim.
`Scripts/sample-avatar.swift` reads them back out of the PNG, so if the artwork
is ever redrawn the palette follows it instead of drifting.

The card icons are deliberately flat where the mascot is rendered. An earlier
version redrew the avatar's chassis as vector art and it read as a cheap
imitation sitting next to the real thing; belonging through colour works, and
competing through form does not.

## Honest by construction

A disk utility is in a position to frighten people into deleting things. DiskBop
is built not to.

- **Nothing is ever preselected**, and nothing is deleted. Items go to the
  Trash, and the app says plainly that the Trash still takes up room. It asks
  before it moves anything, unless you turn that off.
- **A short list is never mistaken for a complete one.** Small files are hidden
  by default — 500 KiB, adjustable — and exactly how many were left out is
  written under the list.
- **A date is not evidence.** "Last changed" means content modification time and
  nothing else. A file with no date stays *unknown* and never satisfies "older
  than"; it is its own filter instead.
- **A folder's age is the newest thing inside it**, stated as such, because a
  folder's own timestamp is not a measure of its contents.
- **Space and file totals are different figures with different labels.** Moving
  files does not by itself free the space, hard links are counted once, and a
  cloud placeholder's size is not storage you can get back.
- **Coverage is never overstated.** A folder that could not be read is reported,
  and every total above it is marked as a floor.
- **Every item is re-checked against the identity it had when it was chosen**,
  immediately before it is moved.
- **"No record of being opened" is an answer**, and "never opened" is not one
  anybody can give. The same for a burst: it is shots within three seconds on
  one camera, never "the same picture", because DiskBop does not compare
  pictures.
- **Two files that share their storage say so.** Duplicating a video in Finder
  makes one set of bytes with two names; moving one to the Trash frees nothing
  until both are gone, and the app says that rather than counting the bytes
  twice in silence.

## Privacy

DiskBop reads names, sizes and dates. Its scanner never reads the contents of
your files, and it has no networking of any kind — CI fails the build if the binary ever
links a networking library. See [PRIVACY.md](PRIVACY.md).

<img src="img/screenshots/04-menu-light.png" width="300" alt="The menu bar popover listing each watched disk with its available space and freshness">

## Building

```bash
swift test                    # the suite
swiftlint lint --strict       # zero before committing
Scripts/build-app.sh          # dist/DiskBop.app, arm64, ad-hoc signed
Scripts/package.sh            # .dmg and .zip
Scripts/benchmark.sh          # the numbers above
```

The app is not signed, notarised or released yet. `Scripts/build-app.sh` with a
Developer ID identity turns on the sandbox entitlements and the hardened
runtime.

## Layout

| Path | What it is |
| --- | --- |
| `Sources/DiskBopCore` | the scanner, the index, the filters, the snapshot format, history, twins, the media tables. No UI, all of it tested. |
| `Sources/DiskBopKit` | the app: disk discovery, capacity, watching, Trash, and every view |
| `Sources/DiskBop` | the entry point, and nothing else |
| `Sources/DiskBopFixtures` | fixture trees shared by the test targets |
| `App/` | `Info.plist`, entitlements, asset catalog, icon set |
| `Scripts/` | build, package, version, icons, benchmarks |
| `docs/` | the product research and proposals this was built from |

## Design notes

- [v4: a memory, a drawer and a weather report — history, the Drawer, twins, disk maps, weather](docs/memory-drawer-weather-v4.md)
- [v4 media: the Reel, Sift and Offload — photos and videos by event, "already on another disk", verified moves to a drive](docs/media-reel-sift-offload-v4.md)
- [Where this goes next — v4: the disk utility that remembers](docs/remembering-v4.md)
- [Current direction v3: disk overview, passive watching, efficient scanning, age filters](docs/disk-watching-v3.md)
- [Business case v2: audience, pricing, economics and validation](docs/business-case-v2.md)
- [MVP and UX v2: list-first workflow, states and release gates](docs/mvp-ux-v2.md)
- [Original competitor research and macOS delivery constraints](docs/product-research.md)
- [Avatar direction and exact generation prompt](docs/avatar.md)

The screenshots above are rendered from the real views by
`swift test --filter ScreenshotTests`, from sample data, so they cannot drift
from the app. Pricing, licensing and release plans in `docs/` remain proposals.

MIT licensed.
