# DiskBop MVP and UX, iteration 2

**Current direction: [Disk watching v3](disk-watching-v3.md).** Disk watching, a disk overview, and basic age/size filters are now core requirements. This v2 document remains useful background; its deferral of monitoring and basic filters no longer applies. The v3 proposal also revisits maintenance costs.

**12 September 2026 · Product proposal, not an implemented app**

DiskBop helps an ordinary Mac owner find a large item they recognize, inspect it, and decide whether to move it to Trash. The intended experience is calm and understandable, with a small number of explicit actions. Speed matters after users understand what they are doing.

The mockup uses illustrative data: **24.6 GB of file data checked in Downloads** and **18.4 GB available of 256 GB** on the containing disk. These describe different things. Neither is a scan of the user's real computer; the mockup must identify its sample data.

## Product promise and boundaries

> See what takes up space. Review it. Move what you choose to Trash.

Version 1 checks folders the user authorizes. It does not promise to explain every byte on the Mac. Selected file sizes are not a prediction of recoverable storage. Moving files to Trash does not itself make their storage available.

The mascot supplies warmth on welcome and completion screens. It should not endorse a file as disposable or celebrate removal so strongly that it pressures the user.

## The minimum journey

| Step | Experience and copy |
| --- | --- |
| Start | **“Let’s find what’s taking up space.”** Primary action: **Choose a folder**. Supporting text: “DiskBop checks folders you choose.” Downloads is a recognizable suggestion, not an implication that access is already granted. |
| Grant access | Use the native macOS folder picker. Explain its purpose before it opens. Cancel returns to the start without an error. A browser mockup of this step must be identified as a simulation. |
| Check | **“Checking Downloads…”** Show actual items checked and a Stop action. Do not invent percentages or completion estimates. |
| Inspect | Title: **Downloads**. Summary: **“24.6 GB of file data checked.”** Show the chosen location and completion status. Largest items appear first. |
| Preview | Selecting an item shows its name, full location, kind, size, and last modified date. Provide **Preview** and **Show in Finder**. Use “Last modified,” not “Unused.” |
| Review | Nothing is preselected. A persistent selection summary leads to **Review items**. Show every chosen item and its location, allow removal from the selection, then confirm with **Move 3 items to Trash**. |
| Outcome | **“3 items moved to Trash.”** Follow with **“Files in Trash still take up space.”** Offer **Open Trash**. Refresh available storage as a separate system reading. |

## Information and interaction design

Use a native, list-led window. The sidebar contains the checked folder, Review with its item count, and Choose folder. Put system-reported available storage at the bottom with low emphasis. Label it separately from checked-folder totals.

Rows contain a recognizable icon, filename, size, and proportional size bar. A folder opens through an explicit navigation action; its checkbox adds the whole folder to review. Breadcrumbs and Back preserve the familiar Finder relationship between locations. Search applies to the checked location and states that scope.

Keep focused rows stable as scan results arrive. Preserve item selection while navigating or searching, and always expose the complete review list. Show full paths in detail and review even when rows truncate them. A date or large size is information, never evidence that an item is safe to remove.

The visual mockup may include a treemap comparison in design controls. It is deferred from the MVP and is not a promised in-app feature.

## Functional requirements for version 1

- Scan an authorized directory, stream useful results, cancel, drill into directories, and search the checked location. Preserve partial results with an explicit status.
- Preview locally available items and reveal them in Finder. Identify packages and libraries as whole units by default; do not invite deletion of their internal databases.
- Keep review selection tied to stable item identity. Deduplicate parent/child selections so an item is not counted or operated on twice. Show when a folder selection includes its contents.
- Recheck identity, location, and permission before every Trash operation. Report changed, missing, or inaccessible items individually. Use native Trash behavior and never substitute permanent deletion.
- Keep an operation record, including actual Trash destinations, for outcome reporting. Offer Open Trash. In-app Undo waits until collision handling and sandbox restoration have been validated.
- Separate file-size totals from system capacity. Label unknown measurements and partial coverage. Do not infer an exact “System Data” amount from the difference.
- Support keyboard navigation, visible focus, VoiceOver names and state, readable contrast, light/dark appearances, and size information that does not depend on color. Scan locally, require no account, and remain idle between checks.

## States that need complete designs

**Permission denied or expired:** “DiskBop couldn’t open this folder.” Offer **Choose folder again** and preserve the existing context. Do not present broad permission requests as a universal fix. Cancelling the folder picker is a separate outcome: return to welcome without an error or permission-denied message.

**Partial or stopped check:** “Some folders couldn’t be checked” with **View folders** and individual reasons. User cancellation becomes **Stopped · partial results**. Never silently present either as complete coverage.

**Disconnected disk:** “The disk was disconnected. Reconnect it to check again.” Retain visibly stale results; revalidate before allowing file operations. A read-only disk or unavailable Trash produces a specific failure, not another deletion method.

**Cloud items:** Show detected availability, for example **Only in iCloud**, without presenting the remote file size as local space to recover. Any preview requiring download needs an explicit decision. Explain the consequence for recognized synced items before deletion. Do not offer cloud offloading in version 1; unknown availability remains unknown.

**Partial Trash failure:** “2 items moved. 1 couldn’t be moved.” Keep the failed item and reason visible, with a relevant retry action. An empty selection, empty folder, no search matches, and files changed since checking each need a useful next action.

## What waits

Defer treemaps, advanced filter builders, duplicates, automatic cache cleaning, developer artifacts, app uninstalling, scan history, cloud offloading, transfers to other disks, and background alerts. The menu popover can provide available storage with its check time and an Open DiskBop action; it needs no health score or automatic cleanup.

## Acceptance and next engineering gate

The [business case](business-case-v2.md) proposes an initial 10-person comparison with users' current methods. Follow it with formative design rounds of **five fresh typical Mac owners** using synthetic files. They should locate a large item, preview it, select two specified items while keeping a third, complete review, interpret a partial check, and interpret a mixed-success outcome.

After iteration, **every tester in the final round must understand the checked scope, the selected items, the continuing storage use of Trash, and which operations failed**. No unintended file may be moved. Four of five should finish the ordinary journey without coaching. Time and hesitation are secondary measures. The initial comparison's 9/10 comprehension signal cannot substitute for this release gate. These are formative release gates, not proof of universal usability; retest revised flows with fresh participants.

Next, build a small sandboxed native prototype: picker → scan → preview → reviewed Trash operation on synthetic fixtures. Verify persistent access after relaunch, denial and expiry, directory navigation, identity changes, overlapping selections, cloud placeholders, external-disk interruption, and partial failure. Validate the Store-compatible workflow before expanding scope or promising broader access. Technical source references and delivery constraints remain in [the original research](product-research.md).
