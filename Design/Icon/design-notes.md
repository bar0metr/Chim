# Chim app icon: Vesper Bell

## Brief

Chim opens compiled HTML Help books offline. The icon has to sit in the macOS Dock next to first-party apps, carry the product's name and purpose without type, and survive rasterization at 16 and 32 px.

The icon uses a 1024 × 1024 transparent canvas with an 824 × 824 continuous-corner body inset 100 px and a baked soft shadow. Two optical variants of the same drawing cover every shipped slot.

## Three concepts

Editable sketches live in `concepts/` as SVG on the same canvas, palette logic and lighting rig.

| Sketch | Idea | Strengths | Weaknesses | Verdict |
| --- | --- | --- | --- | --- |
| `01-vesper-bell.svg` | Porcelain library bell on deep teal, gilded open-book inlay, gold clapper, chime arcs. | Turns the name into a shape. Contour and color read at 16 px. Calm, premium Dock presence that no stock help icon owns. | The book inlay needs optical enlargement at 16–32 px. A bell alone can suggest alerts. | **Chosen.** Refined with a larger inlay, a visible clapper, an ogee silhouette and a small-size variant. |
| `02-asking-leaf.svg` | Fanned sheets of paper carrying a satin bookmark that curls into a question mark. Navy, ivory, amber. | States reading and help at once. The bookmark-question fusion is ownable. | Joins the crowded "document with question mark" family. The ribbon looks rubbery at small sizes and carries most of the drawing. Compiled volume is weakly expressed. | Rejected. |
| `03-indexed-tome.svg` | Emerald clothbound tome with a gold-foil question mark, gilt page block, ribbon bookmark, warm charcoal ground. | Instant help-book meaning; the foil question mark survives at 16 px. | The safest, most familiar metaphor. It reads as the help-book genre before it reads as Chim. Spine bands, fillets, pages and ribbon compete at Dock size. | Rejected. |

I also rendered the three finalists at Dock scale beside system icons on a frosted shelf in `build/icon-lab/dock/mock3.png` (ignored working file). All three held their own. The bell gave the strongest recognizable silhouette with the least resemblance to existing apps, so it earned the refinement pass.

## Chosen direction: Vesper Bell

The concept puts the name to work. "Chim" rings like a chime, and a porcelain counter bell summons a librarian. The gilded open book on the bell's body names what the app is for: reading. The three chime arcs and the sparkle are the only decorative parts; they suggest sound without needing a single letter.

Refinements from the first sketch:

- Ogee bell silhouette: convex shoulder, concave waist, flared lip. It reads as a bell rather than a cone or lamp shade.
- The clapper bead hangs behind the near lip and protrudes below it. The lip highlight crosses in front, which makes the bead sit inside the mouth.
- The open-book inlay became a larger, sharper gilded plate with page-edge lights, lettering hints and a dark gutter.
- A cool rim bounce on the right flank ties the warm porcelain to the teal ground.
- Two sparkles, three chime arcs, one soft aura. Nothing else competes.

### Palette

| Role | Color |
| --- | --- |
| Tide (backdrop light) | `#1E6D79` |
| Deep (backdrop mid) | `#0D3F4C` |
| Night (backdrop base) | `#03151E` |
| Porcelain (bell highlight) | `#F4E3C5` |
| Gilt (book inlay, crown ring) | `#F2B454` |
| Clapper (warm accent) | `#E99E35` |

Two teal values carry the ground, three warm values carry the object. Gold appears only on metal parts and the bead, so the eye reads one light source and one material change.

### Geometry and lighting

- Body: SwiftUI `RoundedRectangle(cornerRadius: 185.4, style: .continuous)` path in an 824 × 824 box at (100, 100), sampled straight from the system shape. The surrounding canvas stays transparent; a y+18, 24 px-blur shadow gives the icon lift on light and dark surfaces.
- Light comes from the upper left. The porcelain gradient runs from `#FFFEF8` to `#A88465`, the right flank and lower lip carry warm shade, and there is no outline. Form comes from shading, rim light and a blurred specular streak.
- The bell is a single closed path. The mouth, lip highlight, inlay, speculars and rim bounce clip to it, so edges stay sharp at every raster size.
- A 0.9-frequency fractal-noise grain at 14% opacity sits over the body to keep the teal from looking like flat plastic.
- The 16 and 32 px slots render `ChimIcon-Small.svg`, an optical variant: crown ring radius 50 and stroke 34, collar 124 × 38, book inlay scaled 1.2, clapper radius 36, two heavier chime arcs, no sparkles, lighter grain. Slots from 64 px up render `ChimIcon.svg`.

### Slot mapping

| Slot | Pixels | Source |
| --- | --- | --- |
| 16 × 16 @ 1× | 16 | `ChimIcon-Small.svg` |
| 16 × 16 @ 2×, 32 × 32 @ 1× | 32 | `ChimIcon-Small.svg` |
| 32 × 32 @ 2× | 64 | `ChimIcon.svg` |
| 128 × 128 @ 1× | 128 | `ChimIcon.svg` |
| 128 × 128 @ 2×, 256 × 256 @ 1× | 256 | `ChimIcon.svg` |
| 256 × 256 @ 2×, 512 × 512 @ 1× | 512 | `ChimIcon.svg` |
| 512 × 512 @ 2× | 1024 | `ChimIcon.svg` |

## Files

- `ChimIcon.svg`: editable 1024 px master.
- `ChimIcon-Small.svg`: editable optical variant for 16 and 32 px.
- `ChimIcon-1024.png`: RGBA master export.
- `preview.png`: review board (hero, Dock shelf, native ladder, pixel enlargements).
- `concepts/`: the three original sketches.
- `scripts/build_assets.py`: rasterizes every slot and writes both `Contents.json` files.
- `scripts/make_preview.py`: composes `preview.png` from the shipped PNGs.
- `scripts/verify_assets.py`: validates sources, catalog JSON, dimensions, RGBA type, alpha, and body geometry.
- `macos/Chim/Resources/Assets.xcassets/AppIcon.appiconset/`: ten PNGs (16, 32, 64, 128, 256, 512, 1024 px) plus `Contents.json`.
- `macos/Chim/Resources/Assets.xcassets/Contents.json`: catalog root.

The catalog root carries no `AccentColor`; the app keeps the system accent.

## Rebuild and verify

Toolchain: `rsvg-convert` 2.58.5 (librsvg, Homebrew/MacPorts), Python 3 with Pillow, system fonts SF Pro and New York for the preview board only. No runtime dependency.

```sh
/opt/local/bin/python3 Design/Icon/scripts/build_assets.py
/opt/local/bin/python3 Design/Icon/scripts/verify_assets.py
```

`verify_assets.py` checks all of the following: the three sketches exist and parse, every SVG uses the 1024 viewBox, both JSON files parse, the ten canonical macOS slots exist with matching pixel sizes and RGBA PNG type, corners are fully transparent, centers are opaque, the 1024 opaque body is exactly (100, 100)–(924, 924), slots that share a pixel size are byte-identical, the master export matches `icon_512x512@2x.png`, and `preview.png` is 1800 × 1180. All artwork is original vector geometry; no stock icons, emoji, fonts or existing app icons appear in the icon itself.
