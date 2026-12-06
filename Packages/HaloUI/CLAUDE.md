# HaloUI

SwiftUI views and the Touchstone design system in code: generated tokens, the color and type types they use, and the two bundled brand fonts. The design source is [DESIGN.md](../../DESIGN.md) and [Design/System/tokens.json](../../Design/System/tokens.json); the repository guide is the root [CLAUDE.md](../../CLAUDE.md).

## Manifest

- `Package.swift`: swift-tools 6.2, platform macOS 26.0, product `HaloUI`, targets `HaloUI` and `HaloUITests`. Warnings are errors.
- No package dependencies. Resources: `Resources/Fonts`, `Resources/Brand` and `Resources/Glyphs` copied as is (`.copy`, `Bundle.module`). `Resources/Glyphs` holds the Reduce Motion stills.
- Linked by `Halo.app` only; the XPC services do not link it.

## Public types that exist today

| Type | File | Role |
|---|---|---|
| `HaloTokens` (`Color`, `Spacing`, `Radius`, `Layout`, `Onboarding`, `Motion`, `Typography`) | `Sources/HaloUI/Generated/Tokens.swift` | every token value, generated from `tokens.json`. `Onboarding`: `windowWidth` 760, `windowHeight` 520, `plateWidth` 280. `Motion` (seconds): `stamp`, `quick`, `land`, `drawOn`, `snap`, `turn`, `reduceMotionFade`, `liveAttack`, `liveRelease`. `Layout` adds `diagnosticsWindowWidth` 640, `diagnosticsWindowHeight` 560 and `settingsGuideWidth` 320 |
| `Face` | `Sources/HaloUI/Generated/Tokens.swift` | `archivo`, `martianMono`, `sfPro`, `newYork` |
| `ColorToken` | `Sources/HaloUI/ColorToken.swift` | light, dark and optional High Contrast sRGB values; `nsColor` and `color` resolve per appearance |
| `TypeStyle` | `Sources/HaloUI/TypeStyle.swift` | face, size, line height, weight or variation axes, tracking, text style |
| `HaloFonts` | `Sources/HaloUI/HaloFonts.swift` | `registerBundledFonts()`, `font(_:)`; sets the `wdth` and `wght` axes through Core Text |
| `View.haloTextStyle(_:)` | `Sources/HaloUI/HaloFonts.swift` | applies a type style's font, tracking and line height |
| `MainWindowView` | `Sources/HaloUI/MainWindowView.swift` | `NavigationSplitView` with Home, Meetings, Notes, and Dictations. The detail is the empty state or a top-leading list of title and timestamp in one scroll view, with `ground` under the sidebar and the toolbar. Minimum size from `HaloTokens.Layout.mainWindowWidthMin` and `mainWindowHeightMin`. No button on an empty section |
| `LibrarySection`, `LibrarySnapshot`, `LibraryItem`, `LibraryListRow`, `LibraryViewState` | `Sources/HaloUI/LibraryViewState.swift` | the library window's values, with no store. Home is empty only when all three lists are empty. Each other section is empty on its own list. Rows are newest first |
| `EmptyStateView` | `Sources/HaloUI/EmptyStateView.swift` | top-leading empty detail in a scroll view: Archivo title, one SF Pro sentence, `ground` under the sidebar and the toolbar. Defaults are the Home copy. No button |
| `HaloBrand` | `Sources/HaloUI/HaloBrand.swift` | `glossyMark` and `largeMark(dark:)` load the thick hourglass (`halo-mark-thick.svg`, `halo-mark-thick-on-light.svg`) for marks at 24 pt or larger. `smallMark(dark:)` stays the optical small master for the 14 pt hallmark |
| `HallmarkView` | `Sources/HaloUI/HallmarkView.swift` | the provenance hallmark: 20 pt cartouche, small mark, text in Martian Mono `goldInk`, place first; lands with the stamp (a fade under Reduce Motion); `compact: true` drops the mark and condenses the face for the plate's ledger; reads as its text |
| `LevelMeterView` | `Sources/HaloUI/LevelMeterView.swift` | `init(level:listening:)`: 40 ticks from -60 to 0 dBFS, lit `goldInk` while listening and `ink` otherwise (the Dictation settings meter is not listening), 1 s peak hold, Martian Mono scale labels; accessibility value is the level rounded to 5 dB ("Below -60 dB" under the floor), updated at most twice a second |
| `HaloButtonStyle` | `Sources/HaloUI/HaloButtonStyle.swift` | `primary` (graphite), `secondary` (surface with `border`), `plain`; three sizes; labels never truncate; focus is the system ring |
| `HealthStatus`, `StatusGlyph` | `Sources/HaloUI/StatusGlyph.swift` | `ready` (success), `attention` (warning), `problem` (error), `info`, `pending` (ink-3); never gold |
| `OnboardingView`, `PlateView` | `Sources/HaloUI/Onboarding/` | the 760 by 520 onboarding content: the plate (Lydite in both appearances, inset 12 pt from the leading and bottom edges and 12 pt below the 28 pt titlebar, xl radius, fixed-seed grain, the glossy mark that turns once on first run, the step index with done, skipped and upcoming looks, the model ledger with one Download Models control after Download Later) and the column (one full-column `ScrollView` painting `ground` under the safe areas, the actions row pinned with `safeAreaInset`); the step bodies are in `Onboarding/Steps/` (permission, microphone, Try it, complete) |
| `OnboardingViewState`, `OnboardingActions` | `Sources/HaloUI/Onboarding/OnboardingViewState.swift` | the value state every onboarding view reads, and the action closures. With `OnboardingStep` (`welcome`, `microphone`, `typing`, `hotkey`, `tryIt`, `anywhere`, `complete`), `PermissionPhase` (`valueText`: "Not allowed yet", "Waiting for macOS", "Allowed", "Chosen apps only", "Not allowed", "Not detected yet"), `MicrophonePhase`, `GlobeKey`, `WaitReason` (the D10 waiting lines), `TryPhase` (`hallmark(engine:seconds:)`, `fallbackCaption(engine:)`, `timerText`), `LedgerRow`, `CompletionRow`, `LanguageOption` and `OnboardingButton` (the D13 titles) |
| `SettingsGuideView` | `Sources/HaloUI/Onboarding/SettingsGuideView.swift` | the Settings guide content: title, the numbered written path, the closing "If Settings shows another page, close any open sheet." line, "Waiting for macOS" or "Allowed" with Back to Halo, and Close; the App's `NSPanel` draws the shadow |
| `DiagnosticsView`, `DiagnosticsViewState`, `DiagnosticsActions` | `Sources/HaloUI/Diagnostics/` | sections of rows (name, glyph and words, a ready model's `hallmark`, consequence, at most one `Fix`), one scroll view painting `ground` under the safe areas, and a pinned footer with "Checked at" in Martian Mono and Copy Report |
| `ModelsSettingsView`, `PrivacySettingsView`, `AdvancedSettingsView`, `AboutSettingsView`, `BrowserButton` | `Sources/HaloUI/Settings/` | the Settings panes for installed speech and cleanup models, permissions, diagnostics and About. Not-yet-downloaded models are checkbox rows with one download button under the list. `BrowserButton` carries an arrow and the hint "Opens in your browser". Gold in these panes is only a SHA-256 hallmark |
| `ModelDownloadCopy` | `Sources/HaloUI/ModelDownloadCopy.swift` | the checklist button titles ("Download 2 models (1.1 GB)", "Download 1 model (632.2 MB)", "Select a model") and the line "Recommended for this Mac." |
| `LegalDocument`, `LegalDocumentView` | `Sources/HaloUI/Legal/` | the bundled Privacy Policy and Terms. A link to the other document stays in Halo. An http or https link is marked with an arrow |
| `FloatingBarView`, `FloatingBarModel`, `FloatingBarReducer`, `FloatingBarFrame`, `FloatingBarKind`, `FloatingBarNotice`, `FloatingBarMotion`, `HourglassPath`, `FloatingBarGlyph` | `Sources/HaloUI/FloatingBar/` | the dictation bar's value state and the thick-ribbon hourglass. Listening fill is `fillFraction` from -60 to 0 dBFS, drawn as the matte two-stop (`markLight` at the top, `markShadow` at the bottom). Writing waits `writingDelay` (150 ms) and holds that fill, then `showStreak`. Ready uses `lowerLobeFraction` and `readyTurn` (240 ms) with the fill mask left upright. Paused freezes `fill` and settles in `pausedSettle` (180 ms). Reduce Motion crossfades glyph stills from `Resources/Glyphs/` (copies of `Design/Brand/Glyphs`) over `reduceMotion` (120 ms) for listening, writing, ready and paused. `stoppedLevelDBFS` (-100) is capture's stopped floor and is not a sample. The view does not import `HaloPlatform` |
| `NotchGeometry`, `NotchScreenMetrics`, `IslandPath`, `IslandShape`, `BodyWidth`, `IslandBodyKind`, `IslandSpring`, `IslandMovement`, `KeyframeSampler`, `HotkeyKeyframePack`, `RiderFade`, `MeterFollower`, `IslandLayerTree`, `IslandRender`, `TimerFormat`, `LatencyFigure`, `MeterRibbon`, `ChamberFill`, `HoverGate`, `SurfaceSelector`, `HaloSurface`, `HaloSurfacePreference`, `SilencePause`, `IslandMachine`, `DialView`, `IslandNoticeView`, `IslandSettings`, `IslandEnergyPolicy` | `Sources/HaloUI/Island/` | v1 notch island: geometry, motion, meter, dictation states, dial, notices, contrast, energy and surface selection. Meeting presence, Strike read-back, extra controls and drag-in are not in these types |

Fonts: `Archivo[wdth,wght].ttf` and `MartianMono[wdth,wght].ttf` with `OFL-Archivo.txt` and `OFL-MartianMono.txt` (SIL OFL 1.1). Smoke check 8 verifies their SHA-256 in the built app. SF Pro and New York come from the system and are never bundled.

Tests (Swift Testing) in `Tests/HaloUITests/`: `ColorTokenTests`, `HaloFontsTests`, `HaloBrandTests` (the three marks load as SVG image reps), `FloatingBarTests` (ribbon shape, loudness fill, the 150 ms writing hold, the ready turn with an upright fill mask, the matte two-stop, the frozen pause, hide, placement and the glyph stills), `LibraryViewStateTests` (the four sections, empty copy, and list order, with no store), `OnboardingViewStateTests` with `DiagnosticsViewStateTests` (every D13 headline and primary title, the accessibility strings, and a sweep of states for TODO text, forbidden trust copy and em dashes), and island suites `NotchGeometryTests`, `IslandPathTests`, `BodyWidthTests`, `IslandMovementTests`, `IslandTokenTests`, `KeyframeSamplerTests`, `RiderFadeTests`, `IslandMaskProofTests`, `IslandSnapshotTests`, `MeterFollowerTests`, `MeterSnapshotTests`, `GhostContrastTests`, `ProcessingRibbonContrastTests`, `TimerFormatTests`, `LatencyFigureTests`, `ChamberFillTests`, `HoverGateTests`, `SurfaceSelectionTests`, `SilencePauseTests`, `IslandControllerTests`, `StrikeTests`, `RevealSnapshotTests`, `DialSnapshotTests`, `DialSwapTests`, `NoticeTests`, `ReduceMotionTests`, `ContrastSnapshotTests`, `AnnouncementTests`, `EnergyPolicyTests`, `IslandSettingsTests`, `FullScreenDetectionTests`, `HoverGovernorTests`. The main-window chrome tests live in `AppTests/MainWindowChromeTests.swift` (hosted by `Halo.app`, with `HaloUI` a build-only `link: false` dependency of the test target); its capture test needs an awake, unlocked GUI session and is skipped on CI and locally with `TEST_RUNNER_HALO_SKIP_CAPTURE_TESTS=1`.

## Rules

- `Sources/HaloUI/Generated/Tokens.swift` is generated by `Scripts/gen-design.py` (`make design`). Never edit it by hand; change `Design/System/tokens.json` and regenerate. `make lint` runs `gen-design.py --check` and fails if it is out of date. The same script writes the app's `AccentColor` asset.
- Lint guard 3 (`literalColors`): no literal colors (component initializers, `#colorLiteral`, six-digit hex) in `App` or `Packages/HaloUI/Sources`. Only `Generated/Tokens.swift` and `ColorToken.swift` are exempt; tests are not scanned. Use `HaloTokens.Color`.
- Gold (`goldInk`, `goldWash`, `markLight`, `markShadow`) means only "listening" or "provenance". Interaction and emphasis are graphite. No glow, shimmer or pulse.
- Views take value states and action closures, never live objects, so tests and snapshot fixtures build them from fixed values.
- Accessibility strings are state (add-permissions-onboarding D14): each step's `headline` (header trait), `stepIndexLabel` ("Step 2 of 4, Accessibility"), `primaryTitle` (the actions row's primary, Hold to Talk included), `secondaryButtons` titles, `permissionValue` and `announcement`, the ledger rows' `accessibilityValue` and `announcement`, and the Diagnostics rows' `accessibilityLabel` and `accessibilityValue` are computed properties that the views only read, and `HaloUITests` test them. The meter's value is `LevelMeterView.accessibilityValue(for:)`, which the meter itself applies at most twice a second. SwiftUI builds no accessibility tree without an assistive client, so there is no tree-walk test.
- Lint guard 7 (`brandCopies`, `Scripts/lint-guards.sh`, run by `make lint`): every file in `Resources/Brand/` is a byte copy of its `Design/Brand/logo/` source (`cmp`). Change the source, then copy it.
- Motion comes from `HaloTokens.Motion`; under Reduce Motion every transform becomes a `reduceMotionFade` opacity change and the mark does not turn.
- Lint guard 5 (`mlConfinement`): HaloUI never imports MLX or FluidAudio.
- Column views (fix-main-window-chrome D3): a detail or content column view owns one scroll view that fills the column (SwiftUI `ScrollView`, `List`, `Table`, or a TextKit 2 `NSTextView` in its `NSScrollView`), paints `ground` with `ignoresSafeAreaEdges: .all` so it runs under the floating sidebar and the toolbar, keeps text and controls inside the safe area with the DESIGN.md content inset, and never wraps another view's scroll view in a second one. In the main window, never hide a band with titlebar-separator, toolbar-style, toolbar-background or custom blur code.
- Review UI changes as whole windows with `make snapshots` (light and dark PNGs in `build/snapshots/`); register new windows in `App/WindowSnapshot.swift` with fixed content only, never user data. The target fails unless every window was key, so the PNGs show the active glass and graphite selection; a non-activating panel (the Settings guide) logs `key=panel` and is exempt.
- Never commit Apple icons or other third-party assets; the repository is public.

## Dictation controls

`DictationSettingsView` renders `DictationSettingsViewState` and sends actions to the app. The app injects the shortcut recorder builder so HaloUI can render the pane without importing KeyboardShortcuts. `GeneralSettingsView` uses `GeneralSettingsViewState` for the login item. `AlwaysOnSettingsView` picks the rolling Always-on audio window (1 hour to 7 days); transcripts stay. Size the Settings window with `HaloTokens.Layout.settingsWindowWidth` and `settingsWindowHeight`.

The microphone picker row serves Settings and onboarding. `AnywhereStepBody` displays the system-wide try-it step, and `AnywhereGuideView` supplies its nonactivating guide panel.

## Build and test

| Command | Use |
|---|---|
| `make design` | regenerate `Generated/Tokens.swift` and the accent color from `tokens.json` |
| `make test` | the full suite through `xcodebuild`, including `HaloUITests` |
| `make lint` | swift-format lint, token check, brand color check, source guards |
| `make smoke` | checks the bundled fonts and licenses in a built app (run on a plain `make build`) |

`swift test --package-path Packages/HaloUI` also works (the fonts load from `Bundle.module`); no Makefile target runs it.

## Planned

- (planned) The onboarding plate's ribbon draw-on, which reuses this hourglass. The floating bar and the v1 notch island exist. Meeting presence, Strike read-back, extra controls and drag-in are still open on `add-notch-island`.
- (planned) `ReadingStyle`, transcript, meeting detail, library view modes (Timeline, Calendar, Board, Graph) and Ask, as specified in DESIGN.md. The library list and its empty states exist. The onboarding views exist.
