# DiskBop v3: watch disks, understand files, make room

12 September 2026 · Current product and engineering proposal

**Extended by [v4: a memory, a drawer and a weather report](memory-drawer-weather-v4.md)**, which specifies history, the Drawer, twins, disk maps and weather on top of this baseline. Nothing here is reopened by it; the scanner, index, watching and filters below remain the engineering baseline.

This revision incorporates the requested disk overview, passive watching, efficient file-level scanning, and age filters. It supersedes the v2 decision to defer background monitoring and basic filters. The product is still a design concept; no scanning performance or native disk integration has been demonstrated.

## Product experience

**Keep an eye on your disks. Find what is taking up space when you need to.**

Open to **Your disks**, with recognizable names, internal/external connection, available capacity, and an explicit state: watching, updating files, paused, locked, or disconnected. Remember chosen disks by stable volume identity rather than their display name or mount path. Do not present hidden APFS helper volumes as extra consumer disks, or add shared container capacity across volumes. Apple documents that APFS volumes can share a container's free space. [APFS space sharing](https://support.apple.com/guide/mac-help/mac-shares-space-apfs-volumes-sysp560a2952/mac)

Each disk has two independent freshness labels:

- **Space checked just now:** a system capacity reading, obtainable without enumerating every file. If slow or unavailable, show the cached value and its age.
- **Files updated 8 minutes ago:** the scope and age of the file inventory. During work, show “Updating files…” and preserve useful prior results. Never imply the entire disk is covered when only selected folders were authorized.

**Watch this disk** enables capacity checks and gradual inventory maintenance while DiskBop is running. Users can pause file updates independently and refresh on demand. Closing the main window can leave the menu app running; Quit stops it. Launch at login is an explicit preference. Do not require a separate privileged service. First use shows capacity before asking for access to scan files; use the native picker to authorize a disk root or selected folders.

A menu popover shows each watched disk, available space, freshness or connection state, and an Open DiskBop action. No scan is triggered merely by sorting or filtering. No automatic deletion and no notifications by default; threshold notifications can wait until power and freshness behavior are reliable.

## Older-file filters

Keep familiar controls directly above results:

| Control | Behavior |
| --- | --- |
| Last changed | Any time, more than 3 months, 6 months, 1 year, 2 years, or before a chosen date |
| File size | Any size, at least 100 MB, 1 GB, 5 GB, or a custom minimum |
| Kind | Any, videos, documents, archives, installers, other |
| Location | The selected disk's authorized scanned folders; indicate incomplete coverage |
| Sort | Largest first or oldest first |

Filters combine with AND and run against the local inventory, including files in nested folders. Show matching count and matching file size separately from disk space. Preserve review selections across filter changes and disclose selections hidden by the filter. Do not offer bulk preselection based on age. Unknown dates stay unknown and do not satisfy an “older than” filter; offer “Unknown date” as a separate choice.

“Touched” needs a precise definition. **Last changed** means file content modification time, not last opened, creation, or metadata-change time. Use calendar cutoffs with the user's timezone; before-date is exclusive. A file copied yesterday may retain an older modification date. Age does not establish that a file is unwanted.

An optional **Last opened (when known)** field can use Spotlight/LaunchServices data as enrichment. Apple says its last-used value is updated for LaunchServices opens, so infer that it is not a complete record of every application read. Filesystem access dates are a different signal and may be unsupported. Never merge these into a fictional “last touched” timestamp, label missing dates “Never opened,” or require Spotlight for the core inventory. [Last-used metadata](https://developer.apple.com/documentation/coreservices/kmditemlastuseddate) · [Access-date availability](https://developer.apple.com/documentation/foundation/nsurlcontentaccessdatekey)

Folder modification dates are not a recursive measure of the newest child. In age-filter mode, return individual files and treat packages as whole reviewable units only when their age semantics are known; do not infer that an entire folder is old from its own timestamp.

## Efficient scanning architecture

### 1. Capacity reader: independent and inexpensive

Read volume capacity APIs asynchronously. A capacity query does not need a recursive file walk; it can still block on a slow filesystem, so never run it on the UI thread. Request fresh resource values rather than reusing a URL's old property cache. Store the metric kind, source, timestamp, and unavailable state. Apple distinguishes ordinary available capacity from capacity for important or opportunistic usage; do not silently substitute them or label total-minus-available as exact usage on a shared APFS container. Required-reason API declarations belong in the shipping privacy manifest. [Capacity APIs](https://developer.apple.com/documentation/foundation/urlresourcekey/volumeavailablecapacityforimportantusagekey)

Initial scheduling hypothesis: refresh the visible disk/menu reading on opening if older than 15 seconds, coalesce visible refreshes to at most once per 15 seconds, and check watched internal volumes about every 5 minutes in the background. These are tuning values, not measured optimal settings. External disks use cached values while idle and refresh on user request, mount/wake, or observed activity; do not poll just to animate a display. Do not promise never to wake an HDD: even metadata queries can involve I/O. Sleep suspends work, and power/thermal pressure pauses discretionary inventory work.

### 2. File inventory: metadata once, incrementally thereafter

A complete first inventory must discover the accessible directory entries. A deep folder's exact size is not free metadata; no “instant complete scan” claim is credible. Show partial results and complete folders progressively. Prioritize the location the user opens, then continue the remaining frontier in the background.

Start with a streaming Foundation enumerator and an explicit prefetch key set. Compare it against a carefully bounded Darwin `getattrlistbulk` implementation on identical fixtures before choosing the engine. Foundation already supports property prefetching; a lower-level syscall is not automatically faster end to end. Apple describes both the cached prefetch behavior and the bulk metadata interface. [Foundation enumerator](https://developer.apple.com/documentation/foundation/filemanager/enumerator(at:includingpropertiesforkeys:options:errorhandler:)) · [Apple bulk enumeration manual](https://github.com/apple/darwin-xnu/blob/main/bsd/man/man2/getattrlistbulk.2)

Collect only identity, parent/name, object kind, logical and allocated sizes when available, modification time, basic flags, and availability/coverage status in the hot path. Do not read file contents, generate thumbnails, hash duplicates, fetch extended metadata per file, or download placeholders during scanning. Obtain Quick Look and optional last-opened metadata only for requested or visible items, through cancellable bounded work.

Use one directory worker per spinning disk initially; compare 1/2/4 workers on SSDs and enforce a global cap. Several volumes on the same physical disk must share an I/O budget. Use background QoS for passive work, utility priority for user-requested scans, and bounded queues, file descriptors, buffers, and autorelease pools. No task per file. Yield between batches; an already blocked filesystem call may delay actual cancellation even when the UI acknowledges it promptly.

Do not follow symbolic links or cross into other mounted volumes implicitly. Count hidden accessible data for coverage; separately restrict what is offered for cleanup. Packages may need internal metadata enumeration for size but remain a single user-facing item. Cloud-only logical size is not local disk allocation. Sparse files, hard links, clones, snapshots, and shared APFS space prevent file totals from being an exact recovery estimate; maintain logical and allocated values separately and explain unknown/shared accounting.

### 3. Persistent local index and change reconciliation

Use a bounded SQLite inventory with entry identities, parent relationships, timestamps, nullable sizes, scan generations, and per-scope completeness. Separate file-object identity from directory-entry identity so multiple hard links remain navigable. Deduplicate known hard-link allocation at volume level; retain per-path logical sizes with a clear accounting label. File IDs may be reused, so cached identity alone cannot authorize a later Trash operation. Clone sharing is not hard-link identity and must not be claimed as uniquely reclaimable space. Keep paths/names local. Page result queries; maintain directory aggregates and indexes for scope, size, and modification time. Benchmark query plans for combined filters rather than assuming several single-column indexes solve every query. Persist a resumable directory frontier and commit updates in batches (start with 1,000 entries or 100 ms, then measure).

FSEvents is an invalidation signal, not an authoritative file-by-file transaction log. Queue changed directories, coalesce descendants into a dirty ancestor where appropriate, debounce bursts, and re-enumerate affected areas. Never convert a notification directly into a trusted byte delta. Dropped events, changed roots, or invalid event history require broader reconciliation; periodic budgeted verification remains necessary. [Apple FSEvents guidance](https://developer.apple.com/library/archive/documentation/Darwin/Conceptual/FSEvents_ProgGuide/UsingtheFSEventsFramework/UsingtheFSEventsFramework.html)

Capture a change-stream boundary before the baseline walk, persist incoming dirty work, and reconcile changes that occurred during it. Advance a durable event cursor only after the corresponding metadata updates or dirty queue are durably committed. Use scan generations and only infer missing entries after a directory completed successfully; an interrupted/denied enumeration must never look like mass deletion. Recover crashes conservatively. Re-resolve access and volume identity on reconnect; invalidate old history after replacement, reformat, or unavailable journal continuity.

Ignore the app's own cache/event feedback within the scanned scope. Under an event storm, widen and deduplicate dirty work, cap memory, back off, and display “Catching up.” If a filesystem cannot deliver reliable events, label this and use explicit refresh or a bounded periodic reconciliation. Network shares are outside the initial automatic-watching performance promise.

## Permissions and locked disks

A visible disk is not automatically readable. Use security-scoped bookmarks for authorized locations across relaunches, balance access lifetimes, and report inaccessible folders. A read/write grant supports a later explicit Trash action, but does not authorize automatic deletion. Unlocking and granting DiskBop file access are separate steps. The sandbox still applies, and broader disk visibility/detection must be proven in a signed sandboxed build. [Apple file access and bookmarks](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) · [Sandbox limitations](https://developer.apple.com/documentation/security/protecting-user-data-with-app-sandbox)

Pending clarification of “decrypt,” the conservative proposed encrypted-disk behavior is a **Locked** state with no live file or free-space claim and a handoff to the macOS disk tools. Unlocking a disk retains encryption; turning encryption off is a different operation and is not part of cleanup. Do not collect a disk password in an unvalidated custom flow. Discovery of never-mounted locked volumes and a direct unlock integration are feasibility gates, not guaranteed Store capabilities.

Remembered offline disks may show their last capacity reading with a date. For encrypted disks, default to a memory-only file inventory, discard it on lock/unmount, and hide old filenames immediately. Persist only minimal disk identity and user preferences. This avoids leaving a plaintext file index after the volume is locked, at the cost of a new baseline on reconnect. Any future persistent encrypted inventory needs a separate design and explicit user choice.

## Performance acceptance plan

All numbers below are proposed budgets, not benchmark results. Publish reproducible measurements before promising speed.

| Scenario | Measure / initial budget |
| --- | --- |
| Open watched disk | Cached capacity and first indexed page visible within 150 ms p95 on reference hardware; freshness clearly labeled |
| Change age/size filter | First 100 matches within 150 ms p95 for a one-million-entry index on the reference Mac; no filesystem walk |
| Initial scan | Compare total time, time to useful first results, CPU, bytes read, syscalls, memory, and energy for Foundation versus bulk enumeration |
| Memory growth | Target under 200 MB incremental scanner/index working memory at one million entries; exclude bounded OS file cache and report total RSS separately |
| Idle watching | No recursive enumeration on an unchanged disk, no content reads, and under 0.1% of one CPU core on average over 10 minutes after settling; report timer wakeups and energy too |
| Incremental edit burst | 1,000 changed files across a million-entry tree; verify only necessary areas are reconciled unless event flags require a wider scan |
| Pause/cancel | UI acknowledges within 100 ms; scheduling stops promptly, while blocked I/O is explicitly tracked |
| Correctness | Stable-tree totals/identities match an independent reference; mutations, lost events, crashes, disconnects and denied folders never produce falsely complete data |

Test warm and genuinely cold/reconnected cases separately on APFS SSD, USB HDD, APFS encrypted external media, and exFAT. Include wide and deep trees at 10k/100k/1m entries, tiny files, large sparse files, hard links, APFS clones, packages, placeholders, unreadable directories, renamed roots, and events during the baseline. Never extrapolate a warm SSD run to a cold HDD. Use synthetic fixtures and record hardware, filesystem, OS, permissions, competing I/O, engine settings, and repeated-run distributions. Inspect with Time Profiler, File Activity, Allocations, and energy tools. A single elapsed-time claim is insufficient.

## Business and delivery impact

The differentiation now includes a useful persistent disk overview and fast return visits, plus understandable old-file search. This raises the implementation and maintenance burden: watching, index migrations, reconnection, and large-volume correctness enter the core scope. Keep the €2.99 launch proposal and free signed OSS route, but do not carry over the two-hour monthly maintenance assumption as a forecast.

Using the v2 illustrative 15% commission and support assumptions, four maintenance hours/month plus the €100 account allowance means a €2,020 annual budget: approximately **1,176 sales at €2.99** or **645 at €4.99**. These are arithmetic scenarios, exclude initial development and free-user support, and are not demand forecasts. Keep €4.99 under consideration rather than compensating with ads or unnecessary feature gates.

Engineering order: (1) sandboxed discovery/capacity/access proof; (2) benchmarkable scanner and index; (3) persistent watching, event recovery and disk states; (4) age/size filters and review/Trash integration; (5) ordinary-person comprehension and energy testing; (6) signed direct and Store release validation. Watching and basic filters are required for the revised MVP; exact throughput, third-party encrypted formats, network-drive watching, treemaps, duplicate hashing, and automatic cleanup are not promised.
