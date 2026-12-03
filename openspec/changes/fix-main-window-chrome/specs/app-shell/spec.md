# Spec Delta: app-shell

## Purpose

Defines how Halo.app launches and presents itself on macOS: its activation policy, standard menus, menu bar item, main window, empty states, appearance handling, containment of service failures and the unified-logging identity shared by its processes.

## ADDED Requirements

### Requirement: Stock main window chrome
The main window SHALL use the stock macOS 26 chrome: the system toolbar with its default scroll-edge effect and the native floating Liquid Glass sidebar. The main window's construction and its detail views SHALL NOT draw a band, divider, blur or material in the window chrome, and SHALL NOT use titlebar-separator, toolbar-style or toolbar-background overrides to hide a band.

#### Scenario: No band-hiding overrides in the main window
- **WHEN** `App/MainWindowController.swift`, `Packages/HaloUI/Sources/HaloUI/MainWindowView.swift` and `Packages/HaloUI/Sources/HaloUI/EmptyStateView.swift` are searched for `titlebarSeparatorStyle`, `toolbarStyle` and `toolbarBackgroundVisibility`
- **THEN** none is found

### Requirement: Column ground under the floating sidebar and toolbar
In the main window, the column next to the floating sidebar SHALL paint its `ground` color under the sidebar to the window's leading edge, and every column that is not a floating glass column SHALL paint its `ground` under the toolbar to the window's top edge. There SHALL be no seam, band or hairline between the toolbar region and a column, or between the sidebar and the column beside it, in both the light (Limestone) and dark (Lydite) appearances.

#### Scenario: Column scroll views span the chrome
- **WHEN** the main window is created and laid out at its ideal size
- **THEN** the window has a toolbar and a full-size content view; some scroll view outside the sidebar starts at the window's leading edge and reaches the window's top and bottom edges; and every scroll view outside the sidebar that is not nested in another scroll view reaches the window's top edge

#### Scenario: No band under the toolbar
- **WHEN** the main window is captured in the light appearance and in the dark appearance
- **THEN** every sampled pixel matches the detail body within 6/255 per channel: each pixel of a column near the detail's trailing side from 6 pt below the window's top edge to 24 pt below the toolbar, and each pixel of a row 6 pt below the top edge from 2 pt past the sidebar's trailing edge to 40 pt before the window's trailing edge

#### Scenario: Sidebar corners sit on ground
- **WHEN** the main window is captured in either appearance
- **THEN** each pixel of a narrow block just right of the sidebar's top-right corner, above the toolbar title and from 4 pt above to 24 pt below the toolbar's bottom edge, matches the detail body within 6/255 per channel, and a snapshot viewed by eye shows ground around all four rounded corners of the floating sidebar, with no darker rectangle behind its top-right corner

#### Scenario: Body is the ground token
- **WHEN** the main window is captured in either appearance
- **THEN** the detail body pixel is within 2/255 per channel of the `ground` token for that appearance, in sRGB

### Requirement: Detail content inset and scrolling
The detail view SHALL own a scroll view that fills its column. Its text SHALL stay inside the safe area, top-leading, at the layout token `contentInset` (20 pt) from the sidebar's trailing edge and below the toolbar. A detail whose content fits the column SHALL NOT rubber-band.

#### Scenario: Text keeps its inset
- **WHEN** the main window shows the Home empty state
- **THEN** the headline starts 20 pt to the right of the sidebar's trailing edge and 20 pt below the toolbar, top-leading, not centered

#### Scenario: Short content does not bounce
- **WHEN** the user scrolls with a trackpad over the Home empty state, whose content fits in the column
- **THEN** the content does not move
