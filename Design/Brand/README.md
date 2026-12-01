# Halo brand assets

The Halo mark is a gold ribbon that loops into a standing infinity sign and reads as an hourglass. It is an original vector redraw of the "Time's Up" logo: two teardrop chambers, an over/under crossing at a narrow waist, and broad champagne inner faces that show the ribbon curling. The name ties in twice. A halo of light passes through the neck of the hourglass (the soft streak on the front strand), and a halo ring is the product's motion signature for listening and processing.

![Contact sheet](preview-sheet.png)

## The mark at a glance

| Property | Value |
| --- | --- |
| Silhouette width : height | 0.649 (reference logo: 0.633) |
| Crossing angle | 50.8 degrees from vertical, front strand dead straight through the waist |
| Symmetry | Ribbon geometry is 180-degree and mirror symmetric; the inner faces are lit from the left, as in the reference |
| Construction | One analytic centerline fitted to the reference outline (4.9 px RMS on its 1024 px canvas), ends pressed slightly flatter; exact offsets; Skia path booleans |
| Vector hygiene | Plain paths and linear/radial gradients only. No filters, masks, clip paths, text or embedded images in any SVG, so CoreSVG, Icon Composer and browsers render them identically |

## Files

### `logo/`

| File | Use |
| --- | --- |
| `halo-mark.svg` | Primary full-color mark, transparent, 1024 x 1024 artboard (mark 800 tall). For dark and mid-tone surfaces. |
| `halo-mark-on-light.svg` | Full-color mark for white and light surfaces: deeper gold, faces about 15% darker, softer waist light. |
| `halo-mark-1024.png`, `halo-mark-on-light-1024.png` | 1024 px PNG renders of the two above, transparent. |
| `halo-mark-mono.svg` | Single color, black on transparent. It is the ribbon alone (no faces), so it reads as a loop, not a numeral. Recolor the one `fill` for engraving, emboss, one-color print or watermarks. |
| `halo-mark-small.svg`, `halo-mark-small-on-light.svg` | Optical small-size mark for 32 px and below: about 1.8x heavier monoline, flatter ends, wider over/under gap, simple two-stop gold. |
| `halo-lockup.svg` | Mark + HALO wordmark for light backgrounds (on-light mark, ink #1A1816). Wordmark is outlined, no font needed. |
| `halo-lockup-dark.svg` | Same lockup for dark backgrounds (full-color mark, ink #F2EFE9). |
| `halo-banner.png` | 1600 x 400 README / social banner, dark. The soft glow behind the ribbon is the only blurred glow in the system (marketing only). |

### `AppIcon/`

| File | Use |
| --- | --- |
| `Halo.icon/` | Icon Composer document for macOS 26 Liquid Glass (`icon.json` + `Assets/`). Ship this with Xcode 26. |
| `Halo.icon/Assets/*.svg` | The five layers as separate filter-free SVGs on the 1024 pt Icon Composer canvas: `ribbon-base`, `ribbon-light-face`, `ribbon-under-face`, `ribbon-shade`, `waist-highlight`. |
| `AppIcon.appiconset/` | Classic asset-catalog icon for older macOS (16 to 512 pt at 1x and 2x, Big Sur grid). |
| `previews/Halo-*.png` | Apple's own renders of `Halo.icon` (via `ictool`) in Default, Dark, ClearLight, ClearDark, TintedLight and TintedDark. |

### `MenuBar/`

| File | Use |
| --- | --- |
| `halo-menubar-18.svg`, `.pdf`, `.png`, `@2x.png` | The menu-bar template: 18 x 18 pt, black on transparent. The PDF is a vector 18 x 18 pt page. |
| `halo-menubar-16.*`, `halo-menubar-22.*` | Separate pixel-fitted masters for 16 pt and 22 pt (not scaled copies). |
| `halo-menubar-listening-18.*` | Listening state: the same mark inside a halo ring of matching stroke weight. |
| `HaloMenuBar.imageset/` | Drop-in Xcode image set (1x + 2x PNG, `template-rendering-intent: template`). |

### `Glyphs/`

Floating dictation bar glyphs, 22 x 22 pt SVG. Each state has a gold color version (for the dark glass bar) and a `-template` version (black with alpha; let the system tint it).

| State | Glyph |
| --- | --- |
| `halo-idle` | The mark. |
| `halo-listening` | The mark inside the halo ring: a dim full ring plus a bright sweep head (a still frame of the animation). |
| `halo-processing` | Light settling into the lower chamber (filled lower counter) plus a short spinner arc. |
| `halo-paused` | The hourglass laid on its side: sand stops and the mark becomes the infinity sign. Muted champagne. |

### `source/`

The generator that produced everything above (Python). See "Regenerating" at the end.

## Color

All values are sRGB hex. Gradient offsets run from the top of the mark (0) to the bottom (1).

### Ribbon gold, full color (`halo-mark.svg`, app icon fallback, banner)

Banded polished metal: bright bands at the widest point of each chamber, darker at the waist and at the ends.

| Offset | 0 | 0.10 | 0.24 | 0.36 | 0.50 | 0.64 | 0.77 | 0.90 | 1 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Color | #86591F | #B88A43 | #E6C886 | #C99D52 | #916830 | #C39850 | #E0C07E | #A97C3A | #714817 |

- Edge shading (horizontal, over the base): #4A2C0C at 50% opacity at the far left and 30% at the far right, clear by 14% in from each side.
- Light faces (radial, centered on each visible counter): #FFF8E6 at 0.50, #FCEDCB at 0.70, #EFD29A at 0.86, #D9B16C at 1.
- Under faces (vertical): #F2D79A, #E0BC76, #CDA35E.
- Cut-end shade on the under strand (warm bronze, never grey): #6B4212 at 55% opacity, #7A4D18 at 22% at 0.4, #8A5A1E at 0% at the end.
- Waist light (elongated radial along the front strand): #FFF8E6 at 92%, #FFF3D2 at 50% at 0.35, clear at 1.

### Ribbon gold, light surfaces (`halo-mark-on-light.svg`, light lockup)

| Offset | 0 | 0.10 | 0.24 | 0.36 | 0.50 | 0.64 | 0.77 | 0.90 | 1 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Color | #6E4616 | #A07335 | #CDA25A | #B28642 | #7C5627 | #AC823F | #C99E58 | #8F652E | #5C3A11 |

- Faces: #E4C793, #D9B87A, #CBA35F, #B48845. Under faces: #D9B672, #C69D58, #B08644. Waist light at 40% opacity.
- At 32 px on white, the 10th-percentile contrast of the mark's pixels is 1.79:1 (the full-color mark scores 1.15:1 there, which is why this variant exists). For 32 px and below, use `halo-mark-small-on-light.svg` (2.20:1).

### Icon Composer layers (simplified for Liquid Glass)

The system supplies the sheen, so each face has only 2 or 3 stops.

- Base: #DDB972, #BC8E46 at 0.45, #855920.
- Light faces: #FFF7E3 at 0.55, #DDB872. Under faces: #EDD093, #C9A05A.
- Shade: #6B4212 at 50%, #8A5A1E at 0%. Waist light: #FFF8E6 at 70%, clear.

### Two-stop gold (small marks, glyphs)

- On dark: #EDD198 to #B4863E.
- On light: #C99B50 to #83581F.
- Paused (muted champagne): #CDBB97 to #8F7A57.

### Neutrals

| Role | Color |
| --- | --- |
| App icon background, Default | #2C2722 (top) to #0D0B09 (bottom) |
| App icon background, Dark | #211D1A to #070606 |
| App icon fallback glow | #C99A45 at 16%, radial, behind the waist |
| Wordmark ink on light | #1A1816 |
| Wordmark ink on dark | #F2EFE9 |
| Banner ground | #0C0B0A to #16130F |

## Clear space and minimum size

- **Clear space:** keep at least X = 1/4 of the mark's height free on every side of the mark and of the lockup. The SVG lockups already include exactly this padding. Nothing (text, edges, other logos) enters it.
- **Lockup proportions:** the wordmark's cap height is 0.30 of the mark height, and the gap between mark and wordmark is 0.26 of the mark height. Wordmark baseline is centered on the mark's vertical center.
- **Minimum sizes:** full-color mark at 48 px (or pt) tall and up. Between 12 and 48 px use `halo-mark-small`. In the menu bar use the template images, never a scaled logo. The lockup needs a mark of at least 24 px tall.

## Usage

Do:

- Use `halo-mark.svg` on dark and mid-tone surfaces, and `halo-mark-on-light.svg` on white or light gray.
- Use the single-color mark when only one ink is available, and recolor it with any single solid color.
- Let the halo ring carry state (listening, processing). The mark itself stays still, except for the 90-degree turn into the paused state.

Don't:

- Rotate, skew, mirror, outline or re-proportion the mark, or swap which strand passes over (the strand from top-left to bottom-right is always in front).
- Add drop shadows, bevels or glows to the mark in product UI or in the icon source. Liquid Glass supplies depth; a glow is allowed only in marketing art such as the banner.
- Put the full-color mark on white (use the on-light version) or on busy photos.
- Recolor the gold ramps, or use gold for generic buttons. Gold means "Halo is live" plus brand.
- Set the wordmark in live text. Use the outlined SVG lockups.

## App icon

### macOS 26: `Halo.icon`

The Icon Composer canvas is the whole squircle (1024 pt); the system adds the Dock padding. The mark is 64% of the canvas height.

| Group (front to back) | Layers | Settings |
| --- | --- | --- |
| Waist light | `waist-highlight.svg` | glass off, blend `plus-lighter`, hidden in Tinted, no shadow, specular off |
| Ribbon | `ribbon-shade.svg`, `ribbon-light-face.svg`, `ribbon-under-face.svg`, `ribbon-base.svg` | lighting `combined`, specular on, neutral shadow 50%, translucency off. Glass is on for `ribbon-base` only, so the whole ribbon gets one Liquid Glass bevel and the faces read as paint on its surface (glass on every layer drew extra rims around each face). |

- Background fill: two-stop linear gradient (see Neutrals), with a deeper pair for the Dark appearance. The system renders it, so there is no 8-bit banding baked into the art.
- Clear and Tinted are derived by the system from the layers; the waist light is hidden in Tinted. All six appearances were rendered with Apple's `ictool` (`previews/`).
- No blur, glow or drop shadow is baked into any layer.

To use it in Xcode 26: drag `Halo.icon` into the project navigator (outside the asset catalog), add it to the app target, and set the target's App Icon to `Halo` (General > App Icons and Launch Screen).

Verified on this machine (Xcode 26.0.1, Icon Composer 1.0):

```sh
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
"$ICTOOL" Halo.icon --export-preview macOS Light 1024 1024 1 out.png      # also Dark, ClearLight, ClearDark, TintedLight, TintedDark
xcrun actool --compile out --platform macosx --minimum-deployment-target 26.0 \
  --app-icon Halo --output-partial-info-plist out/partial.plist Halo.icon   # writes Assets.car + Halo.icns
```

### Older macOS: `AppIcon.appiconset`

Big Sur grid: 1024 px canvas, 824 px body at 100 px, continuous corners (radius 185.4). The background gradient and glow are computed in floating point with 1 LSB triangular dither (no banding), and a soft contact shadow sits under the body and under the ribbon.

| Slot (px) | Rendition |
| --- | --- |
| 1024, 512, 256, 128 | Full detail: faces, under faces, cut-end shade, waist light, rim |
| 64 (32 pt @2x) | Faces and shade only, no waist light or under faces |
| 32 (16 pt @2x, 32 pt @1x), 16 | Optical small mark: about 1.8x heavier stroke (1.5 px at 16, 3 px at 32), 76% of the body, over/under gap of at least 1 px at 32 px, no glow or highlights |

Important finding: when a project contains both `Halo.icon` and an asset-catalog icon set with the same name, Xcode 26.0.1's `actool` renders the pre-26 icon from the `.icon` and ignores the icon set. With a macOS 13 deployment target, the compiled `.icns` was byte-identical with and without the icon set, and `Assets.car` held the same renditions; the icon set's PNGs were not compiled in. So with Xcode 26, `Halo.icon` alone covers both new and old macOS. Use `AppIcon.appiconset` only if you build with Xcode 16 or earlier, or if you want its hand-tuned 16 and 32 px renditions. In that case set the App Icon to `AppIcon` and leave `Halo.icon` out of the target.

## Menu bar

The template images are pixel-fitted: at 1x the top and bottom bars sit exactly on whole pixel rows (y = 1 to 3 and 15 to 17 on the 18 pt canvas), the diagonals are 1.75 pt, and the over/under gap is 1.35 pt so the crossing survives at 1x instead of blurring into an X. The 16 pt and 22 pt files are separate masters with their own fitting.

```swift
// SwiftUI
MenuBarExtra { ContentView() } label: { Image("HaloMenuBar") }   // HaloMenuBar.imageset renders as a template

// AppKit
let image = NSImage(named: "HaloMenuBar")!
image.isTemplate = true
statusItem.button?.image = image
```

## Floating bar glyphs and motion

Gold versions are tuned for the dark glass bar at 20 to 24 pt: heavier template geometry and a simple two-stop gradient, so they stay as crisp as SF Symbols beside them. The mark is 14 pt tall in every state, so states can cross-fade without the mark jumping. The halo ring has a 10.2 pt radius and a 1.5 pt stroke.

The ring is the motion signature:

- **Listening:** the ring fades in over 180 ms; the bright sweep head rotates clockwise, one turn per 1.6 s, while the track brightens with the input level (opacity 0.35 to 0.7).
- **Processing:** the spinner arc turns once per 0.9 s, and the lower chamber fills with light over the first 400 ms.
- **Meeting capture:** use the same arc as a progress ring (elapsed time or upload progress).
- **Paused:** the mark turns 90 degrees in 280 ms (ease in-out) into the infinity sign, and the ring fades out.
- **Idle:** static mark, no ring.
- Respect Reduce Motion: drop rotation and use opacity changes only.

## Typography in the logo

The wordmark is HALO in **Archivo** (Omnibus-Type, SIL Open Font License 1.1), width axis 125 (Expanded), weight 440, tracking +0.20 em, outlined to paths. Converting an OFL font to outlines for a logo is permitted. The banner tagline is Archivo at width 100, weight 400.

## Regenerating

Everything is generated from `source/`. The geometry is parametric (`brand.py`: `MASTER`, `SMALL`; `make.py`: `TEMPLATES`, glyph and icon constants), so a change there re-flows every asset.

```sh
cd Design/Brand/source
HALO_FONT=/path/to/Archivo.ttf DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib \
uv run --with numpy --with skia-pathops --with pillow --with fonttools \
       --with uharfbuzz --with cairosvg python make.py            # or: make.py logo icon verify sheet
```

Requirements: `resvg` (Homebrew), cairo (Homebrew, PDF only), Xcode 26 (the `verify` step), and the Archivo variable font from Google Fonts for the wordmark. Set `HALO_SYS_ICONS` to a folder of Apple icon PNGs (Notes.png, VoiceMemos.png, Clock.png, Journal.png, Time_Machine.png) to include them in the sheet's Dock row; without it, the row shows Halo alone. Never commit a sheet built with `HALO_SYS_ICONS`: the repo is public and Apple's icons are not ours to redistribute.
