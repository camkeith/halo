# Halo brand assets

The Halo mark is the user's gold ribbon logo, redrawn as vector: a ribbon that loops into two teardrop chambers and reads as an hourglass, with an over/under crossing at a narrow waist and broad champagne inner faces that show the ribbon curling. Every asset here is generated from `source/` and conforms to the Touchstone design system (`DESIGN.md` and `Design/System/tokens.json` at the repo root). Where this file and the design system disagree, the design system wins.

The one rule the assets follow: **gold means Halo is listening, or proof of where words came from.** The mark is gold; nothing else in these files is.

![Contact sheet](preview-sheet.png)

## The mark at a glance

| Property | Value |
| --- | --- |
| Silhouette width : height | 0.649 (reference logo: 0.633) |
| Crossing angle | 50.8 degrees from vertical, front strand dead straight through the waist |
| Symmetry | Ribbon geometry is 180-degree and mirror symmetric; the inner faces are lit from the left, as in the reference |
| Construction | One analytic centerline fitted to the reference outline (4.9 px RMS on its 1024 px canvas), ends pressed slightly flatter; exact offsets; Skia path booleans |
| Never a numeral | The crossover break stays open in every rendition and at every size; it is what keeps the ribbon from reading as an 8 or an infinity sign. The mark is never laid on its side. |
| Vector hygiene | Plain paths and linear/radial gradients only (plus `opacity` on a few glyph paths). No filters, masks, clip paths, text or embedded images in any SVG, so CoreSVG, Icon Composer and browsers render them identically |

## One gold set, three renditions

Every gold pixel comes from `tokens.json` (`gold`, `logoRamp`, `brandConformance`). `source/lint_colors.py` enforces it (see Conformance).

| Rendition | Where | Colour |
| --- | --- | --- |
| Glossy | App icon, onboarding plate, website hero, README banner, the lockups (the thick mark); 64 px and larger only (rendered mark height; the app icon and the lockups are exempt) | Stops on the logo ramp (#2f1203 to #f0e7ca), each the ramp colour of the same OKLCH lightness, chroma 0.089 or less. Highlights stop at #f0e7ca. On dark grounds nothing is darker than #5f390d. |
| Matte | Everything in the app: the small master from 14 to 32 pt, the master silhouette from 33 to 63 pt; the thick small master on the website and in the floating-bar glyphs | Vertical two-stop, mark-light on top, mark-shadow at the bottom: light #9e763e to #5f390d, dark #e4c98c to #9e763e (High Contrast: light #815923 to #5f390d, dark #e4c98c to #cfb077) |
| Template | Menu bar, Tinted icon | One colour, supplied by the system (the files are black on transparent) |

## Files

### `logo/`

The thick hourglass is the master for large and lockup use: the app icon's ribbon, `Halo.icon`'s five layers composed as `icon.json` stacks them (ribbon-base, ribbon-under-face, ribbon-light-face, ribbon-shade, then waist-highlight; normal blend, full opacity), without the squircle ground. It has the same silhouette as `halo-mark.svg`; the icon's lighter `glass` skin keeps the whole ribbon and its champagne faces bright, so it reads as thick.

| File | Use |
| --- | --- |
| `halo-mark-thick.svg` | The thick master for dark grounds, transparent, 1024 x 1024 artboard (mark 800 tall): the icon's layers in the `glass` skin. Website hero, banner and the lockups. In the app, the dark mark at 24 pt or larger, including the onboarding plate and About. |
| `halo-mark-thick-on-light.svg` | The thick master for light grounds: the same layers in the `glass-onlight` skin (the `onlight` colours), so the faces keep their contrast on Limestone. In the app, the light mark at 24 pt or larger. |
| `halo-mark-thick-small.svg`, `halo-mark-thick-small-on-light.svg` | The thick optical small master for 14 to 32 px, in matte gold for dark and light grounds: the master silhouette (ribbon plus faces) with the over/under gap opened (`THICK_SMALL`, gap 36) so the break stays open by at least 1 px at 18 px. The website's hallmarks, meters and bar wells, and the `Glyphs/`. |
| `halo-mark.svg` | Glossy master for dark grounds, transparent, 1024 x 1024 artboard (mark 800 tall). App icon fallback. |
| `halo-mark-on-light.svg` | Glossy master for light grounds: deeper gold, faces about 15% darker, softer waist light. |
| `halo-mark-1024.png`, `halo-mark-on-light-1024.png` | 1024 px renders of the two above, transparent. |
| `halo-mark-mono.svg` | The master silhouette in one colour (black on transparent): the ribbon alone, no faces. In the app it is drawn with the matte fill from 33 to 63 pt; recolour the one `fill` for engraving, emboss or one-colour print. |
| `halo-mark-small.svg`, `halo-mark-small-on-light.svg` | Optical small master for 14 to 32 pt, in matte gold for dark and light grounds: a heavier ribbon (2.7 pt at the waist, 2.6 pt at the apexes when 18 pt tall), flatter ends, and a wider over/under gap so the break stays open by at least 1 px at 32 px. |
| `halo-lockup.svg` | Lockup for light grounds: the thick mark (`glass-onlight` layers) and the "Halo" wordmark in ink #141816. Outlined, no font needed. |
| `halo-lockup-dark.svg` | The same for dark grounds: the `glass` layers, ink #e6ebe8. |
| `halo-banner-dark.png`, `halo-banner-light.png` | The README's banner, 830 x 364 points at 2x, with rounded, transparent corners: the thick mark, the headline, a dictated sentence, and Ask over the people map. No glow. |
| `halo-banner-phone-dark.png`, `halo-banner-phone-light.png` | The same parts at 360 x 624 points, for pages up to 600 px wide, where the wide one's words would be too small. |
| `halo-social-dark.png` | GitHub's social preview, 1280 x 640 px. The owner uploads it in the repository settings. |

### `AppIcon/`

| File | Use |
| --- | --- |
| `Halo.icon/` | Icon Composer document for macOS 26 Liquid Glass (`icon.json` + `Assets/`). Ship this with Xcode 26. |
| `Halo.icon/Assets/*.svg` | The five layers as separate filter-free SVGs on the 1024 pt canvas, in the glossy rendition: `ribbon-base`, `ribbon-light-face`, `ribbon-under-face`, `ribbon-shade`, `waist-highlight`. |
| `AppIcon.appiconset/` | Classic asset-catalog icon for older macOS (16 to 512 pt at 1x and 2x, Big Sur grid). |
| `previews/Halo-*.png` | Apple's own renders of `Halo.icon` (via `ictool`): Default, Dark, ClearLight, ClearDark, TintedLight, TintedDark. |

### `MenuBar/`

| File | Use |
| --- | --- |
| `halo-menubar-18.svg`, `.pdf`, `.png`, `@2x.png` | The menu bar template: 18 x 18 pt, black on transparent. The PDF is a vector 18 x 18 pt page. |
| `halo-menubar-16.*`, `halo-menubar-22.*` | Separate pixel-fitted masters for 16 pt and 22 pt (not scaled copies). |
| `halo-menubar-listening-18.*` | Capturing (dictating or recording): the same 18 pt mark, untouched, plus a 3 pt capture dot in the upper-right corner, at least 0.9 pt clear of the ribbon. Monochrome like the rest of the template; never gold. |
| `HaloMenuBar.imageset/` | Drop-in Xcode image set (1x + 2x PNG, `template-rendering-intent: template`). |

### `Glyphs/`

The floating bar's mark, one file per state and appearance. Each is a 28 x 28 pt canvas: the bar's opaque well (`floatingBar.wellSize`). The app draws the well itself (sunken, radius 8) and places the glyph on it; the mark inside is the thick small master, 18 pt tall (`floatingBar.markSize`).

| State | Files | Glyph |
| --- | --- | --- |
| Idle | `halo-idle.svg` (dark), `-on-light.svg`, `-template.svg` | The mark, static, in ink-3 (#8c928f dark, #5b625f light). Never gold, never animates. |
| Listening | `halo-listening.svg`, `-on-light.svg`, `-template.svg` | The ribbon is the meter. The undrawn ribbon shows at 25 percent; the drawn part is full matte gold. Each lobe is revealed from the waist outward with a horizontal cut, as the website's meter draws it. The file is a still frame (upper 72 percent, lower 42 percent). |
| Processing | `halo-processing.svg`, `-on-light.svg`, `-template.svg` | The mark, static, in matte gold; gold (mark-light at 90 percent) settles in the lower chamber, drawn behind the ribbon. Still frame at 45 percent. |
| Paused | `halo-paused.svg`, `-on-light.svg`, `-template.svg` | The mark, static, in ink-3, plus a pause badge: a 7.5 pt ink-2 disc (#acb3af dark, #474d4a light) with the bars knocked out, in the well's bottom-right corner, 1.5 pt clear of the ribbon. The mark never turns on its side. |
| Live mark | `halo-live.json` | The geometry of the animated mark (DESIGN.md "Live mark", add-website D42) on the same 28 pt canvas: the ribbon outline, the two strands' centerlines (front: top apex, crossing, bottom apex; back: bottom apex, crossing, top apex; each `halfLength` long, together one loop), a clip for each strand's streak (the ribbon minus the other strand, so the streak passes over the crossing on the front strand and under it on the back one), the streak's stroke width (3.6 pt: the ribbon and its faces, never the far side of a lobe) and the pause badge. The website draws its bar and island from it; `add-floating-bar` builds its Core Animation layers from the same numbers. |

### `source/`

The generator (Python) and the conformance lint. See Regenerating and Conformance.

| File | Role |
| --- | --- |
| `make.py` | Builds every asset; steps `logo thick icon menubar glyphs lockup banner verify sheet` (`glyphs` also writes `Glyphs/halo-live.json`) |
| `brand.py` | Geometry presets (`MASTER`, `SMALL`, `THICK_SMALL`), the glossy skins (`SKINS`, including `glass` and `glass-onlight` for the thick mark), the matte pairs (`SIMPLE`), neutral tokens, the meter (`lobes`) and settle geometry for the glyphs, SVG writers |
| `banner.py` | The launch artwork: README banners and social preview, drawn from shared parts; the `banner` step fails when a panel overflows |
| `geom.py`, `template.py` | The fitted centerline, ribbon construction and the pixel-fitted menu bar masters |
| `wordmark.py` | Outlines Archivo with HarfBuzz shaping, and reports ink bounds |
| `lint_colors.py` | The `brandConformance` lint (Python standard library only) |

## Colour

All values are sRGB hex. Gradient offsets run from the top of the mark (0) to the bottom (1). The glossy skins are the original builder skins with every colour replaced as `tokens.json` `brandConformance.skinColours` specifies.

### Glossy on dark grounds (`halo-mark.svg`, app icon fallback, banner)

Banded polished metal: bright bands at the widest point of each chamber, darker at the waist and at the ends.

| Offset | 0 | 0.10 | 0.24 | 0.36 | 0.50 | 0.64 | 0.77 | 0.90 | 1 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Colour | #835b25 | #b28c53 | #e4c98c | #c29f66 | #906832 | #bd9a61 | #ddc185 | #a57e45 | #704918 |

- Edge shading (horizontal, over the base): #5f390d at 50% opacity at the far left and 30% at the far right, clear by 14% in from each side.
- Light faces (radial, centred on each visible counter): #f0e7ca to 0.70, #e8d4a3 at 0.86, #d2b37a at 1.
- Under faces (vertical): #ead9ac, #dabe82, #c7a56c.
- Cut-end shade on the under strand: #6a4314 at 55%, #774f1c at 22% at 0.4, #855d27 at 0%.
- Waist light (elongated radial along the front strand): #f0e7ca at 92%, 50% at 0.35, clear at 1. Never brighter than #f0e7ca.

### Glossy on light grounds (`halo-mark-on-light.svg`)

| Offset | 0 | 0.10 | 0.24 | 0.36 | 0.50 | 0.64 | 0.77 | 0.90 | 1 |
| --- | --- | --- | --- | --- | --- | --- | --- | --- | --- |
| Colour | #6d4617 | #9d753d | #c6a46b | #ae874f | #7d5621 | #a9834a | #c3a067 | #8e662f | #5e390d |

- Edge #422106 (55% left, 35% right). Faces: #e3c88b, #d6b97e, #c6a56c, #b08a51. Under faces: #d5b77d, #c19e65, #ad874e. Shade as on dark. Waist light #f0e7ca at 40%.

### Icon Composer layers (glossy, simplified for Liquid Glass)

The system supplies the sheen, so each face has two or three stops.

- Base: #d8ba80, #b69057 at 0.45, #825a24.
- Light faces: #f0e7ca to 0.55, #d7ba7f. Under faces: #e7d19e, #c4a269.
- Shade: #6a4314 at 50%, #855d27 at 0%. Waist light: #f0e7ca at 70%, clear.

### Neutrals (all design-system tokens)

| Role | Colour |
| --- | --- |
| App icon ground, Default | Lydite #202522 (top) to #101412 (bottom), fine stone grain at 3% in the fallback PNGs |
| App icon ground, Dark | #0b0e0d, solid |
| Wordmark ink | #141816 on light, #e6ebe8 on dark |
| Banners and social preview | `color.*` tokens for the appearance, read from `tokens.json` by `banner.py`; gold only on the mark, the citations and the hallmark |
| Idle and paused glyphs | ink-3 #5b625f / #8c928f; badge ink-2 #474d4a / #acb3af |

## Lockup, clear space and minimum sizes

- **Lockup.** "Halo" in Archivo wdth 112, wght 520, tracking -1%, title case, outlined. Mark height = 1.6 x the wordmark's cap height (Archivo's cap height is 0.686 em). The gap from the ribbon's edge to the H's ink is 0.6 cap height. The cap height is centred on the mark. The mark is the thick hourglass (the icon's layers).
- **Clear space:** the ribbon's waist width on every side. The lockup SVGs include exactly this padding.
- **Smallest lockup:** use a 29 px wordmark: 97 px of ink, 101 px with clear space. Below 96 px total width, use the mark alone.
- **Mark sizes:** never below 14 pt, anywhere. Small master 14 to 32 pt, master silhouette 33 to 63 pt (both matte), glossy from 64 px (rendered mark height; the app icon and the thick lockups are exempt) and only on the icon, the onboarding plate, the site hero, the lockups and this README's banner. Menu bar: the template images at 16, 18 or 22 pt, never a scaled logo. Keep 8 pt (or a label) between the mark and any digits.

## Usage

Do:

- Use the glossy masters only where the design system allows glossy; use matte everywhere in the app.
- Use the single-colour master when only one ink is available.
- Let the ribbon itself carry state: it fills from the bottom with your voice, a gold streak loops the dark hourglass while Halo writes, and a badge (not a rotation, not opacity alone) marks pause.

Don't:

- Rotate, skew, mirror, outline or re-proportion the mark, swap which strand passes over (the strand from top-left to bottom-right is always in front), or close the crossover break.
- Add glows, blurred halos, spotlight gradients, drop shadows without offset, bevels or rings to the mark, in the product or in marketing art.
- Put a glossy mark below 64 px, or the light-ground master on a dark ground (or the reverse).
- Use any gold outside the one gold set, or gold for buttons, selection, links, rules or decoration.
- Set the wordmark in live text where the font cannot load (GitHub); use the outlined lockups.

## App icon

### macOS 26: `Halo.icon`

The Icon Composer canvas is the whole squircle (1024 pt); the system adds the Dock padding. The mark is 64% of the canvas height.

| Group (front to back) | Layers | Settings |
| --- | --- | --- |
| Waist light | `waist-highlight.svg` | glass off, normal blend (so the highlight cannot pass #f0e7ca), hidden in the Mono (Clear and Tinted) appearance, no shadow, specular off |
| Ribbon | `ribbon-shade.svg`, `ribbon-light-face.svg`, `ribbon-under-face.svg`, `ribbon-base.svg` | lighting `combined`, specular on, neutral shadow 50%, translucency off. Glass is on for `ribbon-base` only, so the whole ribbon gets one Liquid Glass bevel and the faces read as paint on its surface. |

- Ground: `fill-specializations` with a linear gradient #202522 to #101412 for Default and a solid #0b0e0d for Dark. The system renders it, so no banding is baked in.
- Clear and Tinted are derived by the system from the layers (Icon Composer's Mono appearance). The ribbon survives as a one-colour silhouette with the break open; see `previews/`.
- No blur, glow or drop shadow is baked into any layer.

Three parts of the design system's icon spec are not expressed in `Halo.icon`:

- **Back loop and front loop as separate layers.** Tried with both arrangements (strands split, and the over strand on top of the whole ribbon). The two strands are one continuous ribbon at both apexes, so either split draws a visible Liquid Glass seam across the top and bottom of the mark. The single ribbon group renders clean.
- **Clear with a light gold tint.** A gold fill specialization for the Mono appearance is accepted by Icon Composer, but `ictool` renders Clear desaturated (the ribbon stays white glass), so the tint cannot be authored. Clear is the system's glass rendition of the ribbon.
- The 3% stone grain is in the fallback PNGs; the `.icon` ground is a pure gradient (a grain layer would be a large noise bitmap that is invisible at Dock sizes).

To use it in Xcode 26: drag `Halo.icon` into the project navigator (outside the asset catalog), add it to the app target, and set the target's App Icon to `Halo` (General > App Icons and Launch Screen).

Verified on this machine (Xcode 26.0.1, Icon Composer 1.0):

```sh
ICTOOL="/Applications/Xcode.app/Contents/Applications/Icon Composer.app/Contents/Executables/ictool"
"$ICTOOL" "$PWD/Halo.icon" --export-preview macOS Light 1024 1024 1 out.png   # also Dark, ClearLight, ClearDark, TintedLight, TintedDark
xcrun actool --compile out --platform macosx --minimum-deployment-target 26.0 \
  --app-icon Halo --output-partial-info-plist out/partial.plist "$PWD/Halo.icon"   # writes Assets.car + Halo.icns
```

Pass `actool` an absolute path to `Halo.icon`. With a relative path it reports "Icon export exited with status 255" in its output plist, writes nothing, and still exits 0, so check that `Assets.car` exists (the `verify` step does).

### Older macOS: `AppIcon.appiconset`

Big Sur grid: 1024 px canvas, 824 px body at 100 px, continuous corners (radius 185.4). The Lydite gradient and the stone grain (from 128 px up) are computed in floating point with 1 LSB triangular dither (no banding). A soft black shadow sits under the body from 64 px up and under the ribbon from 128 px up; both are offset downward, never a glow.

| Slot (px) | Rendition |
| --- | --- |
| 1024, 512, 256, 128 | Glossy, full detail: faces, under faces, cut-end shade, waist light, rim |
| 64 (32 pt @2x) | Glossy, faces and shade only, no waist light or under faces |
| 32 (16 pt @2x, 32 pt @1x), 16 | Matte small master (#e4c98c to #9e763e) at 76% of the body |

Finding from the original brand step (Xcode 26.0.1): when a project contains both `Halo.icon` and an asset-catalog icon set with the same name, `actool` renders the pre-26 icon from the `.icon` and ignores the icon set, so with Xcode 26 `Halo.icon` alone covers both new and old macOS. Use `AppIcon.appiconset` only if you build with Xcode 16 or earlier, or want its hand-tuned 16 and 32 px renditions; in that case set the App Icon to `AppIcon` and leave `Halo.icon` out of the target.

## Menu bar

The template images are pixel-fitted: at 1x the top and bottom bars sit exactly on whole pixel rows (y = 1 to 3 and 15 to 17 on the 18 pt canvas), the diagonals are 1.75 pt, and the over/under gap is 1.35 pt so the crossing survives at 1x instead of blurring into an X. The 16 pt and 22 pt files are separate masters with their own fitting. While Halo captures, swap in `halo-menubar-listening-18` (the same mark plus the capture dot).

```swift
// SwiftUI
MenuBarExtra { ContentView() } label: { Image("HaloMenuBar") }   // HaloMenuBar.imageset renders as a template

// AppKit
let image = NSImage(named: "HaloMenuBar")!
image.isTemplate = true
statusItem.button?.image = image
```

## Floating bar glyphs and motion

The glyph files are still frames and design references. The state is carried by motion, not by the word (DESIGN.md, "Live mark", add-website D42); in the app the live mark is drawn by Core Animation from `Glyphs/halo-live.json`:

- **Listening:** the hourglass fills from the bottom like a level gauge, its height the smoothed input level (15 ms attack, 120 ms release): a shaped `CAShapeLayer` mask rising from the ribbon's bottom under a liquid top edge that laps only while the level changes (`update-live-mark-surface`), driven by a `CADisplayLink` that stops when the bar is hidden. Quiet speech fills the lower lobe; loud speech rises through the waist. The undrawn ribbon shows at 25 percent. No rings, sweeps or waveform bars.
- **Writing (processing):** appears only after 150 ms. The level drains to the waist and the hourglass goes dark while one gold streak with a tapered tail loops the figure-eight (one loop per 1.4 s, linear) until the text is ready: a dashed centerline `CAShapeLayer` per strand, masked by that strand's clip, animating `lineDashPhase`. No glow, shimmer or pulse.
- **Ready:** the lower lobe fills with gold and the mark makes one half turn (240 ms) as the text lands; the bar then collapses in 180 ms.
- **Paused:** the level freezes and settles to ink-3 over 180 ms while the pause badge slides on; then nothing moves.
- **Warming up:** the ribbon draws on determinately from the waist as the model loads.
- **Idle:** static ink-3 mark, off by default, never animates.
- **Reduce Motion:** no streak and no turn; transforms become 120 ms opacity changes; the live level still steps without easing; Writing is the static processing still plus "Writing". The 28 pt glyph stills fit only the bar's well, so a live mark at any other size (the onboarding plate's 75 pt ribbon, `onboarding-live-mark`) shows the live ribbon per state instead: the level fill steps without easing while listening, Writing is the full matte gold ribbon with no streak, Ready is the lower lobe gold over the ghost with no turn, and Failed and Paused are the ink-3 ribbon. Ready keeps the lower lobe rather than the processing still because the plate holds the result (the bar collapses within 180 ms of ready) and "gold settles into the lower chamber" is the authored end frame; the processing still's separate chamber is a small-master still-frame detail the live ribbon does not draw (design.md D10).

The Notch island (`add-notch-island`) reuses the same 18 pt small master (`halo-mark-small.svg`, `brand.py` `SMALL`) but diverges from `brand.py` `meter()` and from this bar path on purpose until the owner unifies them: each lobe draws waist-outward on both strands at once; the ghost is 45 percent (bar well 25 percent); the processing ribbon is mark-light 60 percent / mark-shadow 72 percent (bar is full gold); the chamber is solid (bar processing uses a 90 percent fill under a full ribbon).

## Typography in the logo

The wordmark is "Halo" in **Archivo** (Omnibus-Type, SIL Open Font License 1.1, no Reserved Font Name): width 112, weight 520, tracking -1%, title case, outlined to paths. Converting an OFL font to outlines for a logo is permitted. The banners set the headline in Archivo at width 112, weight 560; their interface parts use SF Pro, New York and Martian Mono as the app does (SF Pro and New York are read from macOS).

## Conformance

```sh
python3 Design/Brand/source/lint_colors.py        # from the repo root; exits 1 on any failure
```

Standard library only, so it runs in CI as is. It reads `Design/System/tokens.json` and checks every SVG under `Design/Brand` plus `Halo.icon/icon.json`:

- Every colour is a token value (`color.*`, `gold.*`, `logoRamp`, `appIcon`), black for templates, or a ramp interpolation: OKLCH chroma 0.090 or less, no lighter than #f0e7ca, and on the logo ramp (within 0.004 OKLab of the polyline through its stops, about twice 8-bit rounding; every `brandConformance.skinColours` value is within 0.0015).
- In files drawn for dark grounds, no gold is darker than #5f390d (glossy) or #9e763e (matte).
- Colours written in any other form (named, `rgb()`, a non-sRGB colour space) fail.

Current result: 32 of 32 SVGs and the icon document pass.

## Regenerating

Everything is generated from `source/`. The geometry is parametric (`brand.py`: `MASTER`, `SMALL`; `make.py`: `TEMPLATES`, glyph and icon constants), so a change there re-flows every asset.

```sh
cd Design/Brand/source
HALO_FONT=/path/to/Archivo.ttf DYLD_FALLBACK_LIBRARY_PATH=/opt/homebrew/lib \
uv run --python /usr/bin/python3 --with numpy --with skia-pathops --with pillow --with fonttools \
       --with uharfbuzz --with cairosvg python -I make.py         # or: make.py thick lockup banner glyphs sheet
python3 lint_colors.py
```

Requirements: `resvg` (Homebrew), cairo (Homebrew, PDF only), Xcode 26 (the `verify` step), and the Archivo variable font (`Archivo[wdth,wght].ttf`, Google Fonts) for the wordmark (`Packages/HaloUI/Sources/HaloUI/Resources/Fonts/` holds a copy). Each run rewrites `halo-menubar-18.pdf` with a new creation date even when the drawing is unchanged; keep the committed file unless the 18 pt geometry changed.

Set `HALO_SYS_ICONS` to a folder of Apple icon PNGs (Notes.png, VoiceMemos.png, Clock.png, Journal.png, Time_Machine.png) to include them in the sheet's Dock row; without it, the row shows Halo alone. Never commit a sheet built with `HALO_SYS_ICONS`: the repo is public and Apple's icons are not ours to redistribute.
