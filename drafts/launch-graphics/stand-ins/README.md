# Stand-ins: temporary renders, not photographs

These two images are **drawings rendered by `../build_drafts.py`**. They aren't photographs. They
hold the place of the maintainer's own photographs until those are taken. Don't describe them as photos
anywhere, and don't post them.

| File | Stands in for |
|---|---|
| `nfc-sticker-key-render.png` (1600 × 1200) | A photograph of the maintainer's real NFC tag, the key |
| `printed-qr-blurred-render.png` (1600 × 1200) | A photograph of a printed QR key, out of focus so it can't be decoded |

The QR-like pattern is random modules with three finder squares. It encodes nothing, and it's blurred.

## Replacing them

1. Photograph the real tag, and a printed QR from a **throwaway key**, out of focus or at a steep
   angle so no frame can be decoded. Remake the key afterwards.
2. Save each photo at the same path and name, landscape, at least 1600 × 1200.
3. Remove the two `add('stand-ins', …)` lines in `build_drafts.py`, so a rebuild doesn't overwrite the photos.
4. In `x_frame`, frame 3: drop the "Rendered illustration, not a photograph." line and the
   "rendered stand-in" stamp.
5. Run `python3 drafts/launch-graphics/build_drafts.py --only x-thread`.

Used in: X thread frame 3, square and 9:16 (`../x-thread/*/frame-3.png`).
