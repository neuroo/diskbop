# DiskBop avatar

First concept, created 12 September 2026 with the built-in image generation tool.

- Master asset: `../img/diskbop-avatar-v1.png`
- Family reference: `../../pastebop/img/pastebop-avatar-v2.png`
- Direction: PasteBop's pearlescent material, quotation-mark eyes, small smile and rounded limbs, translated to an exposed HDD platter and actuator.
- This is a brand illustration; the final small-size app icon remains a separate design pass.

## Menu-bar version

Created as an editable vector to match PasteBop's existing template-icon family.
It retains the quotation-mark eyes and smile inside a simplified HDD platter,
with a rounded drive outline and read arm. The PNGs contain black artwork on
transparent backgrounds, allowing macOS to tint them for either appearance.

- Source: [DiskBopTemplate.svg](../img/menu-bar/DiskBopTemplate.svg)
- Preview: [light and dark, including actual-size samples](../img/menu-bar/preview.png)
- Importable asset: `../img/menu-bar/DiskBopTemplate.imageset` (18px and 36px)
- Additional exports: 54px and a 440px transparent master preview
- Regenerate: `swift Scripts/make-menu-icon.swift` from the repository root

The template glyph was drawn directly as SVG; the full-color avatar below was
created with the built-in image generation tool.

## Generation prompt

```text
Use case: stylized-concept
Asset type: DiskBop macOS utility brand avatar, square master illustration.
Primary request: Create a sibling mascot to the supplied PasteBop avatar, replacing the clipboard with an unmistakable friendly hard disk drive (HDD).
Input image 1: STYLE AND FAMILY-IDENTITY REFERENCE ONLY. Match its premium soft 3D toy rendering, luminous pearlescent lavender/cyan/pink material, dark navy backdrop, large glossy dark quotation-mark-shaped eyes, tiny curved smile, small rounded arms and little feet.
Subject: One upright rounded rectangular HDD character, with a softly metallic pearl-white drive chassis and iridescent lavender rim. Its front has one large clearly visible circular silver-white disk platter with subtle concentric machining, a small central spindle detail low on the platter, and a recognizable minimal HDD actuator/read arm curving inward from the lower right. Put the expressive quotation-mark eyes and small smile in the platter face; preserve legibility and charm. Four small recessed chassis screws subtly communicate an HDD. No clipboard clip, paper, letters, text, logos, badges, charts, trash can, broom, or extra props.
Composition: Full-body mascot centered, front view with slight three-quarter depth like the reference, fills about 80% of a square canvas, all hands and feet inside frame, clean negative space around silhouette. Keep the HDD body elegant and the mechanical elements very simple; face must remain dominant, recognizable at small sizes.
Style/medium: High-end polished 3D illustration. White ceramic-like platter, glossy dark eyes with cyan catchlights, pastel iridescent edges, soft studio light, restrained bloom, soft contact shadow, warm friendly expression. Match the reference rather than making a generic robot.
Scene/backdrop: Flat near-black midnight navy like reference (#0e1223). No checkerboard. No text.
```
