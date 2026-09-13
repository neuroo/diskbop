# DiskBop v4: a memory, a drawer and a weather report

12 September 2026 · Product and UX specification

**Builds on [Disk watching v3](disk-watching-v3.md)**, which stays the
engineering baseline: the scanner, the columnar index, watching, the filters,
folder browsing and the review flow are as shipped and are not reopened here.
This document specifies what v4 adds, what each addition shows, says and does in
every state, what it costs, and what would make it wrong. Figures marked as
budgets are targets to measure against, not results. Pricing from the
[business case](business-case-v2.md) is revisited at the end.

## The product in one line

Every other disk utility is a photograph of one connected disk, taken when you
open it. DiskBop v4 keeps the film, the shelf and tomorrow's forecast. It
**remembers** how each disk changed and when. It **knows which drawer** an
unplugged drive is in and what is on it. It **reads the weather** on a disk
before it fills. All of it comes from the columns the index already holds, in a
frame, reading no file contents and recommending no deletion.

Store line: *It remembers. It knows which drawer. It knows the weather.*

## Rules every feature obeys

Numbered so the acceptance criteria can cite them.

1. **No contents.** Names, sizes, dates, identities and flags only. A twin is a
   metadata match and is labelled as one, everywhere it appears. The media
   specification amends this rule, narrowly and explicitly, for previews,
   Spotlight's records and two button-driven operations; see
   [the Reel, Sift and Offload](media-reel-sift-offload-v4.md).
2. **No verdicts.** Nothing says "safe", "junk", "unused", "wasted" or "delete".
   Growth is a fact. What to do about it is the owner's decision.
3. **Nothing preselected.** No list opened from a file, no forecast, no
   comparison and no allowance ticks anything for review.
4. **One destructive route.** Move to Trash, through the existing review sheet,
   with the existing identity re-check. No new surface moves a file.
5. **Nothing animates while nothing happens.** Every animation is user-initiated
   or event-driven, bounded, and stops on its own. No new timers. The figures
   from `Scripts/measure-idle.sh` must not move.
6. **An encrypted disk leaves nothing on disk.** No history, no capacity log, no
   twins table, no disk map, and a label without folder names. Whatever is kept
   lives in memory while the disk is unlocked and is discarded when it locks.
7. **Coverage is never overstated, across time either.** A folder that could not
   be read on either side of a comparison has no delta, and a floor is never
   shown as a decrease.
8. **A historical time is when DiskBop noticed, not when it happened.** Every
   such time carries the range it could fall in.
9. **Colour never carries meaning alone.** Every tint is paired with a glyph or
   a word. Existing `Palette` tokens only. Nothing is red.
10. **Nothing new is written outside `AppSupport.directory()`**, except what the
    owner saves through a save panel.

## What is new, at a glance

| Feature | Lives in | Answers |
| --- | --- | --- |
| Weather | disk card, menu popover, an opt-in notification | Is this disk filling, how fast, and what is doing it? |
| Changes: timeline, pins, ghosts, right now | a **Changes** tab on a disk's screen | What grew, what shrank, what disappeared, and when? |
| Strata | a **Strata** tab on a disk's screen | How much of this disk was last changed in each year? |
| Twins and Elsewhere | file rows, the review sheet, a filter, the Drawer | Is there a file with the same name, size and date somewhere else? |
| The Drawer | a sidebar route | Which unplugged drive has it, and where is that drive? |
| Labels | the Drawer | A paper card for a drive |
| Disk maps | Your disks, the File menu | Help someone with their disk without touching their Mac |
| Allowances | a folder's menu, the disk card | Is a folder over the room I gave it? |
| Year in files | the Changes tab, on demand and each January | A truthful recap |
| Bop and the speedometer | the mascot, the scan header | Personality, bounded |
| The Reel, events and lenses | a **Media** tab on a disk's screen | Which photos and videos take the room, and is each one already somewhere else? |
| Sift | from the Media tab | Decide about a thousand of them in minutes |
| Offload | the review bar and every event | Move them to a drive, checked, and remember where |

The last three are specified in [their own document](media-reel-sift-offload-v4.md).

Build order, and why: **Weather** first, because it is a week of work and lands
in the menu bar where everyone sees it. **History and the Changes tab** second,
because they are the spine and the Store screenshot. **Strata** third, because it
is one column and a day. **Twins, Elsewhere and the Drawer** fourth, because they
share one join. **Disk maps** fifth, because they reuse the snapshot format.
**Allowances, the recap, the bop and the speedometer** next, because they are
afternoons once the history exists. **The Reel, Sift and Offload** come after
the Drawer and twins, because the sentence "already on Blue Lacie" is what
makes the Reel more than a grid, and Offload needs the Drawer to put things
in. Each step ships with its screenshots and
tests before the next starts.

---

## Weather

**Purpose.** A disk that will be full next week matters more than one that is
78% used today. Weather turns the capacity readings the app already takes into
a forecast, labelled as an estimate, in words anyone can read.

**Inputs.** A capacity log per disk: `(readAt, available, total)` appended
whenever `CapacityReader` produces a reading, thinned to at most one entry per
five minutes, kept for 30 days. Readings are taken exactly as today: the
five-minute timer with tolerance for watched internal disks, and mount, open or
request for everything else. **No new timer.** Nothing is logged for an
encrypted disk (rule 6).

**Forecast.** A least-squares line through the last seven days of readings, or
all of them if fewer. A forecast exists only when the readings span at least 24
hours, there are at least 12 of them, and the slope is negative. Days of room
is `available / −slope`.

| Band | Condition | Line on the card and in the menu | Symbol |
| --- | --- | --- | --- |
| None | too few readings, or too short a span | nothing; the card is as today | none |
| Clear | slope ≥ 0, or more than 60 days of room | "Clear. Room isn't shrinking at this week's rate." | `sun.max` |
| Filling | 8 to 60 days of room | "Filling up. About 11 days of room at this week's rate." | `cloud` |
| Filling fast | 7 days or fewer, or `isLow` with a negative slope | "Filling fast. About 2 days of room at this week's rate." | `cloud.rain` |

Days read "about N days" with N rounded to a whole day; "about a day" below
one and a half; "less than a day" below one; never "0 days". The band changes
only after the new band has held for three consecutive readings, and the day
figure on screen changes only when its rounded value changes, so the line does
not flicker between 7 and 8.

**Attribution.** When at least two daily directory snapshots exist (see
*History on disk*), the largest grower over the same window is appended:
"Most of it: Downloads, +20 GiB this week." Only when that folder accounts for
at least 30% of the growth; otherwise "Spread across many folders." The folder
name is shown, the full path on hover. When the authorised scope is a folder
rather than the disk, the sentence ends "in Documents", naming the checked
folder, because the forecast is about the disk and the attribution is only
about what DiskBop can see.

**Where it appears.**

- *Disk card.* One line under the capacity bar, in `Palette.inkSoft`, the
  symbol in `Palette.inkFaint`; `Palette.warning` for the symbol only in
  Filling fast. The existing purgeable line stays where it is.
- *Menu popover.* A disk's row gains a third line with the weather when a
  forecast exists. The freshness line stays. Width stays 300 pt; the popover
  grows in height.
- *Menu bar icon.* Unchanged. A badge would be a standing claim in the menu bar
  and is not in v4.

**Notification.** Setting *Tell me when a disk is filling fast*, off by
default. Turning it on requests notification permission then, not at launch.
One notification when a disk enters Filling fast, another only if it leaves the
band and re-enters, never more than one per disk per 24 hours. Title:
"Macintosh HD is filling fast". Body: "About 2 days of room at this week's
rate. Most of it: Downloads." Clicking it opens the disk's Changes tab. Filling
and Clear never notify. Uses `UNUserNotificationCenter`; no new entitlement.

**States.** Disconnected: the last forecast is shown with "as of 3 June"
appended and no symbol tint. Locked: nothing. Paused file updates: the forecast
continues, because capacity readings are independent of file updates, which is
the separation the card already draws; attribution stops at the last snapshot
and says "up to 3 June". Disk map: nothing.

**Accessibility.** The line is plain text. The symbol's accessibility label is
the band name.

**Acceptance.**

- Synthetic readings falling 10 GiB a day from 100 GiB over eight days give
  Filling and "about 10 days".
- Eleven readings, or readings spanning 20 hours, give None.
- A positive slope gives Clear.
- Readings alternating between 7 and 8 days of room do not change the band
  until three in a row agree.
- No timer is added; `measure-idle.sh` reads the same within noise.
- An encrypted fixture disk running for a simulated day leaves no capacity log.

---

## The Changes tab

**Purpose.** The question behind every storage warning is "it was fine last
week, what happened?" Changes answers it by folder and by day, and answers the
quieter fear, "I had a file and now it is gone," with testimony about what
DiskBop watched.

**Navigation.** A disk's screen gains a segmented control on the breadcrumbs
row, right-aligned: **Files · Changes · Strata**. Files is the existing screen,
unchanged. The control is hidden when there is no inventory, by the same rule
that hides the breadcrumbs. ⌘1, ⌘2, ⌘3 switch. The browsing location is shared:
opening a folder in Files and switching to Changes shows that folder's changes.

**Layout, top to bottom.**

1. **Right now.** A strip shown only while something under the current
   location grew or shrank by more than 100 MiB in the last ten minutes:
   "Right now: Downloads +2.1 GiB in the last 5 min · Caches +300 MiB". Hidden
   otherwise, and never shown for a disk that is not watching, is paused, or is
   disconnected. Fed by the deltas each refresh already computes, kept in a
   ten-minute in-memory ring. Nothing runs when nothing changes.

2. **Timeline.** A horizontal strip of ticks, one per retained snapshot, up to
   23, plus **Now** at the right. One tick is the comparison point. Above it:
   "Comparing now with **yesterday**" and a menu: *Yesterday · A week ago · A
   month ago · A pin… · Pick a day…*. A **Play** button steps from the oldest
   tick to Now at four ticks per second, so a full run is under six seconds,
   and stops at Now. It never loops (rule 5). Space plays and pauses, ← and →
   move one tick, Esc stops. Beneath: "Since yesterday: +24.1 GiB, −3.2 GiB,
   4,120 items changed, that DiskBop noticed."

3. **Folder deltas.** The folders and packages in the current location, each
   row: name, size then → size now, the delta with a sign and a glyph
   (`arrow.up.right` grew, `arrow.down.right` shrank, a "new" pill appeared, a
   "gone" pill disappeared), sorted by absolute delta. → and Return open a
   folder, as in Files. The checkbox adds the folder to review, as in Files,
   because review is the only way anything moves (rule 4). Files in the
   location get a "new" or "changed" marker only when the comparison point is
   within the change ring's seven-day window; beyond it the answer is at folder
   level and the tab says so under the timeline: "Older than a week: folders
   only."

4. **What disappeared.** Files and folders removed in the last seven days,
   newest first: name, where it was with the full path middle-truncated, the
   size it had, and "gone since Thu 3:12 pm" with "last seen at 2:58 pm" on
   hover (rule 8). A move within one refresh shows as "moved to Documents/Old",
   not as a disappearance. Items DiskBop itself moved read "moved to the Trash
   by you". Rows here have no checkbox and one action, **Show where it was**,
   which opens the parent folder in Files. A search field filters by name.

**Pins.** *Pin this day* beside the timeline writes a snapshot now and names
it, in a text field of up to 40 characters with the placeholder "Before…". A
pinned snapshot is exempt from retention. At most ten pins per disk; a pin is
removed from the timeline menu. Pins live in `pins.json` beside the snapshots.

**Copy for the empty and partial states.**

- No history yet: "DiskBop starts remembering from today. Come back tomorrow
  to see what changed." The Right now strip still shows if anything is growing.
- One snapshot: Now is compared with it; the menu offers only that day.
- Nothing disappeared: "Nothing has disappeared in the last week that DiskBop
  noticed."
- Not running for part of the window: one grouped entry, "Changed while DiskBop
  wasn't running, between Tue 6:10 pm and Wed 9:02 am", expanded on click. It
  comes from a diff of the index as loaded and the index after the launch
  reconciliation, and carries the range, never a point in time.
- Paused: snapshots stop and the tab says "File updates are paused, so history
  stopped on 3 June."
- Disconnected: the timeline works from the history on disk; Right now is
  hidden; the amber banner from Files is shown above.
- Encrypted: "History for an encrypted disk is kept only while it is unlocked."
  Snapshots for it live in a memory ring of at most seven and are dropped on
  lock (rule 6).
- A folder unreadable on either side: the row shows "at least" on the readable
  side and no delta (rule 7).

**Accessibility.** The timeline is a slider whose value text reads "12
September 2026, 3 of 23". A delta row reads "Downloads, 24 gigabytes, up 20
gigabytes since yesterday". Play is a toggle button labelled "Play the
timeline". Reduce Motion turns playback into stepping with no transition.

**Acceptance.**

- On every `RefreshTests` fixture, the diff between the snapshot taken before
  the change and the index after it equals the diff of two fresh scans.
- A directory whose inode was reused for a different name shows as gone plus
  new, never as changed.
- A move within one refresh batch appears once, as a move.
- A folder unreadable on one side shows no delta.
- Play stops at Now and the process shows no wakeups afterwards.
- Retention keeps exactly the documented set after 400 simulated days.

---

## Strata

**Purpose.** The anti-treemap. A treemap says where the bytes are; strata says
when they were last changed. It uses one column, `modified`, over files only,
because a folder's date is its newest child and would count twice.

**Layout.** Horizontal bands stacked with the oldest at the bottom, one per
calendar year that has data, thickness proportional to allocated bytes, with a
minimum height of 14 pt so a thin year is still legible; when any band is at
the minimum, a footnote says "Some years are drawn at minimum height." An
**Unknown date** band sits at the very bottom, hatched, never merged into a
year. Each band shows its year, bytes and item count. The bands tint from
`Palette.accentSoft` for the newest to `Palette.accent` for the oldest; the
tint is decorative and every band carries its label (rule 9).

**Scope.** The current browsing location, so the strata of a folder are the
strata of its subtree. Files only in iCloud contribute no allocated bytes and
are noted: "n items only in iCloud take no room here." Symlinks are zero, as
everywhere. When the subtree has unreadable folders, the header says "at
least".

**Copy.** Header: "When things were last changed". Subtitle: "Last changed means
the file's contents were modified. It is not when it was last opened." Footer:
"A folder's date is the newest file inside it, so only files are counted here."

**Interaction.** Clicking a band switches to Files with the age filter set to
that year, which needs a new `FileQuery.Age.between(from, to)`, from inclusive
and to exclusive, shown in the age menu as "In 2019". ↑ and ↓ move between
bands, Return opens one.

**Accessibility.** Each band is a button labelled "2019, 40 gigabytes, 1,204
items".

**Acceptance.**

- The bands sum to the allocated bytes of the files in scope.
- No unknown date lands inside a year.
- Clicking a band lists exactly that band's items.
- The pass over a million entries stays within its budget (below).

---

## Twins and Elsewhere

**Definition.** Two entries are twins when their name bytes, logical size and
modification second are equal, neither is a symlink, and neither is a second
name for bytes already counted (`duplicateLink`). Packages are compared as
whole items: name, rolled-up logical size and newest date inside. Files inside
packages are never matched on their own. A twin can be on another disk or in
another folder of the same disk; the copy says which.

**Computation.** A 64-bit hash of those three fields per file and package,
built per inventory on demand off the main thread, cached in memory, and
rebuilt when the inventory changes. It is never written into the index, so the
snapshot format stays at version 1. Lookup is a dictionary from hash to
(disk, node) across every loaded inventory. Disconnected disks' saved indexes
are loaded lazily the first time twins are needed and released when the window
closes. An encrypted disk takes part only while unlocked.

**Where it appears.**

- *File row.* A small `square.on.square` glyph after the size when a row has a
  twin. Hover: "Same name, size and date as a file on Studio drive, last seen
  3 June. DiskBop compares names, sizes and dates, never contents."
- *Review sheet.* A line under the path: "Also on Studio drive, same name, size
  and date." or "Also in Documents/Old on this disk." Two or more: "Also on 2
  other disks." A disconnected disk carries "last seen 3 June". When there is
  no twin, nothing is said. Absence of a twin is not evidence of anything
  (rule 2).
- *Filter bar.* A fourth menu, **Elsewhere**: *Any · Has a twin on another
  disk · Has a twin on this disk · No twin on the disks DiskBop knows*. Its
  first use shows "Comparing with 3 other disks…" inline until the tables are
  built. This is `FileQuery.elsewhere`.
- *The Drawer's Compare.* Choose two disks and get three figures: "Only on
  Blue Lacie: 120 GiB, 3,400 items · On both: 400 GiB · Only on Backup: 80
  GiB." Each opens the relevant disk's Files with Elsewhere set against the
  other disk. Beneath: "Matched by name, size and date. A file that was renamed
  or saved again counts as different."

**Acceptance, on two fixture disks.**

- The same file on both is a twin; renamed or re-saved, it is not.
- A hard link's second name is skipped.
- Two packages with the same contents match at package level only.
- A dataless twin is shown with its "only in iCloud" note.
- The Elsewhere filter's result equals the hand-computed set.

---

## The Drawer

**Purpose.** Everyone with external drives has a drawer of them. The Drawer is
that drawer, legible: which drive holds what, when it was last seen, and where
it physically is.

**Route.** A sidebar item **The Drawer** below *Your disks*, with a count of
unplugged disks. It lists every disk DiskBop has seen that is not connected
now. When a drawer disk is plugged in it leaves the Drawer within one volume
refresh and its note shows on its card on Your disks, under the subtitle.

**Screen.** A header, "The Drawer", with "Every disk DiskBop has seen that
isn't connected right now." A search field at the top searches names across
all drawer disks; a toggle *Include connected disks* widens it. Results show
name, disk, path, size and date. **Reveal in Finder** is offered only when the
disk is mounted; otherwise **Look through** opens the disk's files in its
disconnected state.

**Cards**, in the same grid as Your disks:

- Dimmed artwork, name, subtitle.
- "Last seen 3 June · 684 GiB free then."
- A one-line **Where is it?** field, up to 80 characters, placeholder "e.g.
  blue one, top drawer". Stored as `DiskRecord.note`.
- **What's on it**: the five largest folders from the saved index, with sizes.
- Actions: **Look through**, **Save label as PDF…**, and a menu with *Compare
  with…* and *Forget this disk…*.
- Forget confirms: "Forget Blue Lacie? Its saved file list, history and note
  will be deleted from this Mac. Nothing on the disk itself changes." It
  deletes the index, the history folder and the record.
- Encrypted: no *What's on it*; instead "No file list is kept for an encrypted
  disk." The note is still allowed.
- Weak identity (no volume UUID): a footnote, "Identified by name and creation
  date. A reformatted disk with the same name could be mistaken for it."

**Labels.** *Save label as PDF…* opens a save panel with the default name
"Blue Lacie label.pdf". The page is 89 × 51 mm, landscape: the name in the
display face, "2 TB · 684 GiB free on 3 June 2026", five lines of the largest
folders with sizes, the note in quotation marks, and "DiskBop · 12 September
2026" in faint ink. For an encrypted disk the folder lines are omitted
(rule 6). Rendered with `ImageRenderer` into a PDF context and saved through
`NSSavePanel`, which needs no new entitlement. A *Save a sheet of labels…*
action on the Drawer header lays ten labels on one A4 or Letter page. Printing
directly from the app needs `com.apple.security.print`, a third entitlement,
and is a separate decision; v4 saves PDFs only.

**Accessibility.** The note field is labelled "Where this disk is kept". Cards
are keyboard-navigable in grid order.

**Acceptance.**

- A drawer disk that is plugged in leaves the Drawer on the next volume refresh
  and its note appears on its card.
- Forget removes the index file, the history folder and the record, and the
  disk reappears as *Not checked yet* if plugged in again.
- The saved PDF opens in Preview at 89 × 51 mm.
- A search across three saved indexes returns within budget, including the
  lazy load.

---

## Disk maps

**Purpose.** The "helping a relative" buyer from the business case. Two files
travel by whatever means the people already use. The app still links no
networking library.

**Saving a map.** From a disk's menu, *Save a disk map…*. A sheet first: "A
disk map lists the names, sizes and dates of every file DiskBop checked on this
disk, so someone can look through it on their own Mac. Share it only with
someone you trust with those names." A *From* field defaults to this Mac's
name. Then a save panel, default name "Macintosh HD disk map.diskbop". For an
encrypted disk the action shows "DiskBop doesn't save disk maps of encrypted
disks, so their file names never leave the disk." (rule 6).

**File.** The index snapshot bytes, unchanged, inside an envelope: a magic,
a version, the *From* label, the save date, the disk name, the capacity reading
at that moment, the root and authorised scope paths, and the unreadable count.
It never contains a bookmark or a device id, and a byte-level test proves it.
The `.diskbop` type is declared in `Info.plist` so a double-click opens DiskBop.

**Opening a map.** *Open a disk map…* on the Your disks header and in the File
menu, or a double-click. The file is copied into `Postcards/` so the original
can be deleted. It appears on Your disks under a **Disk maps** heading, below
the real disks, and in the sidebar under the same heading. The card: external
artwork, dimmed, with an `envelope` badge; name "Dad's Macintosh HD"; subtitle
"Disk map from Dad's Mac · saved 12 September 2026"; "18.4 GiB free of 256 GB
when it was saved"; state "Disk map"; one action, **Look through**.

**Looking through a map.** Files, Strata, browsing, filters and Elsewhere all
work. Changes is hidden, because a map has no history. No Trash exists
anywhere: rows have no trash action, Backspace does nothing, and the review
bar's button reads **Save a list for Dad…** instead of Review. That writes
"Dad's Macintosh HD list.txt": a header line, "Items flagged in DiskBop by
Romain's Mac on 14 September 2026 from the disk map 'Dad's Macintosh HD'.
Nothing has been moved. Open this in DiskBop on the Mac the map came from.",
then one path per line with its size. A map older than 30 days shows a banner:
"This map is 34 days old. The disk has probably changed since."

**Opening a list.** *Open a list…* while the matching disk is selected shows a
sheet, "8 items flagged by Romain's Mac on 14 September". Each row shows the
name, path and the size now, re-resolved by path against the live index:
"not found" if missing, "changed since" if the size or date differ from the
list. Each row has its own **Choose** button, which adds the item to the review
selection. There is no *Choose all* (rule 3). From there the normal review bar
and sheet apply, with the identity re-check (rule 4).

**Acceptance.**

- A fixture exported and re-opened yields the same tree.
- `requestTrash` on a disk map is refused, and the review bar shows the list
  action.
- A list round-trips; a file moved since resolves as not found.
- The map file contains no bookmark bytes and no device id.

---

## Allowances

**Purpose.** Envelope budgeting for disk space: give a folder an allowance, and
the app says when it is over. Nothing is deleted and nothing is chosen for
review (rules 3 and 4).

**Setting one.** *Give this folder an allowance…* in a folder row's context
menu, and *Allowances…* in the disk's menu to see them all. A sheet shows the
folder's path and a picker: 1, 5, 10, 20, 50, 100, 200, 500 GiB, or a custom
figure. Stored per disk in `DiskRecord.allowances` as path to bytes, at most 20
per disk.

**Shown.** In the folder's row, a pill after the size: "12 GiB of 20 GiB
allowance" in faint ink, or "over its allowance by 4.1 GiB" in `Palette.warning`
with a `gauge.with.needle` glyph. On the disk card, one line naming the largest
overage, "Downloads is over its allowance by 4.1 GiB", with "+2 more" when
several are. Not in the menu popover. A notification only if the weather
notification setting is on, once on crossing, at most once per disk per 24
hours. The comparison is against rolled-up allocated size; a folder with
incomplete coverage reads "at least".

**Rules.** Crossing is detected on refresh with 5% hysteresis so the card does
not flap. A folder that no longer resolves shows in the Allowances sheet as
"folder not found" with a Remove button.

---

## Year in files

**Purpose.** A truthful recap, templated, never generated. Shown on demand from
the Changes tab menu, *Show this year so far*, and offered once during the
first fourteen days of January when at least 90 days of history exist.

**Content**, from the monthly snapshots, the change ring and the capacity log:
bytes added, bytes removed, net; the busiest day; the folder that grew most;
the folder that shrank most; items moved to the Trash through DiskBop; the
oldest file by last-changed date; the largest single item. Every figure is
labelled "that DiskBop noticed". A sheet with the mascot, six tiles and *Save
as image…* through a save panel. No streaks, no scores, no sharing.

---

## Bop, faces and the speedometer

- **Bop.** Clicking the mascot on a card re-reads that disk's capacity; on the
  sidebar, every connected disk's. The mascot tilts for 400 ms, a transform of
  the existing PNG and not a redraw, which the design notes require. Tooltip:
  "Bop to check space." Reduce Motion removes the tilt.
- **Faces.** Three states are defined now so artwork can be dropped in later:
  *resting* when no disk is updating and nothing grew in ten minutes; *alert*
  while a scan runs; *concerned* while any disk is Filling fast. The artwork is
  generated from the prompt in [avatar.md](avatar.md) and cut out with
  `Scripts/make-icons.swift`; that is a design task, not code, and until it
  exists the mascot has one face. A face changes on an event and never animates
  between states.
- **Speedometer.** While a scan runs, the disk header shows "1,940,000
  entries/s · 412,000 read", derived from `ScanPhase.reading` deltas and
  updated only when a phase event arrives. When the scan ends it reads "Read
  100,563 items in 0.05 s" until the next state change or navigation.

---

## History on disk

```
Application Support/DiskBop/
  Indexes/<identity>.idx            as today
  History/<identity>/
    days/2026-09-12.hst             directory snapshot, one per retained day
    changes.log                     file-level change ring
    capacity.log                    capacity readings
    pins.json
  Postcards/<uuid>.diskbop
```

**Directory snapshot.** A magic of its own, a version, the count, the root path,
the time taken, and coverage flags; then the columns for directories and
packages only: `fileID`, `parentFileID`, `allocatedSize`, `logicalSize`,
`descendants`, `flags`, `nameOffset`, `nameLength`, then the names blob, then
the same eight-bytes-at-a-time checksum the index uses. Identity for joins is
the triple (`fileID`, `parentFileID`, name), because file ids are reused.

**When one is taken.** On the first refresh or scan that completes on a new
local date; failing that, on the existing five-minute capacity tick when the
date has rolled over; failing that, at launch when the last snapshot is older
than 24 hours. Never while file updates are paused. Never to disk for an
encrypted volume (rule 6).

**Retention.** Seven daily; the last of each ISO week for four weeks; the last
of each month for twelve months; every pin; a hard cap of 250 MB per disk after
which the oldest monthlies go first. Retention runs after each write. *Forget
history* in the disk's menu deletes the folder.

**Change ring.** Append-only records: the time noticed and the previous refresh
time (rule 8), an op (added, removed, changed, moved, trashed by DiskBop), the
identity triple, the new parent for a move, sizes, date, kind, flags and the
name bytes. Names are copied at write time because `Inventory.compacted()` can
drop tombstones. Kept for seven days or two million records, whichever comes
first, and rewritten when 20% over. A launch after time away appends one range
record covering the gap.

**Capacity log.** `(readAt, available, total)`, at most one per five minutes,
30 days.

**Budgets at a million entries, about a hundred thousand directories.**

| File | Size |
| --- | --- |
| One daily snapshot | ~7 MB |
| Full retention, 23 snapshots | ~160 MB |
| Change ring, a heavy week of 100k changes a day | ~50 MB |
| Capacity log | ~140 KB |

---

## Changes to the core

- `RefreshOutcome` gains `changes: [NodeChange]`: node, op, and the previous
  parent, sizes and date. A full scan reports none, because there is no
  before; the launch reconciliation uses the diff instead.
- `InventoryDiff`: two inventories, or an inventory and a directory snapshot,
  joined on the identity triple, yielding added, removed, changed and moved
  lists and per-directory deltas. Its test is the equivalence with refresh on
  every `RefreshTests` fixture.
- `DirectorySnapshot`, `ChangeLog` and `CapacityLog`: write, read, retain. No
  UI, all tested.
- `Weather`: a pure function from readings to a band, a day figure and a
  hysteresis state.
- `Twins`: the hash, the tables and the cross-inventory lookup.
- `Strata`: the pass over `modified`, `allocatedSize` and `flags`.
- `FileQuery.Age.between` and `FileQuery.elsewhere`.
- In the app: a `.drawer` route; a `Disk.State.map` for disk maps;
  `DiskRecord.note` and `DiskRecord.allowances`; a history store that owns the
  paths and retention; the notification service; the label renderer; map and
  list import and export.

## Settings

Two new switches and nothing else. Notes and allowances are per-disk data.

- *Keep a history of watched disks*, on. Off stops writing and deletes nothing;
  a *Forget all history…* button beside it does.
- *Tell me when a disk is filling fast*, off. Turning it on asks for
  notification permission.

## Screens to render

`ScreenshotTests` gains, in both appearances: `11-changes`, `12-strata`,
`13-drawer`, `14-label`, `15-map-files`, `16-map-list`, `17-menu-weather`, and
`18-year`. The Your disks screenshot gains a card with a weather line and a
card with an allowance overage. Sample data must include a disk with eight days
of history, one with none, an encrypted one, a disk map, two drawer disks with
notes, and one weak-identity disk.

## Performance budgets

Release build, M1 Max, a million entries, warm cache, measured with additions
to `Scripts/benchmark.sh`.

| Operation | Budget |
| --- | --- |
| Write a directory snapshot | ≤ 50 ms, off the main thread |
| Load 23 snapshots for the Changes tab | ≤ 100 ms |
| One timeline step, diff and list | ≤ 16 ms |
| The disappeared list for seven days | ≤ 10 ms |
| The strata pass | ≤ 5 ms |
| Build one disk's twins table | ≤ 20 ms, off the main thread |
| Twin lookup for one review row | ≤ 1 ms |
| Search across five drawer disks | ≤ 100 ms cold, ≤ 10 ms warm |
| Weather | ≤ 1 ms |
| Idle | unchanged: no new timers, no new wakeups |

## Tests and gates

**Unit and integration.** `HistorySnapshotTests`, `InventoryDiffTests` for the
refresh equivalence, `ChangeLogTests` for move detection, the gap record and
the cap, `CapacityLogTests`, `WeatherTests` for bands, hysteresis and too
little data, `TwinsTests`, `StrataTests`, `DiskMapTests` for the round trip,
the refused Trash and the absent bookmark bytes, `AllowanceTests`, and
`LabelTests` for the page size. The idle measurement runs before and after.

**Usability gate**, in the house form from [mvp-ux-v2.md](mvp-ux-v2.md): five
fresh Mac owners, synthetic data, no coaching. Each must be able to read the
weather line and say it is an estimate from the past week; find what grew most
since last week; find which unplugged disk holds a named file and say where
that disk is from its note; explain that a twin means the same name, size and
date and not a verified copy; and open a disk map, flag two items, and know
that nothing was deleted. Every tester must still explain the Trash sentence.
No new surface may move a file during the session.

## Out of v4

A treemap. Duplicates by content. Cache or app cleaning. Uninstalling.
Anything automatic. Anything AI. Direct printing, pending the entitlement
decision. Face artwork, a design task. History for network volumes, which are
not watched. Menu bar icon badges. Any export other than disk maps, lists,
labels and the year image.

## Pricing

**$4.99, or €4.99, once, on the Mac App Store**, with the free signed build on
GitHub carrying the same features. In the v3 arithmetic at a 15% commission,
about 645 sales a year cover the €2,020 maintenance budget at this price. The
€2.99 launch proposal is withdrawn: at $2.99 GrandPerspective sells a
photograph of one disk, at $9.99 DaisyDisk sells a prettier one, and neither
remembers, cross-references or forecasts. DiskBop at $4.99 is the only one
that does, and does all three faster than either takes a single picture.
