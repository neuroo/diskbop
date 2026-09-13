# DiskBop interactive concept review

12 September 2026 · Second product iteration

The conversation contains an interactive desktop concept using the saved DiskBop avatar and menu icon. All files, sizes, dates, Finder views, permission dialogs, scans and Trash operations are simulated. No real folders are read and no real files are moved. This is a design review, not a native application or evidence of usability with customers.

## Explore the journey

The initial view is Downloads with 24.6 GB of sample file data. Use **Check a folder…** to start at the welcome screen. Continue through folder choice, checking, opening folders, inspecting files, choosing items, reviewing their full locations, and the simulated Trash outcome.

Click a filename to inspect a file or open a folder. Checkboxes add items to review. Nothing starts selected. Search filters the current folder while the review includes all selected items. Selecting a parent folder replaces any selected children so the same content is counted once.

The design controls offer welcome, results, review, finished, permission declined, partial scan, and partial removal states, plus comfortable/compact rows, size bars, and violet/blue accents. These controls belong to the concept review; they are not proposed app settings.

The folder picker illustrates the macOS handoff. Its example checks Downloads; Documents and Movies are illustrative entries. File previews show representative metadata, not actual Quick Look output. Finder and Trash views illustrate the external handoff. Native integrations must be validated separately.

## What changed in this iteration

- A familiar file list is the primary experience, with proportional size bars. The treemap is deferred.
- The checked folder is visible throughout. File data and available disk storage have separate labels.
- The welcome screen carries the mascot; file decisions use restrained, factual copy.
- Selection means “review,” with the Trash action on its own review screen.
- Canceling the picker returns to welcome. Stopping a check produces incomplete results with a retry action; permission failure has separate wording.
- A Trash outcome reports items moved and keeps the available-space reading unchanged. It makes no immediate recovered-space claim.

## Checks performed

Manually exercised in the browser: welcome and picker cancellation, interrupted checking, file details, selection, search, folder navigation, parent/child deduplication, review, and simulated Trash outcome. Verified the sample 7.9 GB two-file outcome and the 3.1 GB single-file outcome against unchanged 18.4 GB available storage. Inspected desktop and 390-pixel layouts and file-dialog appearance. No console warnings or errors were reported in the inspected final flow.

These checks validate the concept's interactions only. They do not validate native permissions, filesystem identity, cloud semantics, Quick Look, Trash recoverability, VoiceOver, performance, App Store acceptance, or user comprehension. Those remain explicit gates in the [MVP and UX specification](mvp-ux-v2.md).

Next implementation decision: prove the authorized-folder scan → preview → reviewed native Trash journey with synthetic fixtures in a sandboxed macOS prototype before expanding functionality.

## Disk-watching revision (v3)

The newer conversation mockup starts at Your disks. It adds connected, locked, and disconnected cards; a menu popover; watching and file-update controls; independent space refresh; recursive sample-file results; Last changed, minimum size, kind and sort controls; custom cutoff dates; and explicit unknown dates. All operations remain simulated, including the proposed macOS unlock handoff. No passwords are collected. The encrypted-disk interpretation is tentative pending clarification.

Browser checks exercised combined age/size filters (four matching files, 19.6 GB), a selected file hidden by a later kind filter, review of that hidden selection, a simulated 3.1 GB Trash outcome without an increase in available space, unknown-date results, paused updates with independent capacity refresh, the file-update state, the menu popover, and locked-disk guidance. Inspected desktop, 390-pixel, and 320-pixel layouts; verified pausing an active file update preserves its previous freshness label. The inspected flow reported no browser console warnings or errors. Dates are sample values relative to 12 September 2026.

The detailed scanner architecture and proposed performance budgets are in [Disk watching v3](disk-watching-v3.md); these have not been benchmarked or implemented. The earlier first-cleanup mockup remains a reference for folder navigation and partial-failure flows.
