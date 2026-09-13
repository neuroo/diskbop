# DiskBop: market research and product direction

**The [disk-watching v3 proposal](disk-watching-v3.md) is now the current direction; it adds passive watching, disk overview, and age/size filters. Iteration 2 superseded the original scope and pricing recommendations below.** The current [MVP and UX proposal](mvp-ux-v2.md) starts with a list-first workflow and defers treemaps and advanced filters. The [business case v2](business-case-v2.md) proposes a €2.99 Store launch price, compares a possible €4.99 price, and adds explicit cost assumptions and validation gates. The competitor research and macOS constraints here remain supporting references, not a current implementation checklist.

Research checked **12 September 2026**. This is a product proposal based on official product pages, repositories, and Apple documentation. Competitors were not installed or benchmarked; their advertised features are not independently measured. Prices below are published USD prices, not French checkout quotes; regional prices, taxes, and offers may differ.

## Recommendation

Build a small native Mac app with one clear job:

> **See what takes up space. Review it. Move what you choose to Trash.**

The proposed business model is viable as a distribution pattern: open source on GitHub, a free signed and notarized download, and a **€2.99 one-time Mac App Store edition** for convenient installation, automatic updates, and supporting development. This price is our proposal, not a configured App Store price.

GrandPerspective already offers essentially this free-plus-paid-store model. Cheap pricing and open source will therefore support the positioning, but will not distinguish DiskBop by themselves. The opportunity to test is a more approachable workflow: readable folder sizes, understandable explanations, confident file selection, and honest results. [GrandPerspective](https://grandperspectiv.sourceforge.net/)

The HDD mascot is visual branding. The app should work with SSDs and external drives too.

## What already exists

| Product | Published price and distribution | Relevant capabilities | Implication for DiskBop |
| --- | --- | --- | --- |
| **macOS Storage settings** | Included with macOS | Storage categories, management recommendations, file cleanup and external-storage guidance. | This is the free baseline. DiskBop needs a better way to follow space into nested folders. [Apple](https://support.apple.com/en-ca/102624) |
| **DaisyDisk** | $9.99 one-time direct license; also Mac App Store | Interactive disk visualization, preview and cleanup; advanced direct-edition capabilities for restricted and purgeable space. | Strong polished-app benchmark. Store and direct capabilities differ, so do not assume every advertised cleanup feature can ship in the Store. [Product](https://web.daisydiskapp.com/) · [Edition differences](https://daisydiskapp.com/guide/4/en/Editions/) |
| **GrandPerspective** | Free GPL source/download; $2.99 Mac App Store | Treemap, search, filters, Quick Look, Finder reveal, deletion, saved scans and exports. Actively maintained, with 3.8.0 released in August 2026. | Closest business-model competitor; already feature-rich. Test whether a list-led interface and guided review are easier for our audience. [Official site](https://grandperspectiv.sourceforge.net/) · [US Store](https://apps.apple.com/us/app/grandperspective/id1111570163?mt=12) |
| **OmniDiskSweeper** | Free direct download | Files and folders sorted largest first, opening items, and moving them to Trash. | A simple size browser already solves much of the core problem. This should be the usability baseline. [Product](https://www.omnigroup.com/more/) · [Freeware announcement](https://www.omnigroup.com/blog/OmniWeb_OmniDazzle_OmniDiskSweeper_and_OmniObjectMeter_now_freeware) |
| **Disk Inventory X** | Free GPL app | Treemap and file/folder sizes. Official site still advertises 1.3 for macOS 10.13–10.15. | Historical reference; current compatibility is not established by its published support information. [Official site](https://www.derlien.com/) |
| **CleanMyMac** | Direct store displays $39.95/year, $9.95/month, or $119.95 one-time for one Mac; also App Store | Broad maintenance suite, large/forgotten files, duplicate and similar-photo cleanup, and cloud-storage cleanup. | Shows the broader paid category. DiskBop should remain economical by keeping its scope narrow. Store pricing was not verified; one-time purchase covers the current major version. [Pricing](https://macpaw.com/store/cleanmymac) · [Features](https://macpaw.com/cleanmymac) · [Purchase terms](https://macpaw.com/support/cleanmymac/knowledgebase/purchase-options) |
| **Mole** | Free GPL-3.0 CLI; separate proprietary native app at $19 one-time for two Macs | Cleanup, uninstalling, developer artifacts, disk maps and system monitoring. Native app includes Finder and Trash actions. | Modern competition already combines native design and low pricing. Its graphical app is not the open-source CLI. [Repository](https://github.com/tw93/Mole) · [Native app](https://mole.fit/) |
| **Pearcleaner** | Free, source-available under Apache 2.0 plus Commons Clause | App removal, orphaned files and development-environment management. Repository says active development is on hold. | Adjacent app-cleanup reference, not a permissive OSS foundation for this paid product. Its published terms restrict monetization. [Repository and license explanation](https://github.com/alienator88/Pearcleaner) |

The comparison does **not** establish demand for another analyzer. It establishes a crowded category, a workable distribution precedent, and specific workflows worth testing.

## Features that matter for version 1

| Priority | Feature | Minimum useful behavior |
| --- | --- | --- |
| P0 | **Fast folder and volume scanning** | Choose a folder or accessible volume; stream partial results; show progress; cancel immediately; handle disconnected drives and inaccessible folders without losing the rest of the scan. |
| P0 | **Largest folders and files first** | Sortable hierarchical list with size bars, full path and breadcrumbs. A compact visual map shares selection with the list. The list remains fully usable without interpreting the map. |
| P0 | **Quick Look and Finder reveal** | Let people identify a file before acting. Show type, size, modified date and location. Cloud-only previews require an explicit decision if they may download content. |
| P0 | **Search and practical filters** | Name, minimum size, kind and modified date; quick views for large files, older downloads, installers and archives. Age is a search criterion, not evidence that a file is disposable. |
| P0 | **Review basket and Move to Trash** | User selects every item; review count, paths and size estimate; remove overlapping parent/child selections; confirm once for the batch; report individual successes and failures. |
| P0 | **Clear recovery route** | Keep an operation record, offer Open Trash, and explain recovery through Finder. Only offer in-app Undo where restoration has been validated under the sandbox and cannot overwrite an existing file. |
| P0 | **Truthful disk accounting** | Distinguish file size from allocated size and system-reported capacity. Mark partial scans and unknown sizes. Explain why totals may not reconcile. |
| P0 | **Protection of application data** | Treat app bundles and libraries as whole units by default. Protect system-managed paths; do not recommend deleting arbitrary contents of Photos libraries, Mail stores, or app databases. |
| P0 | **Private, native, accessible operation** | Local scanning, no account, no uploading file paths, no analytics by default; keyboard navigation, VoiceOver labels, dark/light support, and no continuous scanning while idle. |
| P1 | **Explain recognized locations** | Small, auditable descriptions of selected developer artifacts or caches, including consequences and regeneration cost. Unknown items receive no “safe to delete” claim. |

The visual-map recommendation is a design hypothesis. Start with a modest treemap plus a strong file list; test whether it earns its screen space before building multiple chart modes.

### Proposed first-use flow

1. **Choose a folder to inspect** using the macOS picker. Offer recognizable starting locations such as Downloads, Documents, Movies, and external volumes.
2. **See where space goes** in a size-sorted folder list with matching visual overview.
3. **Inspect a large item** with Quick Look, its full path, and a plain explanation where known.
4. **Add chosen items to review**. Nothing is preselected for removal.
5. **Move the reviewed selection to Trash** and show any failures.
6. **Show “Moved to Trash” separately from available space**, with an Open Trash action. The user can empty it in Finder; refresh system-reported capacity afterward.

Example proposed copy:

> 8 items moved to Trash · 12.4 GB of selected file data  
> Files in Trash still use storage. Open Trash to review or empty it.

The second line is necessary: Apple explicitly states that moving a file to Trash does not make its space available. DiskBop should not announce “12.4 GB freed” after that operation. [Apple storage guidance](https://support.apple.com/en-ca/102624)

## The important macOS constraints

### The App Store scope must work inside the sandbox

Mac App Store guideline 2.4.5 requires appropriate sandboxing, forbids root escalation, and requires Store-delivered updates. Build the Store version around supported access and file operations from the start. [Apple review requirements](https://developer.apple.com/app-store/review/guidelines/#hardware-compatibility)

Use the system picker to grant access to selected folders and security-scoped bookmarks to retain access across launches. Bookmark expiry and permission denial need usable recovery paths. Full Disk Access is a separate permission layer; it does not remove the App Sandbox or override every other filesystem restriction. A selected parent folder can still contain protected descendants. [Apple file access guide](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) · [Apple DTS explanation](https://developer.apple.com/forums/thread/678819)

**Product consequence:** market scanning of authorized locations and clearly display coverage. Do not promise unrestricted “clean all System Data.” DaisyDisk's documented edition differences provide a concrete example: privileged scanning and certain hidden/purgeable-space actions are unavailable in its Store edition. [DaisyDisk editions](https://daisydiskapp.com/guide/4/en/Editions/)

### Disk totals need a defined meaning

A file's logical length, allocated storage, and the storage recovered after deletion can differ. Apple's allocated-size resource key includes metadata; APFS clones share underlying content; Time Machine manages local snapshots and counts their storage as available. Adding file sizes is therefore not proof of uniquely used or reclaimable disk space. [Allocated-size API](https://developer.apple.com/documentation/foundation/urlresourcekey/totalfileallocatedsizekey?language=objc) · [APFS clones](https://developer.apple.com/documentation/xcode/reducing-your-app-s-disk-usage) · [Snapshots](https://support.apple.com/en-ie/102154)

Proposed implementation rules:

- Keep logical size, available allocated-size metadata, and system volume-capacity readings separate.
- Deduplicate hard links by stable file identity within a volume.
- Never follow symlinks into unrelated trees or scan the same mounted volume twice.
- Do not label sums of allocated sizes as exact unique APFS usage; shared extents need more than a simple sum.
- Keep cloud placeholders distinct from locally present content; ordinary scanning should not fetch file contents.
- If coverage is incomplete, display an unattributed/unchecked amount only where a compatible capacity calculation supports it. Do not manufacture a precise “System Data” breakdown from the difference.
- After cleanup, refresh capacity and label the result as a system reading. Other processes and snapshots can affect the change.

### Trash needs real file-operation handling

Use the native `FileManager.trashItem(at:resultingItemURL:)` API. It returns the destination URL, which may have a changed filename. Retain that information for the operation record and possible restoration. [Apple API](https://developer.apple.com/documentation/foundation/filemanager/trashitem%28at%3Aresultingitemurl%3A%29?changes=_1)

Before acting, recheck item identity and access because files can change after scanning. If Trash is unavailable, fail clearly rather than switching to permanent deletion. Test external disks, name collisions, moved files, and batches with partial failures.

Cloud deletion is especially distinct from removing a downloaded local copy. Apple provides separate iCloud eviction behavior; provider-specific offloading should be a later, explicitly scoped feature. [Apple iCloud storage guidance](https://developer.apple.com/documentation/xcode/reducing-your-app-s-disk-usage)

## What to defer

| Later capability | Why it should wait |
| --- | --- |
| Developer-artifact cleanup | Useful for the initial GitHub audience, but each recognized location needs provenance, access checks, and clear effects. Do not classify folders solely by names such as `build` or `dist`. |
| Scan history / “what grew?” | Valuable for repeat use; needs a stable identity model and clear handling of partial scans. |
| Move to another folder or external drive | Separate transfer workflow with destination permission, collisions, interruption recovery and verification before source removal. |
| Exact duplicate finder | Requires content comparison and special care for shared APFS storage, packages, and libraries. |
| Cloud “remove local download” | Different APIs and guarantees across providers; easily confused with deletion everywhere. |
| Low-space menu-bar alert | Could fit the Bop family; keep it opt-in and cheap while idle. |

Exclude broad automatic cache purging, RAM/speed boosters, antivirus, privileged repair helpers, snapshot deletion, and app-binary stripping from the initial product. They materially expand maintenance costs and distract from locating and reviewing user files.

## OSS, price and delivery proposal

**License:** use MIT for new code, matching PasteBop's current license. MIT expressly permits commercial distribution while requiring its notices to remain. Keep a clear policy for project branding, and review dependencies individually before inclusion. This is a proposed choice, not a license applied to this project yet. [MIT text](https://opensource.org/license/MIT)

**GitHub:** publish the complete app source, build instructions, tagged releases, changelog, tests for file operations and accounting, and issue templates. Provide a free signed/notarized DMG so source availability does not require users to work around Gatekeeper.

**Mac App Store:** propose €2.99 upfront, with the complete intended version-1 workflow, no subscription, account, licensing server, or paid cleanup unlock. The purchase supports maintenance and buys Store convenience. Keep the core behavior aligned across channels; any future direct-only capabilities must be described clearly.

**Two delivery paths from one source tree:**

| Channel | Delivery approach |
| --- | --- |
| GitHub direct release | Developer ID Application signing, hardened runtime, secure timestamp, notarization, stapled ticket, and a clean-machine Gatekeeper check. |
| Mac App Store | Appropriate Store distribution signing/provisioning, sandboxed build, App Store Connect submission, review, and Store updates. Separate notarization is not required for Store delivery. |

Apple distinguishes notarization from App Review. The direct path is an automated notarization check; the Store submission follows its own review/distribution process. [Apple notarization documentation](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution?changes=la_9_1) · [Packaging and installation testing](https://developer.apple.com/documentation/xcode/packaging-mac-software-for-distribution?changes=_7)

Apple Developer Program membership is US$99 per year or the local equivalent. The standard published commission is 30%; the Small Business Program reduces paid-app commission to 15% for eligible, enrolled developers. Membership is an account cost, not a separate charge per Bop app. Model the business using net proceeds after taxes and commission, and keep support costs small. [Membership](https://developer.apple.com/programs/whats-included/) · [Small Business Program](https://developer.apple.com/app-store/small-business-program/)

PasteBop's local README already documents a release pipeline with optional Developer ID signing and notarization secrets, although it says current releases are ad-hoc signed. That workflow is a useful starting reference; DiskBop's Store archive and sandbox behavior still need their own implementation.

## Suggested build sequence and decision gates

1. **Brand concept — completed here.** The 1254 × 1254 avatar is saved at `img/diskbop-avatar-v1.png`; its exact generation prompt is in `docs/avatar.md`. The monochrome menu-bar glyph and template imageset are in `img/menu-bar/`. A small app-icon treatment remains separate design work.
2. **Sandbox feasibility prototype.** A minimal signed SwiftUI/AppKit app selects a folder, scans its children, persists access, previews an item, and trashes a synthetic test file. Validate relaunch, denial, external-volume access, Trash behavior and recovery. This is the first engineering gate.
3. **Read-only analyzer.** Build the scanner, list, search and compact map; test hard links, symlinks, sparse files, APFS clones, cloud placeholders, large trees and partial access. Publish a repeatable benchmark before making performance claims.
4. **Reviewed cleanup.** Add the basket, native Trash calls, operation records, identity checks, partial failure reporting and accurate post-action text. Use synthetic fixtures, not personal files, for destructive-operation tests.
5. **Usability beta.** Observe 5–10 target users completing the same tasks in DiskBop and their current tool: locate a large folder, identify a file, and remove only the intended item. Target: most complete the flow without explanation and understand that Trash still occupies storage.
6. **Release preparation.** Deliver tagged source and signed artifacts; complete privacy/support pages and Store screenshots; validate clean installation, permission persistence across updates, and the submitted build's entitlements. Submit only features demonstrated by the Store build.

Use native Swift with SwiftUI and AppKit integration, sharing a testable scanner/model layer. macOS 14+ is a reasonable provisional baseline consistent with PasteBop; decide Intel support from actual testers and CI capacity before committing publicly.

The strongest first milestone is a **small sandboxed app that scans an authorized folder, identifies its largest contents, and reliably moves a reviewed selection to Trash**. That proves the central experience before investing in more cleanup categories.
