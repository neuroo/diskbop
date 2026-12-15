# DiskBop

A macOS app that watches disks, indexes what is on them, and helps someone
decide what can go. Apple silicon, macOS 14+, Swift 6, no third-party
dependencies.

## Commands

```bash
swift test                                    # the suite, ~7s
swift test -c release                         # release mode, where the scanner ships
swiftlint lint --strict                       # must be zero before committing
Scripts/build-app.sh                          # dist/DiskBop.app, arm64, ad-hoc signed
Scripts/package.sh                            # .dmg and .zip
Scripts/benchmark.sh [path]                   # the scanner and index numbers
swift Scripts/make-icons.swift                # regenerate App/ assets from img/
swift test --filter AgentLoopTests               # the agent's loop, driven in process
DISKBOP_SCREENSHOTS=img/screenshots swift test --filter ScreenshotTests
DISKBOP_BENCHMARK=1 swift test -c release --filter Throughput    # every budget
DISKBOP_BENCHMARK=1 swift test -c release --filter BrowsingTests # what a click costs
Scripts/verify-release.sh                     # what a release would publish
Scripts/measure-idle.sh 60                    # what the running app costs idle
Scripts/measure-idle.sh 60 DiskBopAgent      # and what the background agent costs
DISKBOP_BENCHMARK=1 swift test -c release --filter FootprintTests  # what a scan holds
```

Two suites are opt-in because of what they do to the machine:

```bash
DISKBOP_BENCHMARK=1 swift test -c release --filter mediaScreens  # the Reel's budgets
DISKBOP_VOLUME_TESTS=1 swift test --filter OffloadVolumeTests     # attaches two RAM disks
```

`OffloadVolumeTests` is the feasibility gate for Offload: it makes two real
volumes with `hdiutil`, copies a file across, verifies it, and checks the
original went to the Trash. The cross-volume path cannot be exercised any other
way — two folders on one disk are a rename, not a copy.

Dead-code rules need a compiler log:

```bash
swift build --build-tests -v > /tmp/build.log 2>&1
swiftlint analyze --strict --compiler-log-path /tmp/build.log
```

## Layout

| Path | What it is |
| --- | --- |
| `Sources/DiskBopCore` | scanner, index, filters, snapshot format, history and diffs, twins, disk maps, allowances, the media tables. All the testable logic, no UI. |
| `Sources/DiskBopKit` | the app: discovery, capacity, watching, Trash, every view |
| `Sources/DiskBop` | `main.swift`, which calls `DiskBopApp.main()`. Nothing else. |
| `Sources/DiskBopAgentCore` | the background agent's loop: what it takes up, what it watches, what it writes. DiskBopCore only, no UI, and a library **so a test can drive it**. |
| `Sources/DiskBopAgent` | `main.swift`, which constructs the loop and calls `dispatchMain()`. Nothing else. |
| `Sources/DiskBopFixtures` | fixture trees, shared by both test targets, shipped by neither |
| `App/` | `Info.plist`, entitlements, asset catalog, icon set |

The app is a library plus a three-line executable **so its views can be rendered
and looked at without a Mac in front of them**. `ScreenshotTests` renders every
screen in both appearances from sample data; CI runs it. That is also where the
README's pictures come from, so they cannot drift from the app.

## The record layout

`AttributeRecords.swift` parses `getattrlistbulk` output at fixed byte offsets.
Two things about the packing are **not** what `<sys/attr.h>`'s bit order
suggests, both found by measurement and both load-bearing:

- **`ATTR_CMN_ERROR` is written second**, straight after the returned-attribute
  set, not at its bit position near the end of the common group. An entry that
  failed carries only those two fields, so they have to come first.
- **The file group is absent entirely for anything that is not a regular file or
  a symlink.** A directory's record simply ends after the common group, so
  records are variable-shaped and `returned.fileattr` is what says which shape
  arrived. Reading a directory as though it carried sizes yields the *next*
  entry's bytes as its size.

- **The extended group (`forkattr`) is packed after the file group**, so the
  clone id sits at 92 bytes into a file's record and at 72 into a directory's,
  which has no file group. Same variable shape, same tripwire.

**What a scan asks for is measured, not assumed.** `ATTR_CMNEXT_CLONEID` — the
identity of a file's bytes, which is how two duplicated videos are told apart —
is free: 2,120,000 entries/s with it, the same without. Its companion
`ATTR_CMNEXT_CLONE_REFCNT` is not: it drops the same scan to 1,220,000, three
runs each, alternating. APFS evidently goes and counts. So DiskBop asks for the
id and counts the copies inside its own index, which is the number a person can
do something about anyway. Measure before adding an attribute; "it comes from
the same syscall" is not the same as "it is free".

`AttributeLayoutTests` is the tripwire: every field of every entry is checked
against `lstat` on a fixture built for the purpose, and against a live system
directory. If a future macOS packs these differently, that test fails rather
than the app showing someone a wrong size. A filesystem that returns a different
attribute set than it was asked for is caught at runtime too — the reader throws
and that directory is reported unreadable instead of parsed as nonsense.

## Speed

Measured on an M1 Max, macOS 26.6, internal APFS SSD, warm, 100,563 entries,
best of three: **2.15M entries/s** with four workers, against **94k/s** for a
tuned `FileManager` enumerator. A thousand files
appearing in one folder is an **8.2 ms** refresh, against 46 ms to rescan the
tree. A million-entry index loads in
**20.6 ms**, filters in **2.6 ms** and searches its names in **5.1 ms**.

What makes that true, in the order it matters:

- **`getattrlistbulk`**: hundreds of entries per syscall, with sizes and dates
  attached. `readdir` + `stat` is one syscall per file.
- **`openat` from the parent's descriptor**: no path is ever built or re-walked.
  `DirectoryHandle` is a class, so ARC keeps exactly the descriptors still
  needed and closes each one as the last pending child is opened. A depth-first
  frontier therefore holds about one descriptor per level of the tree.
- **No allocation per entry**: names go into a packed `ContiguousArray<UInt8>`;
  kinds are classified from the raw bytes through a `UInt64`-packed extension
  table rather than a `String`.
- **Columns, not records**: a filter reads two or three columns end to end.
  56.5 bytes per entry, and the snapshot file *is* the columns, which is why
  reopening a disk is a mapped read and a memcpy per column.
- **Readers on dedicated threads, one assembler**: reading blocks, assembling
  does not. Keeping assembly single-threaded is what lets the index be written
  without a lock *and* guarantees a child is numbered after its parent — which
  is what makes the rollup one backward pass.

Three things that looked harmless and were not, all found by benchmarking:

- **A screen's cost is what the screen does.** The Reel's first paint was
  measured as the one call that builds its list, 84 ms, while the tab also
  counted twelve lens chips and grouped everything into events first: 352 ms
  in total. Counting walks the items once now rather than running twelve
  filters and twelve sorts, and the same-shot grouping keys off a name's bytes
  rather than building a lowercased `String` and an array per photo. 352 → 189
  ms at two hundred thousand items. Benchmark the screen, not the function.

- **The child index was a `[Int32: [Int32]]`.** It is built at the start of
  every refresh, and hashing a million keys cost more than the refresh. It is
  three linear passes over one column now (`ChildIndex`, compressed sparse row).
- **The snapshot checksum walked bytes one at a time**, which made reading a
  57 MB index take 234 ms — twenty times the read it was protecting. Eight bytes
  at a time: 18.5 ms.

**A benchmark carries the budget it was written against.** Every figure the v4
specs promise is a `measure(_:budget:)` call, and a run prints ✓ or ✗ beside
each one, so nobody has to hold a spec open to know whether the app still keeps
its word. It does not fail the test: these run on whatever machine is free
under whatever load, and a benchmark that goes red on a busy laptop is one
people learn to ignore. Every benchmark that carries budgets prints the load
average first, and says so when it is high enough that a ✗ proves nothing —
the twins table is 16 ms at a load of 3 and 20.5 at a load of 5, almost all of
it in allocating its 32 MB against whatever the page cache has left.

**Three figures were ✗ and are not any more.** They are worth reading together,
because each was slow for a different reason and only one of them was the
reason anybody would have guessed:

- **The strata pass, 6.7 → 4.6 ms.** It walked the tree to avoid descending
  into packages — but a package's contents already carry `insidePackage`, so
  for the whole disk, which is what the screen opens on, there is nothing to
  walk: three columns read end to end answer the same question. The walk stays
  for a scoped view. The other 2.3 ms was `YearTable.year(of:)` reaching its
  array's buffer a million separate times; `withDaysBanded` hands it over for
  the length of one pass.
- **The twins table, 30 → 16 ms.** The `[UInt64: Int32]` was two thirds of it,
  and dropping Swift's hashing of a value that is already a hash only bought a
  third of that back. **What it actually cost was memory**: a million entries
  landing in random slots across a separate key array and value array. One
  `UInt64` per slot — the node in the low half, the fingerprint's high half as
  a tag — halved the misses. Hashing the name eight bytes at a time rather than
  one took the rest.
- **Searching five drawer disks, 14.7 → 5.2 ms.** Here the guess was wrong.
  Binding the columns for the loop is the fix that had worked twice before and
  it bought 0.8 ms; the cost was the substring scan trying the needle at every
  offset of every name. A Boyer–Moore–Horspool skip table made the common case
  one comparison a name instead of fifteen. **Measure before choosing the fix,
  not only after applying it.**

**And a fourth, which was not in any spec because nobody had measured it.**
The scanner's figures are about reading a disk; nothing measured *a click*.
When `BrowsingTests` finally did, the query behind opening a folder was
**0.02 ms** and putting the forty rows it returns on screen was **107**. All of
it was the view, and **sixty per cent of it was one control**: the tick beside
each row was `.toggleStyle(.checkbox)`, which is an `NSButton` bridged into
SwiftUI, rebuilt for every row on every redraw. `TickBox` draws it instead —
still a `Toggle`, so it is still announced as a checkbox and still works from
the keyboard — and a screenful of rows went **107 → 45 ms**. The same style is
used everywhere a tick is repeated down a list: Files, Changes, Duplicates,
Media and the Space screen.

A custom `ToggleStyle` has to carry the accessibility the built-in one gave
away for free, and this is exactly where that gets dropped. `TickBox` adds the
traits, the value and the action itself, and `labelsHidden()` is no help — it
is an instruction *to* the style, so the style holds the label at zero size
instead. Every tick that was `Toggle("")` now has a name, which is a thing
neither style was giving VoiceOver before.

What is left in a `FileRow` is spread across it rather than sitting anywhere:
taking out the context menu changes nothing measurable, the divider between
rows nothing, the focus ring nothing. The one piece still worth eight
milliseconds is the Show in Finder button, and a real button is worth eight
milliseconds. **`BrowsingTests.rowCost` is still ✗ at about three frames and
says so** rather than having its budget moved to meet it.

Two of those three replace an obviously-correct implementation with a subtler
one, so each got a test that holds it against the obvious one over every
awkward case: `StrataTests.bothPassesAgree` puts the linear pass beside the
walk, and `QueryTests.searchSkipsWithoutMissing` puts the skip table beside
Swift's own `contains`. Both fail if the clever version is wrong by one.

Putting the budgets in was worth more than the marks: it immediately caught two
benchmarks that were not measuring what they said. The media screens ran at
199,000 photos against budgets written for 100,000 — `mediaShare: 10` puts
*two* files in ten in the media mix, not one — so every media figure ever
published was for twice the stated workload. And the Drawer's "cold" search
searched five inventories that had never left memory, which measured the warm
case twice and called one of them cold; it writes them out and reads them back
now, which is what opening the Drawer actually does. **A label is not a
measurement.** If a figure is named "cold", something has to have been cold.

Measure before and after any change to `DirectoryScanner`, `DirectoryReader`,
`InventoryQuery` or `InventorySnapshot`, in release mode, with
`Scripts/benchmark.sh`. It prints the machine's load average and refuses to
present a busy run as a measurement: the enumerator baseline is latency-bound
and suffers worst under load, which quietly flatters the comparison.

**Where the next optimisation starts, if one is wanted.** Throughput roughly
doubles from one worker to two, gains little from two to four, and nothing from
four to eight. That plateau is a serial limit somewhere — the single assembler
thread is the obvious suspect, but the per-directory syscall count rules out the
enumeration itself (two `getattrlistbulk` calls per directory, about 178 entries
each). **Profile it before touching it.** Guessing at that shape of problem
produces a rewrite that is no faster and a week of lost invariants.

**A refresh used to pay for the whole disk before it did anything at all.**
`ChildIndex` was rebuilt on every refresh — 0.78 ms at 100k entries, 7.6 ms at
a million, 22.9 ms at three million — whatever changed. It is patched now, as
the refresh appends: 0.03 ms for a thousand files arriving in one folder, at
any of those three sizes. The map goes into `InventoryRefresh.apply` and comes
back out of it, so the app's browsing copy and the refresh's working copy are
one map rather than two built at different moments.

**A patched map has to be indistinguishable from a freshly built one**, and
that is the whole of its safety. New nodes are numbered after everything
already in the index, so a folder's appended tail is in the same ascending
order the build pass would have produced; `RefreshTests` holds every fixture it
refreshes against a rebuilt map, node by node, and `ChildIndexTests` covers the
cases where patching could plausibly diverge. Two things keep it honest.
**Compaction renumbers every node**, so `apply` owns the compaction as well as
the map and hands back `nil` when it renumbers — a caller cannot compact behind
the map's back. And a map that does not account for the index it is handed is
refused and rebuilt rather than read.

**The last cost of that shape was a set of hard links.** Every refresh walked
the whole flags column up front to learn which names were carrying the storage
for shared bytes — 1.5 ms on three million entries — to answer a question that
only arises when a hard link turns up, which almost no refresh does. It is
built on demand now: a refresh with a carried map and nothing dirty costs
**0.00 ms** at three million entries, against 1.52 ms. Building it late also
fixed a wrong answer, which is the usual shape of these: a name removed earlier
in the same refresh no longer holds a claim on bytes it has stopped carrying,
so a replacement arriving behind it carries them instead of both names
reporting zero.

The trade is memory, and it is worth saying out loud: the map is about eight
bytes an entry, so keeping it costs ~8 MB per million entries per watched disk,
in the agent as well as the app, against an index that already costs 56.5.

The debounce also **scales with the index**, from 400 ms up to 2 s, so a busy
tree folds a dozen bursts into one refresh.

Measured on a watched three-million-entry home folder while it was genuinely
being written to: **0.27% of a core**, settling to nothing when the writes stop.

**Searching stays on the thread that draws, and that is a decision.** It reads
the whole index, so it was moved off — which worked, and left the previous
answer on screen while the new one was on its way. The filter chips then said
"at least 954 MiB" over a list that still held a 17 MiB PDF: the app saying
something untrue about somebody's disk, which is worse than any number of
dropped frames. `ScreenshotTests.filteredScreen` renders that screen, which is
how it was caught, and the rendered picture is the only place it showed.

The figure that settles it is in `ThroughputTests.filterMillionEntries`: a
search of **five million entries — the largest index `Settings.maximumEntries`
allows — is 23 ms**. One dropped frame per keystroke, on the biggest disk
anybody can reach, against a wrong list on every disk. If this is ever
revisited, the thing to build first is an honest in-flight state; moving the
work is the easy half.

**Worker counts are tuning values, not truths.** One worker on a spinning disk
is not a limitation, it is the fast answer: several readers on one head turn a
sequential walk into a seek storm. `MediaProbe` asks the I/O registry what the
volume is stored on, because "external" is not the question — an external SSD
wants the parallel path and an internal fusion drive does not.

## Invariants

These are what the tests actually protect. Breaking one is a silent correctness
bug, not a style issue.

- **A refresh must leave the index exactly as a full rescan would.** Every test
  in `RefreshTests` changes a fixture, refreshes, and compares against a fresh
  scan. Totals are carried up as deltas, which is precisely the arithmetic that
  drifts silently.
- **A child is always numbered after its parent.** The rollup, the graft and the
  snapshot all depend on it. New nodes go on the end; removals become
  tombstones, because otherwise every node index the app is holding would move.
- **Anything holding node numbers holds `Inventory.generation` with them.**
  Node numbers belong to one state of one index, and *every* place that kept
  them across a change had decided with the entry count — which two states of
  an index share all the time: a file added and one removed, a rescan of a
  tree nobody touched. That one weak test cost four separate bugs. The child
  map answered with another folder's children and the refresh tombstoned real
  files; the duplicates report was shown as current, and its only interaction
  is "Keep this one", which chooses the others for the Trash; Sift was cleared
  only by pressing Done, so a rescan left it showing whatever was at those
  numbers and a compaction left it reading past the end; and the Reel's set
  turned stale nodes into paths for *reading dates out of files*, which is one
  of the three things this app does to a file's contents at all.

  A generation is a random 64-bit value set when an index is **built** — a
  scan, a decode, a compaction — and deliberately not when one is appended to,
  because a refresh patches the map alongside the appends and that map is
  still good. If you add something that remembers a node number, remember
  where it came from too.
- **A `ChildIndex` is a bag of node numbers, and reading one against another
  index is not a wrong answer — it is a read off the end of a column.** This
  segfaulted the app while a scan was running, in `InventoryQuery.browse`, with
  the child-index thread building the replacement on another stack. The window
  is small and unavoidable in shape: a scan assigns the new inventory and then
  *awaits* its new map, so in between the disk holds an inventory and a map
  that do not go together — and a map built from a larger index hands out node
  numbers a smaller one has no columns for. Three things close it.
  `ChildIndex.accounts(for:)` is the check `InventoryRefresh` has always made
  before reading a carried map; it was `internal`, so the app could not make
  it, and `AppModel.childIndex(for:)` now does. The scan clears the map
  *before* the await rather than after. And every walk of the map — `browse`,
  `SpaceTrail.heaviest`, `SpaceTrail.descent` — checks each node against the
  columns it is about to index, because the cost of being wrong about this
  once is not a bad list. `StaleMapTests` hands each of them a map from
  another tree outright.
- **A patched `ChildIndex` must answer exactly as a freshly built one would**,
  for every node, in the same order. A refresh patches the map as it appends
  rather than rebuilding it, so this is the same discipline the rest of a
  refresh is held to, applied to the map that walks down it.
- **One spelling per path: no trailing slash, ever.** `appendPathComponent`
  consults the filesystem and puts a slash on directories, which made a folder
  stop containing its own contents — breaking parent/child deduplication in
  review *and* the resolution of a changed path back to a node. `Inventory.url`
  appends with `.notDirectory` and `path(of:)` normalises.
- **An unknown date is not an old date.** `Inventory.unknownDate` is its own
  value, never satisfies "older than", and is offered as a separate filter.
- **A folder's age is the newest item inside it**, computed in the rollup and
  labelled that way. A folder's own timestamp is not a measure of its contents.
  The incremental path can only move that date forward, so a folder may read
  newer than it is after its newest file is deleted — the conservative
  direction, since the opposite mistake puts a folder in front of someone as a
  candidate for removal.
- **Logical and allocated sizes stay apart.** Compressed, sparse, cloned and
  cloud-only files have two different answers and only one of them is storage.
  A dataless file contributes zero allocated bytes.
- **A second name for the same bytes is counted once.** Hard links keep their
  own logical size — they are real files at real paths — and contribute storage
  once, so folder totals stay truthful.
- **Symlinks are names, not bytes.** Both size columns are zero, and the scan
  never walks through one. Both engines agree by construction.
- **Coverage is never overstated.** A directory that could not be read is
  recorded with its `errno`, and every ancestor is marked `incompleteSubtree`.
  An interrupted or denied enumeration must never look like mass deletion.
- **A map is somebody else's file list, and nothing here may touch a file on
  it.** Trashing, offloading, previewing, Sift and duplicates all refused one
  already; reading dates out of file headers did not, and the Reel merely hid
  the button. The reason is sharper than "there is nothing here to open": a
  map's paths came off another Mac and are perfectly ordinary, so a
  `/Users/…/Documents/…` in one resolves on this Mac too — to a different
  person's file. `MapIsReadOnlyTests` holds every one of those refusals.
- **Packages are one item.** A file inside an app or a photo library is offered
  for review *as* the app or the library. Package detection is by extension in
  both engines, deliberately, so the two can never disagree.
- **Identity is re-checked immediately before a Trash operation**: path, inode,
  kind, size *and* modification time. File ids are reused, so a cached identity
  alone could authorise moving a different file, and size alone misses a
  document saved over in place.
- **What the app moved to the Trash itself leaves the index at once, without
  waiting for a re-read.** A refresh cannot run while a full scan is in flight
  — racing it would throw one of the two answers away — and a scan of a
  three-million-entry disk runs for minutes. Everything somebody trashed in
  that window sat in the list as though nothing had happened, which is the app
  saying something untrue about a file it moved itself. A change noticed from
  outside is only a hint about which directory to look at again, and waits its
  turn; this is not a hint. `InventoryRefresh.forget` takes the paths out
  directly, through the **same** `remove(subtreeAt:)` a refresh uses, so a
  folder's total comes down by exactly what left and a hard link's storage is
  handed to a surviving name. The re-read of the folders still happens
  afterwards and finds them already gone, because removing something twice
  does nothing. `ForgetTests` holds it against a rescan, which is the rule
  every other part of a refresh is held to.
- **A dirty directory is read even when its parent is dirty too.** Re-reading a
  parent lists that parent's own entries; it learns nothing about what changed
  inside a child directory that already existed. FSEvents names both routinely,
  and skipping the child on the grounds that the parent covered it silently
  stopped tracking those changes. Shallowest first, so a removal cascades
  before anything below it is visited.
- **A disk has one token, and you may only write back what you claimed.** Both
  a full scan and an incremental refresh claim `Disk.scanToken` by cancelling
  whatever was there, and both check it is still theirs before touching the
  index. A refresh that took the token without following the second half of
  that rule left the scan unable to finish *or* clear `phase`, and the card
  read "Updating files…" until the app was relaunched. A refresh arriving while
  a scan runs now waits for it rather than racing it.
- **Unplugging a disk lets go of everything**, which was three things short of
  true. The scan was cancelled, the watcher stopped and the grant handed back,
  while a duplicates pass reading gigabytes, a read of dates out of file
  headers, and a copy off the disk all carried on against a path that no
  longer existed — so pulling a drive produced a screen of failures rather
  than "the disk went away". `DiskWork` is the registry `release` asks, and a
  fourth kind of long job registers there or it has the same bug. The scan is
  cancelled, the watcher stopped, the security-scoped grant handed back, and
  `accessURL` cleared — the last of those because access is only restored while it is nil,
  so a stale URL means a disk that comes back at a different mount point never
  works again. Plugging it back in starts watching again; nothing else would.
- **A folder is never inside itself.** `InventoryDiff.inside` excludes the
  folder whose id was asked for: a filesystem that reports the root's parent
  as zero — and the root's own id as zero — otherwise puts the root in its own
  change list, as a nameless row the size of the whole disk.
- **Nothing expensive runs inside a view body.** Three shipped this way and
  each one was a full pass over the index per row per redraw: the review
  sheet's "shares its storage" line, the Changes tab's row-to-node lookup, and
  the Reel's "also on Blue Lacie" sentence, which asked about every item in an
  event. They are worked out once, when the thing they describe changes, and
  handed to the view. SwiftUI redraws far more often than anyone expects.
- **Nothing on screen may outlive the index it describes.** The Space screen
  carries the columns somebody did not touch across a click, which is what
  makes opening a folder cheap. It must not carry them across a change to the
  index — and "the index changed" cannot be asked of `Inventory.generation`
  alone, because a refresh appends and appending deliberately does not move it.
  This is the same fact as the node-numbers invariant seen from the other side:
  a generation says *these node numbers still mean what they meant*, not
  *nothing has happened*.
- **`contains` and `toggle` must ask the same question.** Both go through
  `reviewableNode`, or a row inside a package adds the package and then draws
  as unchosen.

## Spotlight

**A predicate handed to `NSMetadataQuery` is not checked by the compiler and
cannot be recovered from at runtime.** It is translated into Spotlight's own
query language when the query starts, and an operator it cannot express raises
an `NSException` from inside `startQuery()`. Swift cannot catch one: it goes
straight past every `do`/`catch`, out through whatever happened to be on the
stack — a SwiftUI layout pass, in the crash that found this — and into
`+[NSApplication _crashOnException:]`, which kills the app.

`kMDItemContentTypeTree IN {"public.image", "public.movie"}` is the obvious
spelling and is one of those operators. It shipped, and it took the app down
from the Media tab. The media query is an OR of equalities now.

`SpotlightPredicateTests` is the only kind of test that can hold this: it
builds a real `NSMetadataQuery` over a real temporary folder and starts it.
A refusal to run is a fine answer — a temporary folder may be outside every
indexed scope — but raising on the way there is not, and a raise takes the test
runner down rather than somebody's app. Change the predicate with that test in
front of you.

## The two engines

`DirectoryScanner` (bulk) is what runs. `FoundationDirectoryScanner` exists for
two reasons and neither is a hedge: it is the **reference** the fast engine is
checked against (`ScannerTests.enginesAgree` requires the same tree from both),
and it is the **fallback** for a filesystem that answers with a different
attribute set than it was asked for.

**Both of those were claims rather than code.** Nothing outside the tests ever
called the reference engine, so a filesystem that did not answer the fast way
produced a directory reported as unreadable — correctly, and for every
directory on the disk. `Scan.run` is the entry point now, and everything that
reads a disk for real goes through it: it runs the fast engine and re-reads
with the reference one when a directory came back `ENOTSUP`, which is what the
reader returns for an attribute set it did not ask for. One such directory is
enough, because that is a fact about the filesystem rather than the folder.
Call `DirectoryScanner` directly only when you mean specifically the fast
engine — the benchmarks and the agreement test do.

And the reference was checked on five fields out of nine. It never set
`insidePackage` at all, so the agreement test compared a flag that was
constant on one side; it had no file ids, so **"a second name for the same
bytes is counted once" had nothing to check it against**. It carries a
frontier like the fast engine now, and `ScanOptions.wantsIdentity` asks it for
inodes and link counts — off by default and asked for by the agreement test
alone, because the published speed comparison against this engine has to stay
fair and that is an `lstat` an entry.

Keeping the baseline honest matters. The first comparison had the enumerator at
9.3k entries/s and the bulk engine looking 212× faster. `.isUbiquitousItemKey`
was the reason — it asks the ubiquity service about every file and costs fifteen
times the whole walk. Removing it (and `.isPackageKey`, which is Launch
Services and *more* than the bulk engine knows) put the baseline at 98k/s and
the real figure at 22×. Publish the fair number.

## The look

**The palette is the avatar — and the rooms are not painted in it.** Every
colour in `Palette` was sampled off `img/diskbop-avatar-v1.png`, and every
surface in the app was then a wash of the character's own periwinkle at a
different opacity, on the reasoning that a palette which *is* the mascot cannot
drift away from it. The reasoning holds. The result did not: a window whose
sidebar, header, cards, rows, chips and buttons are all one bright violet reads
as a toy however carefully the violet was sampled, and that is what it was
called.

The mascot still owns the **accent** — the selected row, the primary button,
the proportion bars — and it owns nothing else. The walls come off the artwork
too, from its **platter**: `steel` in the light, the backdrop taken most of the
way to black in the dark. Near neutral, with a trace of the same cast, which is
what lets the one violet in the room mean something.
`Scripts/sample-avatar.swift` still reads the source colours back out; if the
avatar is redrawn, run it and move the values across.

Dark mode is `midnight` — the avatar's own backdrop — darkened rather than used
neat, so the app at night is that world seen at night rather than a lavender
screen with the lights off.

**And the mascot appears once.** It was in the sidebar, beside the page title,
*and* on every disk card as the bop button: four cartoon faces in one window,
which was most of the rest of it. It is in the sidebar. An empty screen shows
it at 92 points, which is a signature above the words rather than the message —
168 made it the loudest thing in the window, and 72 made it a sticker in the
corner. Checking space is a button that says "Check space".

**Shapes are tight, and a capsule is not a Mac control.** Thirty-odd capsules —
every button, tab, chip and badge — is the other half of the toy read. Buttons
and pills are 6 to 8 point rounded rectangles now, cards 9, rows 6 to 7. A
secondary button is a hairline, not a filled lozenge.

**The mascot is the artwork, never a redrawing of it.** `Mascot` loads the real
PNG. `Scripts/make-icons.swift` cuts it out of its backdrop by flood-filling in
from the border, which is why the character's own dark eyes survive: they are
never reached from outside. Clear all four components of a cleared pixel, not
just the alpha — the buffer is premultiplied, and zeroing alpha alone leaves
colour values that get scaled back up when the image is resized, which put a
bright blue halo around the character.

**A proportion is a supporting signal, not the substrate.** The Space columns
draw each row's share of its folder, and the first two attempts both put it
behind the row: first as a bare fill, which made a column a staircase of
differently-sized blocks and read as ragged highlighting; then as a fill inside
a full-width track, which fixed the raggedness and made everything worse. A
screen with three columns and a list is fifteen rows, and fifteen filled blocks
at arbitrary widths is a field of blobs — with no hierarchy left for the one
row that is actually selected, because every row is filled. The fill belongs to
selection, which is the one thing in a column that has to be unmistakable.

It is a three-point rule under each row now, indented to where the name starts.
Full width it reads as a divider *between* rows rather than as part of one,
which is the same class of mistake one step smaller. A size is worth showing at
a glance; it is not worth the whole row.

**And a proportion needs a bounded width.** The focus column was flexible, so
on a wide window one row's bar ran the width of the pane and stopped reading as
a proportion at all. Every column is the same fixed width now, the way Finder's
are.

**The card icons deliberately do not compete with it.** The first attempt
redrew the avatar's chassis — platter, spindle, read arm — as vector art, and
it lost: the mascot is a rendered illustration with real material depth, and a
hand-drawn copy of it two inches away read as a cheap imitation of the thing it
was imitating. `DriveArtwork` is flat, crisp and iconic instead, and belongs to
the avatar through its colours rather than its forms. Do not re-litigate this
without rendering both and looking at them side by side —
`ScreenshotTests.driveArtwork` exists to make that easy.

## What the app holds

An index is **56.5 bytes an entry on disk**, which is the figure the rest of
this file quotes. In memory it is more — 60 bytes an entry of data in columns
that occupy 94 — and what the *process* holds while it has one had never been
measured at all.

**The first answer was wrong, and how it was wrong is the useful part.**
`vmmap` showed 1.7 GB of `MALLOC_LARGE (empty)` and that was read as "the
allocator is hoarding free pages". Empty regions are the allocator's cache and
mostly reclaimable; the number that says what the system charges a process is
**`phys_footprint`**, and it had not been looked at. Asked properly — `footprint
-p`, or `vmmap` at the bottom — the app was at **1.2 GB live with one disk
open, having peaked at 17.7 GB**. Virtual size, dirty pages and footprint are
three different numbers and only the last one is the bill.

**What the process is holding, by name.** `heap <pid> --sortBySize` names Swift
array storage, and the counts settle the question without any guessing: an
index has exactly one `UInt32` column, two `UInt16` and two `Int64`. At rest,
with one disk and no scan running, the app held **two of each of those — two
complete indexes**, about 430 MB of columns for a 2.17M-entry disk. One is
enough. Where the second comes from is **not yet known**, and three answers
that sounded right have been measured and are wrong:

- **Not copy-on-write during a refresh.** `InventoryRefresh.apply` appends into
  the columns, so a second reference should force a full copy. Five refreshes
  with something else holding the index cost *less* than five with nothing
  holding it (15.9 MB against 24.8).
- **Not the tail of a scan.** Taking out the history snapshot, the watcher, the
  gap report, the index write and the child map each changed the figure by less
  than the run-to-run noise.
- **Not the view tree**, though fourteen views take `let inventory: Inventory`
  and it was the best guess. A rescan with a rendered `FilesView` on the disk
  cost 7.0 MB against 19.7 with no view at all.

`FootprintTests` and `AppFootprintTests` are the instruments, and the next
person should start from them rather than from a theory.

**A second thing is fixed, and it was hiding behind a number that looked
fine.** `heap` on the running app showed **2,415 `ContiguousArray<Int32>`
holding 157 MB** — the child map's patched rows. A row is a folder's *whole*
child list, not the tail it gained, so one patch to a folder of twenty thousand
names copies eighty kilobytes. `ChildIndex.wantsRebuild` counted rows and
rebuilt above 4,096 of them, and the 352 KB that limit was chosen against was
measured on a tree of about eighty-six children a folder. A real disk has
folders with tens of thousands, so the rows reached **four hundred and fifty
times the budget while the row count said almost nothing had happened**.

It counts node numbers as well now, and rebuilds once the rows hold a quarter
of the map — with a floor of 65,536, below which a quarter of a megabyte is
obviously worth carrying. A rebuild is one linear pass of a few milliseconds
against megabytes held for as long as the app is open. The refresh figures are
unchanged: 8.4 ms carrying the map against 8.9 ms building it, and patching is
still 0.03 ms at three million entries.

The columns keep the
capacity their last doubling gave them: at half a million entries they hold 60
bytes an entry and occupy 94, 57% more than the data in them, for the life of
the index. An index read back from a file never has it, because a decode sizes
each column from the header — so the same disk cost a third less after a
relaunch than after a scan. Copying each column into an exactly-sized one
recovers most of it, 94.2 bytes an entry to 80.5 — **and makes the process
bigger**, 72.0 MB to 77.4, because the buffers it frees go into the allocator's
cache rather than back to the system. Paying in churn to save in slack is the
wrong way round. `FootprintTests` is where both figures come from; run it
before believing anything about this.

```bash
DISKBOP_BENCHMARK=1 DISKBOP_SCAN_PATH=/System/Library \
    swift test -c release --filter FootprintTests
footprint -p $(pgrep -x DiskBop)       # phys_footprint is the bill; virtual and dirty are not
heap $(pgrep -x DiskBop) --sortBySize  # one UInt32 column per index: count them
```

## Idle cost

An app that sits in the menu bar all day has to cost nothing while it does.
**Measure both states**, because only one of them is the working one:

| | Wakeups | CPU |
| --- | --- | --- |
| Window open, nothing watched | 0.1/s | **0.0001%** of a core |
| Watching a 3.3M-entry home folder while it is being written to | 5.8/s | **0.27%** of a core |
| The background agent, watching a quiet disk | **0**/s | **0%** — it does not wake |
| The background agent, while that disk is being written to | 1.0/s | **0.022%** of a core |

The second is the number that matters, and it is the hard case: a developer's
home folder with builds running in it. It settles back to the first when the
writes stop. Getting there took three fixes, in descending order of how much
they mattered — the self-feedback loop below (1.6% → 0.6%), building the
browsing map lazily (→ 0.4%), and scaling the debounce with the index (→ 0.27%).

```
$ Scripts/measure-idle.sh 45
  timer fires           5         0.1/s  (interrupt wakeups)
  cpu time           0.06 ms   0.0001% of one core
  billed energy      4.11 mJ    0.091 mW
```

What that rests on, and what must not be undone:

- **No polling, anywhere.** Watching is FSEvents, which wakes the process only
  when something changes. The one repeating timer is a capacity check every
  five minutes, with a 60-second tolerance so the system folds it in with a
  wake-up it was making anyway — and it does not exist at all unless an
  internal disk is being watched.
- **A refresh that cannot run right now waits to be woken, not asked again.**
  When a full scan is in flight, pending changes sit queued and the scan drains
  them as it finishes. Rescheduling them every 400 ms instead — which is what
  the first version did — is a poll loop for the length of a scan.
- **No perpetual animation.** A pulsing status dot redraws the window every
  frame for as long as it is open, to say that nothing is happening.
  `StatusDot` is static; the only animations in the app are bounded ones that
  accompany an action.
- **Work nobody asked for runs at background priority.** `ScanOptions.isPassive`
  drops the reader threads to `.background`, so keeping an index current never
  competes with the person using the Mac.
- **The agent has no timer at all.** Liveness is an `flock` the kernel already
  tracks, and everything else begins with an FSEvents notification. An agent
  watching a disk nobody is touching does nothing whatsoever and writes
  nothing.
- **Measure the agent too.** `Scripts/measure-idle.sh 60 DiskBopAgent`. It runs
  when nobody is looking, which is precisely when a loop would go unnoticed.

`Scripts/measure-idle.sh` reads `proc_pid_rusage`, so every figure is charged
to this process alone and holds on a busy machine. Do not use `top`'s `IDLEW`:
it counts wakeups from package idle and reads zero the moment anything else
keeps the CPU awake.

## Watching

FSEvents is an invalidation signal, not a log. An event marks a directory dirty
and a re-read of that directory decides what happened. Nothing turns a
notification into a byte delta directly.

`MustScanSubDirs`, `UserDropped`, `KernelDropped`, `RootChanged`, `Mount` and
`Unmount` all mean the events no longer describe what happened — the whole
authorised scope is read again rather than patched. Changed directories are
collected and applied together after a short debounce, so an archive unpacking
is one refresh rather than ten thousand.

**DiskBop's own writes are not news, and this one is not a tuning matter.** The
index for a large disk is hundreds of megabytes and lives in the app's
container — which is inside the home folder someone is most likely to have
authorised. Saving it therefore lands *inside the watched scope*, arrives back
as a change, and triggers a refresh, which saves the index again. Shipped
without the guard, this rewrote a **273 MB file every few seconds, forever**,
at 1.6% of a core. `IndexUpkeep.isOwnWrite` drops anything under
`AppSupport.ownPath` before it can become work.

**And the guard has to be spelled the way an event is spelled.**
`AppSupport.ownPath` ended in a slash, because `path(percentEncoded:)` puts one
on a URL built with `.isDirectory`, and FSEvents never reports one — so every
comparison missed and the loop this rules out by construction was running the
whole time. The test that was meant to hold it built its paths by appending to
`ownPath` itself, so it agreed with the bug and could not fail. `ownPath` is
normalised now, and both tests assert the spelling rather than inheriting it.
This is the same invariant as **one spelling per path, no trailing slash,
ever** — it is worth reading that one as a rule about comparisons, not only
about `appendPathComponent`.

The index is also written **at most once a minute**, and again on quit. Its
only job is to make the next launch fast; rewriting it on every burst of
changes buys nothing and costs real disk writes.

**The change log is appended to, not rewritten.** It is the same failure class
as the 273 MB loop above and it was shipped without the guard: every refresh
that produced changes wrote the whole ring out again — 25.5 MB and 102 ms at
200,000 records, 128.5 MB and 497 ms at a million, on a disk being written to.
Format v3 drops the record count from the header, which is what makes the file
appendable: records are self-delimiting, so the end of the file is the end of
the log and a refresh writes only what just happened. **0.50 ms, flat at every
size.** The whole file is still rewritten in the two cases where appending
would be wrong — when retention trimmed the head, and when the file is not
there — and `ChangeLogWritingTests` holds all three paths by measuring how much
the file actually grew.

The wider lesson, and the reason the idle measurement is part of the build:
**a watching app's failure mode is a loop it causes itself**, and it does not
show up in a test suite. It shows up as a number in `Scripts/measure-idle.sh`.
Run it after any change to watching, refreshing, or what the app writes.

**Not yet built**, and deliberately not claimed: a durable event cursor across
launches. DiskBop loads its saved index, shows it with its age, and reconciles
by rescanning rather than pretending to know what changed while it was not
running.

## Duplicates

Three sieves, each asked only about what survived the one before, because the
expensive one must run on as little as possible:

1. **Size**, from the index, free. Two files of different sizes cannot be the
   same file, and this rules out nearly everything on a real disk without
   opening anything.
2. **64 KiB from each end.** Same-size files that differ nearly always differ
   in a header or a footer, and this settles a forty-gigabyte video for 128 kB.
3. **The whole file**, for whatever is left. Nothing is ever called identical
   on a sample alone — the last word is always a full read.

**The part that is DiskBop's rather than any duplicate finder's** is what it
does with the copies that free nothing. A hard link's second name, an APFS
clone from Finder's Duplicate, a symlink: identical to anything reading bytes,
and removing one recovers not a single byte while its partner is there. The
index already knows all three — `duplicateLink`, `cloneIDs`, `symbolicLink` —
so `Group.recoverable` counts only what would really come back, and the ones
that would not are labelled on screen.

Which copy to keep is never chosen for anybody. Every row has **Keep this one**,
which chooses the *others* for review; nothing is ticked until somebody presses
it, and the review sheet is still the only thing that moves a file.

## The background agent

`DiskBopAgent` is a headless LaunchAgent that keeps watched disks' indexes
current while the app is closed, so the window and the popover only ever
*read* an index somebody else kept fresh. Off by default. It links
**DiskBopCore only** — no SwiftUI, no DiskBopKit, nothing that could open a
connection — and `Scripts/build-app.sh` fails the build if either binary ever
links one.

**Exactly one process keeps a disk current at a time.** Two watchers on one
tree do the work twice and write over each other's answers, and the failure is
silent from the window in both directions.

**Liveness is a lock, not a heartbeat.** The agent takes an exclusive `flock`
on `Indexes/agent.lock` when it starts and holds it until it ends; the app asks
by trying to take it. The kernel drops that lock however the process ends —
cleanly, killed, crashed — so the answer is *exact*, with no window in which a
dead agent still looks alive. A heartbeat was the obvious alternative and it is
a poll: a file written every minute, forever, on a Mac where nothing is
happening, to answer a question the kernel already knows. The lock file is
deliberately left behind on exit; it is not the signal, and removing it would
race whoever is opening it.

`Indexes/status.json` is the other half and carries only facts — which disks,
how many entries, when each index was written. It is written when something
changes and at no other time. Deference is **per disk**, not per process: an
agent that is alive but has never heard of a disk must not stop the app
watching it, or nobody would.

**The agent never starts the first scan.** It loads an index and keeps it
current; a disk with no index yet is not its business. The first walk is real
work somebody asked for and can watch happen, and it belongs to the app.

**The loop is a library, and `main.swift` is a handful of lines**, for exactly
the reason the app is one: this is the code that runs for hours with nobody
looking at it, which makes it the code least able to afford being untested.
`AgentLoopTests` builds a fixture tree, puts DiskBop's own folder *inside* it,
writes a `disks.json` and an index, and drives the real loop in process. Ending
the process is deliberately not the loop's job — it calls `onFinished`, and
`main.swift` is what turns that into `exit`. A loop that called `exit` itself
could not be tested at all, because the first test to reach it would take the
test runner with it.

**Where the agent is handed its folder rather than looking it up.** `AgentPaths`
is injected, the way `Settings` is injected into `AppModel`, and it matters more
here: the thing most worth testing about this process is that its own writes do
not become work, and a test of that has to be able to say exactly which folder
"its own" means.

**Both sides obey `IndexUpkeep`.** The debounce, the once-a-minute index write
and the own-writes guard are one set of numbers in DiskBopCore rather than two
copies that drift. The agent is the harder case for the last of those: nobody
is looking at it, so a self-feeding refresh loop would run unnoticed.

**There is no timer in the agent.** Everything it does starts with an FSEvents
notification. It watches its own Application Support folder as well as the
disks, because that is where `disks.json` is rewritten when somebody starts or
stops watching a disk — and the folder is only inside a watched scope when
somebody happened to authorise their home folder, so it cannot rely on the disk
watchers for it. That same watcher is what notices an index the app replaced
after a scan its owner asked for.

That watcher is recursive, so the agent hears its own index writes. This is not
a loop and does not need to be filtered: the comparisons it makes on waking
find nothing newer than what it just wrote, and it goes back to sleep.

**What launchd is for.** `RunAtLoad` at login and at registration; `KeepAlive`
false, because an agent with no work should not be running; `WatchPaths` on the
Application Support folder, because the app rewriting `disks.json` is the only
thing that can give a stopped agent new work. The agent writes nothing directly
into that folder — its index and its status go into `Indexes/` — so it cannot
start itself.

## Where the space went

The screen a disk opens on, and the one the app is for. Somebody who opens a
disk utility is nearly always answering one question — what is taking the room,
and can any of it go — and the file list answers it a folder at a time, which
is the right primitive at the wrong granularity: on a real disk the thing worth
deleting is four or five folders down, and getting there is four or five clicks
of reading lists where one row is obviously the answer.

**Columns, not a list that replaces itself.** A disk is a path, and a path is
what a single list cannot show. Browsing loses where you came from the moment
you arrive, so the way back is a breadcrumb somebody has to read and the way on
is a list they have to re-read from the top. Here the trail stays on screen,
going back is looking left, and every column is sorted heaviest first — so
following the top row rightwards *is* the descent into wherever the space went.
The columns are `AppModel.trail`, which is the same location every other screen
shares, so opening a folder here and switching to Changes shows that folder's
changes.

**One click, one folder — and the version that did more was taken out.** It
used to keep opening while one child held most of what was above it, so that
`~/Library`, `Developer`, `Xcode` and `DerivedData` — four folders that are all
the same fact — arrived together. The argument was that columns make the jump
legible, because the folders it went through are the ones it left behind. They
do not. What it reads as from the outside is *"I clicked a folder and it opened
three"*, which is how it was reported, and a control that does a different
amount each time is not a clever control. `SpaceTrail.descent` went with it.

**The biggest files below, whatever depth they are at.**
`SpaceTrail.heaviest` walks *down* through the child map rather than filtering
the whole index. `InventoryQuery.run` answers the same question by establishing
that each of a million entries is inside the scope — a walk up to the root per
entry — which is the right trade when the scope is most of the disk and the
wrong one here, where this runs on every click and the folder somebody just
opened is usually a small part of the disk. It keeps a bounded pile and raises
the bar it collects against every time it trims, so asking it of a whole disk
is 2.5 ms at a million entries rather than a million-element sort.

**The sentence above that list is the most useful thing on the screen**, and it
is a fact rather than an opinion: what the listed files come to against
everything below the folder. Near all of it and a few ticks solve the problem;
a small share and the folder is thousands of little things that no amount of
picking through will fix. The share is rounded *down* and never reaches a
hundred while anything below is unlisted, because saying these are all of it
when they are not is the app being wrong about somebody's disk. Ticking a row
puts it in the same review list everything else uses, and the review sheet is
still the only thing that moves a file.

**A column lists what you can go into; the list beside it lists what you can
act on.** Both halves listed everything at first, and in a folder of photos
they were the same list twice, side by side, which is the screen contradicting
itself. Folders go in the columns because a folder is a way further down;
files and packages are leaves, and a leaf is only ever something to tick. The
column says what it is leaving out — "4 files here — see the list" — rather
than going quiet about it.

**Side by side, and the window opens wide enough for it.** Stacked — columns
above, the list below — a window of ordinary height left the columns about four
rows tall, which is not enough of a folder to steer by, and the columns are the
steering. Both halves get the full height this way and compete for width
instead, which is the axis a Mac window has to spare. Under
`SpaceView.sideBySideAt` — two whole columns, the handle and a list wide enough
to read a filename in — it stacks them again, because a pane too narrow for two
columns beside the list is worse than a short one and the window goes down to
900 points. The app's default window is 1280×820 because of this screen.

**One way of drawing a proportion, on both sides.** The big-files rows are
tracked bars like the column rows rather than a gauge beside the name. Two
idioms on one screen read as two screens — and a separate gauge costs the width
the filename needs, which is what let the list move beside the columns at all.
The same rule decided both stacks: a name truncated to make room for a figure
has given up the half somebody recognises the file by, so the size goes on the
name's line and everything else goes under it.

**The screen is rebuilt whenever the index changes, and that key is load
bearing.** `filesUpdatedAt` as well as `Inventory.generation`, because a
generation changes when an index is *built* and deliberately not when one is
appended to — and a refresh, which is how a file that went to the Trash leaves
the index, appends. Keyed on the generation alone this screen would go on
showing the row for a file that is now in the Trash, which is a bug this app
has had once already. `SpaceBoard` is one value with one key rather than four
`@State` properties, because the columns, the pass that found the big things
below and the rows made from it are only ever right together;
`SpaceViewTests.trashedFilesLeave` builds it the way the screen does and fails
when the key loses that half.

**Carrying the columns across a click was built, measured, and taken out
again.** The idea was sound and the numbers were not: a click was 63 ms with
the columns somebody did not touch handed back as the values they already had,
and 64 ms with the comparison forced to fail. `.equatable()` skips a body, and
what this screen costs is not bodies — it is that adding a column resizes the
strip, every column relaid out, every visible row drawn again. Rebuilding all
the columns from scratch costs **0.12 ms at three million entries**, so what
the machinery bought was nothing, against a correctness hazard sharp enough to
need a two-part key and a test of its own to hold. It is gone.

This is the third time in this codebase: **measure before choosing the fix, not
only after applying it.** The two before it were the drawer search, where the
answer was a skip table rather than bound columns, and the twins table, where
it was slot width rather than hashing.

**What a click on this screen costs is what it draws.** Around 34 ms opening a
folder from the root, 50 going back out, 63 with three columns standing — it
grows with the number of rows on screen and plateaus once the strip starts
scrolling. Side by side draws roughly twice what stacked did, which is the
trade that was wanted: four rows of a folder is not enough to steer by.
`BrowsingTests.columnCost` measures both a descent and an out-and-back, and
both are over the two-frame budget and say so.

## The map

**A treemap, after all.** This was in *Also not built* for a long time, and the
reason given — the browser answers the same question by walking down — is half
right and was stated as though it were all of it. For *deciding what to do with
a file* it is true: you need a name, a size and a tick box, and the columns
give you those. It is not true for the other half of the job, which is taking a
disk in at a glance and seeing that one branch is most of it. A list of twelve
rows sorted by size says the same thing and does not say it in one look. It is
also the only screen in the app that reads at thumbnail size, which is a
separate and honest reason to have one.

Squarified, after Bruls, Huizing and van Wijk: rows are laid along the shorter
side and tiles kept as near square as they can be, because a tile ten times
wider than it is tall cannot be compared with its neighbours by eye and cannot
be clicked. `TreemapTests` holds the only claim the picture makes — **area is
size** — against every tile, and separately requires that the tiles cover the
frame exactly and never overlap.

**A folder is opened up only while there is room to see inside it.** Without
that, a three-million-file disk is three million rectangles, almost all of them
under a pixel: minutes of layout to draw a picture identical to the one that
stops where the eye does. A folder with no room is drawn whole, which is the
honest drawing of "there is more here than this can show".

**Depth is tone, not hue.** The version everybody draws gives each branch its
own colour, which says nothing true — the colours are arbitrary, so the eye
spends its time deciding whether two greens mean anything. One hue, lighter as
it goes down, encodes the only thing actually being encoded.

**One `Canvas`, not a view per tile** — thousands of SwiftUI views is a second
of layout to draw what is one pass of fills and strokes. And the `Canvas` needs
an explicit identity: it takes a closure, which SwiftUI cannot compare, so a
new set of tiles is not visibly a new view and the old picture stays. That is
how this first rendered an empty pane over a full index, and
`ScreenshotTests.mapScreen` is what caught it.

## What an app leaves behind

Moving an app to the Trash moves the bundle. Its preferences, caches, saved
state, containers and whatever it wrote into Application Support stay, and on a
Mac that has had a few hundred apps through it that is real space and a
genuinely tedious thing to find by hand. It is the one job every Mac cleaner is
bought for that DiskBop could not do.

**Matched on the bundle identifier, never on resemblance.** A folder called
`Photos` in Application Support belongs to whoever wrote it, and guessing from
an app called Photos is how an uninstaller takes somebody's library.
`AppLeftoverTests.neverMatchesByResemblance` is the test that matters: an app
called `com.example.Thing` must not match `com.example.ThingExtra`,
`com.example.Thing.Helper`, `com.example.Thingy` or `AB12.com.other.Thing`. The
two places macOS names a folder after the app rather than after its identifier
take a name, and take it as an exact match or not at all.

**Caches are the app's business; a container may be somebody's work.**
`Kind.mayHoldPersonalData` is the difference between this and a cleaner:
preferences, caches, saved windows, logs and launch agents are ticked to begin
with, and Application Support, containers and group containers are labelled and
left for the person to choose.

**Reading `Info.plist` is a fourth exception to "never file contents", and it
is a deliberate one.** There is no other way to learn an identifier, matching
on a name instead is the failure above, it is the app's own manifest rather
than anybody's data, and it happens only when somebody has asked this question
about this app — never during a scan.

Nothing here deletes. Ticked items join the same review list as everything
chosen from a file list, and go to the Trash through the same sheet after the
same identity re-check. They carry `node: -1`, because they were found by
looking rather than by browsing and a node number they do not have would be a
node number belonging to something else.

## Two modes, one set of controls

With no filter set, a folder is **browsed**: `InventoryQuery.browse` lists what
is directly inside it, folders included, each carrying the total of everything
below it. Set any filter and the same folder is **searched** instead —
`InventoryQuery.run`, recursive, over everything under `query.scope`.
`FileQuery.isSearching` is what picks between them, and it deliberately
excludes sort order and hidden files: those apply to both, so neither is a
narrowing.

Both read the index and neither touches the filesystem, so moving about is as
cheap as filtering. `ChildIndex` is what makes walking *down* possible at all —
it is kept on the `Disk` and patched by each refresh, and on the rare occasion
it has to be built from scratch that happens off the main thread, because
building it during a click is a seven-millisecond stall at a million entries.

A package is a leaf: listed with its size, never entered.
`InventoryQuery.isNavigable` is the single answer to "does this row go
anywhere", and both the row's chevron and its click use it, so a row cannot
look enterable and not be.

**Node numbers do not survive a rescan**, and compaction renumbers everything,
so where someone is standing is re-found by *path* after a refresh
(`restoreLocation`) and reset to the root after a full scan. Falling back to
the root is the honest answer when the folder is simply gone.

## Units

**KiB, MiB, GiB — powers of 1024.** Finder and the disk's box both use powers
of 1000, which is why a "2 TB" drive formats to 1.82 TiB. DiskBop does not
follow them: every figure in this app comes from a block count, and reporting
block counts in decimal units means the numbers on screen never quite add up
against the ones underneath. The unit is written out on every value.

The size filter's steps are powers of two for the same reason — a decimal step
reads back as "at least 1.07 GiB", which looks like a mistake.

## Settings

Seven, and every default is the cautious one. They live in `UserDefaults`, which
the sandbox puts inside the container.

- **Ask before moving to the Trash**, on by default. Off is for someone who has
  done this a hundred times; the switch says so where it lives.
- **Hide items smaller than**, 500 KiB by default. A disk holds thousands of
  small files nobody is hunting for. **Whatever is left out is counted and
  said so** — `QueryResults.hiddenBelowFloor` — because a list that quietly
  omits things is worse than a long one.
- **Show hidden files**, off.
- **Start DiskBop at login**, off.
- **Keep a history of watched disks**, on. Turning it off stops writing and
  deletes nothing; *Forget all history…* beside it is what deletes.
- **Tell me when a disk is filling fast**, off. Turning it on asks for
  notification permission, and the same switch governs the one notice an
  allowance can produce.
- **Keep indexing while DiskBop is closed**, off. Turning it on registers the
  background agent with launchd; turning it off unregisters it and the app
  picks the work back up. Off means nothing of DiskBop's runs while it is
  closed, which is what somebody who has not asked for a second process should
  find.

`register(defaults:)` is load-bearing: `bool(forKey:)` answers false for a key
that was never set, which would have turned the Trash confirmation *off* on
first launch.

**`Settings` is injected into `AppModel`**, so a test gets its own store. It
was not, and the suite quietly rewrote the preferences of whoever ran it —
which showed up as a screenshot rendering the wrong defaults.

## Also not built

Say so rather than implying otherwise:

- **Quick Look previews in the file list.** Rows reveal in Finder instead. The
  Media tab and Sift do show previews — macOS generates them, they are held in
  memory, they are never written down, and they are never asked for a file that
  lives only in iCloud, because that would download it.

  **That last clause was true of thumbnails and not of ⌘Y.** `Thumbnails.request`
  has taken `isCloudOnly` since it was written; `QuickLookPanel.toggle` took a
  path and asked no questions, so the keyboard was a way straight past the
  promise — the app whose job is to free space would have downloaded a four
  gigabyte video to show a picture of it. Both callers now have to say, rather
  than remember, and `ThumbnailPolicyTests` covers the panel as well as the
  thumbnails. Anything else that ever previews a file gets the same parameter.
- **Comparing pictures by their pixels.** Duplicates compares *bytes*, which is
  a different question with a definite answer: two files are the same file or
  they are not. Two photographs of the same moment, saved at different sizes,
  are not duplicates and this will never say they are.
- **Comparing packages.** A burst is shots within three seconds
  on one camera, and "same shot, other sizes" is a match on names. Neither is a
  claim about what is in the picture, and both say so on screen.
- **Undo.** Items go to the Trash, which is the undo, and the app says so.
- **Network volumes.** They are discovered and can be scanned, but nothing about
  their performance is promised and they are not watched.
- **A durable event cursor**, as above.
- **A shipped release.** The pipeline exists and is exercised — see
  *Releasing* — but nothing has gone out, so nothing about how it behaves in
  the wild is known.

## State on disk

| Where | What |
| --- | --- |
| `UserDefaults` | settings |
| `Application Support/DiskBop/disks.json` | watched disks, last capacity reading, security-scoped bookmarks |
| `Application Support/DiskBop/Indexes/*.idx` | one index per disk |
| `Application Support/DiskBop/Indexes/*.media` | what Spotlight recorded about that disk's photos and videos |
| `Application Support/DiskBop/Indexes/status.json` | what the background agent has: schema, pid, and one line per disk it keeps |
| `Application Support/DiskBop/Indexes/agent.lock` | the agent's exclusive `flock`, held for its lifetime. Whether it is running, asked of the kernel |
| `Application Support/DiskBop/History/<identity>/` | daily snapshots, the change ring, the capacity log, pins |
| `Application Support/DiskBop/Maps/*.diskbop` | disk maps somebody sent, copied in so the original can go |
| `Application Support/DiskBop/Operations/*.json` | a copy that was interrupted, so its part files can be swept |

Under the App Sandbox all of this moves inside the container. That needs no
code: `AppSupport.directory()` asks for `.applicationSupportDirectory` and the
sandbox resolves it, which is why there is exactly one path derivation in the
app.

**Neither is its media table, its history, its change log or its capacity log.**
Same reason, same rule, and the same memory-only fallback: seven days of
directory snapshots in a ring, dropped when the disk locks.

**An encrypted disk's index is never written to a file.** It holds filenames in
the clear, and leaving one behind after the disk is locked would defeat the
point of locking it. Those inventories are memory-only and the cost is a fresh
scan on reconnect.

Set both the encoder's and the decoder's date strategy, or the state silently
resets every launch.

## Why a snapshot file and not SQLite

The v3 proposal says SQLite. It is the wrong tool here, and the reason is
measured rather than aesthetic: inserting a million rows costs seconds during
the scan, where writing the columns costs 27 ms — and every filter DiskBop
offers already reads whole columns in single-digit milliseconds, so the query
engine would be charging a per-row price for a service the app never uses. The
file is the columns: a header, each column's bytes end to end, and a checksum.
Reading is a mapped read and one copy per column.

**Five formats, one set of primitives.** The index, the media table, a
directory snapshot, the change log and a disk map are all the same idea — a
magic number, a version, values end to end, a checksum — and each had grown its
own private copy of `append<T>` and `appendString`. They share `Data.appendRaw`
and `Data.appendString` now (`BinaryFormat.swift`); five copies of a byte
layout is five chances for one of them to start writing a length as a `UInt16`.
Reading is deliberately *not* shared: each format answers a truncated file
differently and means it — a disk map throws because somebody sent that file
and should be told it is damaged, a media table returns nil because Spotlight
can rebuild it, the index throws so the app rescans. One reader would flatten
the interesting part away.

The trade-offs, which are real: there is no partial load (the whole index comes
into memory, which at 56.5 bytes an entry is what we want anyway), no queries
without loading it, and a format version that must be bumped whenever a column
changes shape. An older file is discarded and rescanned rather than
reinterpreted — a column read at the wrong width is worse than no file at all.

## Permissions

A visible disk is not a readable one. The open panel is the grant; a
security-scoped bookmark is what makes it survive a relaunch. `FolderAccess`
owns both, and access is started when a grant is made and stopped when it is
given up — leaving scopes open indefinitely leaks kernel resources and never
opening them makes every read fail.

Two entitlements, and no more: `files.user-selected.read-write` (the write half
exists only so a chosen item can be moved to the Trash) and
`bookmarks.app-scope`. There is no networking entitlement, and CI fails the
build if the binary ever links a networking library — the one claim in the
README a machine can check.

## Dependencies

- **No third-party Swift dependencies.** Keep it that way unless something
  genuinely cannot be written in a few dozen lines. `Package.resolved` does not
  exist because there is nothing to lock; **commit it** the moment that changes,
  since CI runs `--only-use-versions-from-resolved-file`.
- **Pin every GitHub Action to a full commit SHA**, with the version as a
  trailing comment. A tag is mutable and a moving `uses:` is a supply-chain
  hole.
- **And pin what the actions install.** The runner image is `macos-15` rather
  than `macos-latest`, and SwiftLint is downloaded at a named version rather
  than whatever `brew install` has this morning — otherwise a SwiftLint release
  turns `--strict` red on a pull request that changed nothing, which is a lint
  gate deciding for itself what the rules are. Raise both deliberately.
- Workflows are least-privilege (`contents: read`) and check out with
  `persist-credentials: false`.

## Releasing

Versions are dates: `2026.09.12`, with a fourth component for a second release
the same day. `CFBundleVersion` is the zero-padded `YYYYMMDDNN`.

```bash
Scripts/bump-version.sh
git commit -am "Release $(cat VERSION)"
git tag "v$(cat VERSION)" && git push --follow-tags
```

The release workflow targets the release environment. Configure its review
rules separately in GitHub. It checks VERSION against the tag and verifies
the mounted disk image, ZIP, version, architecture, resources, helper and
sandbox entitlements before uploading. Both programs are checked for direct
network library links.

Without Developer ID signing and Apple notarization credentials the workflow
creates only a draft prerelease. A local preview is ad hoc signed. For a
private draft, push the branch only and choose its exact commit as the
release target. A tag push triggers the distribution workflow.

## Conventions

- The repository has a single author. Do not add co-author trailers, tool
  attribution, or "generated by" notes to commits, code, or docs.
- Comments explain *why*, not *what*. If a line needs a comment to say what it
  does, rewrite the line. History belongs in git and tests, not inline, and no
  doc comment uses markdown emphasis. The `deslop` skill has the full test.
- Tests assert behaviour. A test that cannot fail is noise: delete it.
- Versions are dates: `2026.09.12`, with a fourth component for a second release
  the same day. `CFBundleVersion` is the zero-padded `YYYYMMDDNN`.
- The app never tells someone a file is safe to delete. It shows what is there
  and what is true about it, and the decision is theirs.
