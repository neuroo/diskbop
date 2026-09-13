# DiskBop — business case, second iteration

**Current direction: [Disk watching v3](disk-watching-v3.md).** Disk watching, a disk overview, and basic age/size filters are now core requirements. This v2 document remains useful background; its deferral of monitoring and basic filters no longer applies. The v3 proposal also revisits maintenance costs.

**Decision proposal · 12 September 2026.** This refines the [market research](product-research.md). Buyer descriptions, prices, costs and success thresholds below are hypotheses to test. They are not measured demand, forecasts or competitor usability findings.

## The person and the moment

Build first for an ordinary Mac owner with a full laptop: a download or update fails, a storage warning appears, or they need room for a new project. They recognize Downloads, Documents and videos but cannot tell which nested folders matter. They are worried about losing something important and have little interest in maintaining their computer every week.

Their job is: **“Help me find a few large things I recognize, check them, and remove only what I choose.”**

The outcome is confidence and usable storage. Opening the app daily, keeping a menu-bar dashboard running, and deleting the largest possible amount are poor success measures for this buyer. A successful cleanup may end with the app closed for months.

Secondary buyers include a person helping a relative and someone tidying an external drive. Developers can discover and contribute to the OSS project, but developer caches must not define the first-use experience.

## Why choose this when alternatives exist?

macOS already has storage management, and several free analyzers exist. GrandPerspective is an especially close precedent: its Mac App Store edition is currently **US$2.99**, with a capable treemap, previews, filters and deletion. Cheap pricing, a friendly mascot and open source are therefore insufficient differentiation. [GrandPerspective Store listing](https://apps.apple.com/us/app/grandperspective/id1111570163?mt=12)

Our hypothesis is a better decision workflow: familiar folders, readable sizes, preview before selection, a short review step, and clear explanations of what happened. This must outperform a user's current method in observation; it cannot merely look friendlier in screenshots.

Suggested public promise:

> **Make room for what’s next.** Find large files, see what they are, and move the ones you choose to Trash.

Supporting proof: native Mac interface; local processing; no account; no subscription; no preselected deletion; complete source available. Explain authorized-folder coverage before purchase. Avoid promises to clean all “System Data,” speed up the Mac, or recover a fixed number of gigabytes.

## What the purchase funds

Launch proposal: **€2.99 once on the Mac App Store**, alongside the complete MIT-licensed source and a **free signed, notarized direct download**. The core workflow should match across channels. The Store purchase supports maintenance and supplies Store installation and updates; do not invent feature restrictions to justify it.

Offer both routes clearly on the project page: “Mac App Store · €2.99” and “Free download · GitHub.” Explain the relationship in one sentence. GitHub source visibility is a trust signal and a contribution path; ordinary buyers should never need to compile the app.

Treat **€4.99** as a candidate regular price to validate, not an automatic upsell. It remains a small one-time purchase while leaving more maintenance margin. Start at €2.99 if building the Bop family and reach matter most; revisit only after observing sales and support. Make no unlimited lifetime-development promise.

## Small-price economics

Illustrative calculation: `customer price ÷ 1.20 × (1 − commission)`. The **20% included tax is a modeling assumption**, not a tax determination or a universal Store rate. Apple currently publishes a standard 30% commission and 15% for eligible, enrolled Small Business Program members; the model assumes ordinary Store terms, not alternative EU arrangements. [Apple fees](https://developer.apple.com/programs/whats-included/) · [Small Business Program](https://developer.apple.com/app-store/small-business-program/)

| Per paid copy | €2.99 price | €4.99 price |
| --- | ---: | ---: |
| Illustrative proceeds, 15% commission | €2.12 | €3.53 |
| Illustrative proceeds, 30% commission | €1.74 | €2.91 |
| Less modeled support, per sale | €0.40 | €0.40 |
| Contribution after support, 15% commission | €1.72 | €3.13 |
| Paid copies/year to cover €1,060, at 15% | 618 | 339 |
| Paid copies/year to cover €1,060, at 30% | 789 | 423 |

Support assumes 5% of paying customers contact us for 12 minutes at a €40/hour labor value. Annual cost assumes two maintenance hours/month at that rate (€960), plus a €100 account allowance. Apple membership is actually **US$99/year or local currency**, shared across our apps; €100 is a budget assumption, not a quoted European fee. [Membership](https://developer.apple.com/programs/whats-included/)

The table excludes initial development, free-user support, refunds, income tax, and unusual compatibility incidents. It is a lower-bound sustainability exercise. Each extra support hour consumes roughly 23 sales at €2.99 under the 15% scenario. Four maintenance hours/month would nearly double the annual requirement. At this price, broad functionality and personal troubleshooting are expensive promises.

Recommendation: run DiskBop as a focused side product until paid demand supports more. Log engineering and support time; reserve an initial development budget before implementation. Shared Bop release tooling lowers costs, but OSS contributors and unpaid founder time are not a guaranteed operating plan.

## Acquisition that fits the margin

1. **Existing Bop audience:** a small optional link in PasteBop's About/help area and project README. Test interest without adding interruptions.
2. **App Store discovery:** screenshots showing a recognizable folder, an identifiable large file and the review step. Describe “disk space” and “large files” accurately; avoid cleaner claims the build cannot fulfill.
3. **Useful search content:** concise pages answering where large Downloads are and why Trash still occupies space. Include real app examples and the free route.
4. **Mac communities and OSS:** maintain a clear GitHub README, signed releases and a short demonstration. Seek feedback where promotion is permitted. GitHub stars measure interest, not purchases.

Do not budget paid acquisition before measuring proceeds and support. With about €1.72 contribution in the launch-price illustration, there is little room for acquiring each customer through ads.

## Validation and scope gates

These are proposed decision rules, not evidence of what the market will do.

| Gate | Small experiment | Continue when / response if missed |
| --- | --- | --- |
| Problem | Interview 12 ordinary Mac users, including people who recently ran short of storage. Ask about their last incident and current method before showing DiskBop. | At least 6 describe a concrete recent problem finding or deciding about large files. Otherwise narrow the audience before building. |
| Initial usability comparison | Observe 10 target users using the interactive prototype on unfamiliar sample files; compare with their current method in counterbalanced order. | Initial signals: at least 8 complete find → preview → review without coaching and at least 9 explain that Trash still occupies storage. Record time and hesitation as diagnostic measures. These signals do not satisfy the release gate below. |
| Technical feasibility | Test a sandboxed scanner and Trash operation on synthetic local and external-drive files, including lost permissions and partial failures. | No unresolved data-loss or misleading-result defect. If supported access makes the promised journey unworkable, revise the promise before building more UI. |
| Paid demand | After release, inspect 90 days of Store sales, refunds and support time; aim for 150 paid copies as an initial signal. | This is near, but below, the illustrative €2.99 maintenance run rate. If sales remain below 75 after at least 500 qualified Store product-page views, revise positioning or price once, then hold scope. Low traffic tests distribution first. |
| Sustainable operation | Review quarterly, using actual proceeds and all support time, including free users. | Expand only when contribution covers the agreed maintenance budget. Otherwise retain a stable narrow utility or schedule maintenance-only releases. |

After the initial 10-person comparison, iterate the design in **formative rounds of five fresh typical users**, as specified in the [MVP and UX proposal](mvp-ux-v2.md). Before release, **every tester in the final round must understand the checked scope, selected items, continuing storage use of Trash, and any operation failures**. No unintended file may be moved; at least four of five should finish the ordinary journey without coaching. Investigate unintended selections and comprehension failures, revise, and retest. A 9/10 comprehension result is an initial signal only, never permission to ship known confusion. Small rounds reduce uncertainty; they do not establish universal usability.

Use Store reports and voluntarily observed beta sessions; the app does not need path-uploading analytics. Track completed intended cleanups, comprehension, failures, support burden and paid proceeds. Keep duplicate finding, automatic cache cleanup, cloud offloading, relocation and ongoing monitoring outside version 1 until the basic journey earns demand.
