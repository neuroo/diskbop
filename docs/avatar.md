[← DiskBop](../README.md)

# DiskBop artwork

DiskBop shares [PasteBop](https://github.com/neuroo/pastebop)’s quotation-mark
eyes and small smile. A silver platter and a curved read arm give the drive
its shape. The full illustration keeps its navy background, while the app
uses a transparent cutout and a separate Dock icon.

<table>
  <tr>
    <td align="center" width="50%">
      <a href="../img/diskbop-avatar-v1.png"><img src="../img/diskbop-avatar-v1.png" width="256" alt="DiskBop’s pearly hard drive mascot on navy"></a>
      <br><strong>Original illustration</strong>
    </td>
    <td align="center" width="50%">
      <a href="../App/AppIcon.iconset/icon_256x256.png"><img src="../App/AppIcon.iconset/icon_256x256.png" width="256" alt="DiskBop’s macOS app icon"></a>
      <br><strong>App icon</strong>
    </td>
  </tr>
</table>

## Menu bar

At 18 points, the glyph keeps the smile, platter and read arm. macOS tints
the template to match the menu bar. The preview shows the outline at its
actual size and enlarged.

[![DiskBop’s menu bar symbol on light and dark backgrounds](../img/menu-bar/preview.png)](../img/menu-bar/preview.png)

Open the [editable SVG](../img/menu-bar/DiskBopTemplate.svg) or the
[template image set](../img/menu-bar/DiskBopTemplate.imageset). To see the
artwork in context, open the [menu](../img/screenshots-v2/17-menu-weather-light.png)
and [About window](../img/screenshots-v2/05-about-dark.png).

## Rebuild the assets

Run both commands from the repository root on macOS after changing the
illustration or SVG.

```bash
swift Scripts/make-menu-icon.swift
swift Scripts/make-icons.swift
```

[The menu script](../Scripts/make-menu-icon.swift) renders 18 px and 36 px
templates, a 54 px export, a 440 px master and the preview above.
[The app script](../Scripts/make-icons.swift) prepares the transparent mascot
and menu glyph in the asset catalog, then builds the [app icon set](../App/AppIcon.iconset).
Check the smallest icon and both menu bar appearances before committing.
