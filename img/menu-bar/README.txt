DiskBop menu bar icon
====================

Black artwork on genuine alpha transparency, designed for an 18-point menu bar
image. macOS supplies the tint through template rendering.

The simplified HDD outline, platter and read arm retain PasteBop's rounded
strokes, quotation-mark eyes and smile. Small mechanical details and limbs are
omitted for legibility.

Files
-----
  DiskBopTemplate.svg          Editable vector master, 22-unit viewBox.
  DiskBopTemplate.imageset     18px 1x and 36px 2x PNGs, template intent enabled.
  DiskBopTemplate@3x.png       54px export.
  DiskBopTemplate-master.png   440px transparent master preview.
  preview.png                 Light/dark previews with actual-size samples.

Regenerate from the repository root
----------------------------------
  swift Scripts/make-menu-icon.swift

The script uses macOS AppKit and has no external dependencies.

Use in an app
-------------
Copy DiskBopTemplate.imageset into the app's asset catalog. Its Contents.json
sets template-rendering-intent to template. In SwiftUI use:

  Image("DiskBopTemplate")
    .renderingMode(.template)

For NSStatusItem using a PNG directly, set NSImage.isTemplate = true and its
logical size to 18 by 18 points. Do not use the opaque light/dark preview file
as the menu icon.

The full-color avatar remains at ../diskbop-avatar-v1.png.
