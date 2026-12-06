# durusalbadr.com logo and icons

Attached to the `durusalbadr` Domain (`logo`, `favicon_ico`, `favicon_png`,
`favicon_svg`, `apple_touch_icon`). Kept here as the source of record.

Active Storage stores SVG uploads as binary attachments, which browsers will
not use as an icon, so the page links `favicon.svg` through the app's
`/favicon.svg` endpoint (`FaviconsController`), which serves it as
`image/svg+xml` under a script-blocking CSP. `logo.svg` stays unattached: the
header uses `logo.png`.

- Wordmark «دروس البدر» and favicon «ب», set in Aref Ruqaa Bold (SIL OFL)
  and converted to outlines, so the SVGs need no font.
- Colours from the `durusalbadr` theme: tan `#cfab74` on aubergine `#2b1429`.
- `logo.png` is 3× the 48px header height; `favicon-192.png` serves every
  PNG icon size the layout links; `favicon.ico` holds 16, 32 and 48px.
