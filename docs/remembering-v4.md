# DiskBop v4: the disk utility that remembers

12 September 2026 · Product and engineering proposal

This revision proposes what DiskBop should do with the one thing it already has
that no competitor does: it is running, at a measured idle cost of 0.0001% of a
core, and it keeps an index between launches. Nothing in the app uses that
across *time* yet. This document argues that is where the remaining product is,
and specifies the four features worth building, in order.

It supersedes nothing in [v3](disk-watching-v3.md); watching, the index, the
filters and the browser are now implemented and measured, and this is the layer
above them.

## The thesis, and what is actually true today

Every tool in the [competitor research](product-research.md) is a camera. You
open it, it scans, you look, you delete, you close it. macOS Storage settings,
GrandPerspective, DaisyDisk and OmniDiskSweeper all work that way. The question
behind almost every storage warning — *it was fine last week, what happened?* —
is answered by none of them.

DiskBop is the only one in a position to answer it, because it is the only one
already there. That is a real asset and it is worth being precise about its
current shape:

| Claim | State of the code |
| --- | --- |
| No history of anything | **True.** `DiskRecord` persists exactly one `CapacityReading`. There is no series of anything, anywhere. |
| Capacity is read every five minutes | **Partly.** Only while the app runs, and only for **watched internal** disks. External disks are deliberately never polled — waking a sleeping drive to redraw a number nobody is looking at is the behaviour this app exists not to have. |
| Purgeable space is unused | **False — already shipped.** `DiskCard` shows "*N* more the system could free up", kept separate from available on purpose. |
| A disconnected disk's index persists and loads fast | **True.** 20.6 ms for a million entries, 57 MB on disk. Encrypted disks are the exception, by design: their index is never written to a file. |

So of the ideas below, the purgeable explainer is done, and the capacity
forecast is narrower than it first appears.

## 1. What grew

**The feature.** "Since Tuesday: +38 GB in Xcode's build cache, +12 GB in
Downloads, +9 GB in Photos." Yesterday, last week, last month, by folder.

**How.** Take a **directory-only** snapshot of the rolled-up columns once a day
while the app runs, and diff two snapshots rather than accumulating deltas —
the same reasoning as the refresh invariant, which compares against a full
rescan precisely because carried arithmetic drifts.

**What it costs, measured.** On a real developer tree of 3,290,678 entries,
folders are **9.6%** — 316,992 of them, at about 31 bytes each for identity,
parent, rolled-up total and name. That is **9.3 MB a snapshot**. At a million
entries it is under 3 MB, which matches the back-of-envelope; on a large tree
it does not. Seven daily plus four weekly is therefore **~100 MB for one busy
disk**, and retention has to be a stated budget with a visible figure and a way
to clear it, not an assumption.

`Scripts` note: `DirectoryShareTests` measures this on any tree —
`DISKBOP_BENCHMARK=1 DISKBOP_BENCH_PATH=… swift test -c release --filter DirectoryShare`.

**Key the diff on path, not file id.** macOS reuses file ids; DiskBop already
refuses to authorise a Trash operation on a cached identity alone for exactly
this reason. Across days, a directory's path is the stable key and its id is
not.

**Encrypted disks get no history**, by the same rule that keeps their index out
of a file, and the card has to say so rather than silently showing nothing.

**What it must not become.** A growth figure is a fact, not an accusation. "+38
GB in DerivedData" is useful; "clean up DerivedData" is the recommendation
engine this app exists not to be.

## 2. By app

**The feature.** Group storage by the app that owns it — bundle, container,
group containers, caches, application support, logs, saved state — because
people think in apps, not in paths under `Library`.

Storage settings counts only the bundle. AppCleaner-style tools do this only to
uninstall. Neither shows you that Xcode is 140 GB across eleven locations.

**How.** A path classifier over the index, plus `NSWorkspace` for the display
name and icon. No network, no new entitlement, nothing read that is not already
read.

**The sandbox caveat.** DiskBop sees only what was authorised. `~/Library` is
inside the user's home, so authorising home covers the containers; authorising
a single folder does not, and the app must say which it has rather than
implying whole-app coverage it cannot see.

It also makes the feature above legible: "Xcode" instead of a `DerivedData`
path.

## 3. Days until full

**The feature.** "At this week's rate, full in 11 days", on the card and in the
menu. One opt-in notification for a threshold crossing.

**How.** Keep a ring of the capacity readings already being taken and fit the
last week.

**Be honest about the model and the sampling.** A linear fit over a week is a
weak model, the wording has to stay hedged, and — because external disks are
deliberately not polled — the series for them is sampled on connect and on
demand, with visible gaps. For the boot disk it is dense and the forecast is
meaningful; for a drive plugged in twice a month it is not, and the card should
decline to guess rather than extrapolate from four points.

The v3 document deferred notifications until power and freshness behaviour were
proven. Both are now measured, so the gate is met — but one notification, opt
in, and never a nag.

## 4. Search disks that are not plugged in

**The feature.** "Which of my drives has the 2019 wedding footage?" across
every disk DiskBop has ever indexed.

**How.** A loop over the saved inventories. They already persist and already
load in tens of milliseconds.

Encrypted disks are absent from this by construction, and the result list has
to say when a hit is on a disk that is not connected, with the date the index
was taken — the same freshness discipline the rest of the app follows.

NeoFinder and DiskCatalogMaker charge around $40 for this alone, and it serves
the "drawer of external drives" buyer directly.

## What not to build

- **A treemap.** GrandPerspective owns it at $2.99 and DaisyDisk at $9.99. The
  browser answers the same question by walking down, and matching them buys
  nothing.
- **Duplicate detection.** It needs reading file contents, which breaks the
  privacy promise that CI currently enforces by failing the build if the binary
  links a networking library. CleanMyMac and Gemini own this.
- **Cache cleaning, uninstalling, "smart scan".** That is CleanMyMac's fight,
  and the honesty positioning dies the moment the app starts recommending
  deletions.
- **A subscription.** The one-time price is part of the trust story.

## Order, and why

1. **Days until full** — smallest, and the readings already exist.
2. **What grew** and **by app** together — they share a demo, and app
   attribution is what makes growth legible.
3. **Offline search** — largest surface, clearest niche.

## Pricing

The [business case](business-case-v2.md) models €2.99 and €4.99 arithmetically
rather than forecasting demand, and nothing here changes that. What it changes
is the sentence: GrandPerspective is a $2.99 camera, DaisyDisk is a $9.99
prettier camera, and DiskBop is the one that knows what changed. That is the
argument for the higher of the two prices already under consideration.

## What would have to be proven first

Nothing in this document is implemented. Before any of it is promised:

- Snapshot storage measured on several real disks, with a retention budget and
  a visible figure, not an estimate.
- Diff correctness tested the way the refresh is: against two full rescans,
  with files moved between folders, folders renamed, and ids reused.
- App attribution checked against real installs, including apps that keep data
  in more than one container and apps that share one.
- Forecast behaviour on a sparse series, where declining to answer is the
  correct output.
