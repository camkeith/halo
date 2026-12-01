# Spec Delta: app-shell

## Purpose

Defines how Halo.app launches and presents itself on macOS: its activation policy, standard menus, menu bar item, main window, empty states, appearance handling, containment of service failures and the unified-logging identity shared by its processes.

## ADDED Requirements

### Requirement: Regular app lifecycle
Halo SHALL launch as a regular foreground macOS app (Dock icon, app menu, Command-Tab entry) on macOS 26.0 or later on Apple silicon. Closing the last window SHALL NOT quit the app; the process and its menu bar item SHALL keep running until the user quits.

#### Scenario: Launch shows a regular app
- **WHEN** the user opens Halo.app
- **THEN** Halo appears in the Dock and in Command-Tab with the Halo app icon, and its app menu contains "About Halo", "Hide Halo" and "Quit Halo" (Command-Q)

#### Scenario: Closing the window keeps Halo running
- **WHEN** the user closes the main window
- **THEN** the Halo process keeps running and the menu bar item stays visible

#### Scenario: Reopen from the Dock
- **WHEN** no Halo window is open and the user clicks Halo's Dock icon
- **THEN** the main window is shown and brought to the front

#### Scenario: Quit
- **WHEN** the user chooses "Quit Halo" or presses Command-Q
- **THEN** the app process exits

### Requirement: Standard menus
Halo's main menu SHALL include the standard Edit menu (Undo, Redo, Cut, Copy, Paste and Select All with their standard shortcuts), acting on whatever control has keyboard focus, and a View menu that shows or hides the main window's sidebar and enters full screen.

#### Scenario: Edit menu commands
- **WHEN** the user opens the Edit menu
- **THEN** it lists Undo (Command-Z), Redo (Shift-Command-Z), Cut (Command-X), Copy (Command-C), Paste (Command-V) and Select All (Command-A), each exactly once

#### Scenario: Toggle the sidebar from the View menu
- **WHEN** the main window is frontmost and the user chooses the View menu's sidebar command twice
- **THEN** the sidebar hides after the first choice and is shown again after the second

#### Scenario: Full screen from the View menu
- **WHEN** the main window is frontmost and the user chooses "Enter Full Screen" from the View menu
- **THEN** the main window enters full screen

### Requirement: Menu bar status item
From launch, Halo SHALL show a menu bar item whose image is the monochrome template rendition of the mark, so the system tints it for the current menu bar appearance. The item SHALL never be drawn in gold. Its menu SHALL offer "Open Halo" and "Quit Halo".

#### Scenario: Item is visible and adapts to the menu bar
- **WHEN** Halo has launched
- **THEN** a Halo item is visible in the menu bar, rendered as a template image in the system's menu bar color in both light and dark menu bars, with the accessibility label "Halo"

#### Scenario: Open Halo from the menu bar
- **WHEN** the user chooses "Open Halo" from the item's menu
- **THEN** the main window is shown and Halo becomes the active app

#### Scenario: Quit from the menu bar
- **WHEN** the user chooses "Quit Halo" from the item's menu
- **THEN** the app process exits

### Requirement: Main window
Halo SHALL present its content in one main window with a sidebar column and a detail column. The window SHALL reopen at the frame it had when Halo last quit, and the sidebar width SHALL stay within the sidebar range defined by the layout tokens.

#### Scenario: Sidebar width limits
- **WHEN** the user drags the sidebar divider
- **THEN** the sidebar width stays between the layout tokens' sidebar minimum and maximum (200 pt and 280 pt)

#### Scenario: Window frame is remembered
- **WHEN** the user moves or resizes the main window, quits and relaunches Halo
- **THEN** the main window reopens at the same frame

### Requirement: Empty states
When the detail column has nothing to show, it SHALL show an empty state: a headline in Archivo at the `title-empty` type style and one sentence in the system UI font at the `body` type style, in Touchstone token colors, leading-aligned at the content inset and never centered.

#### Scenario: Nothing to show
- **WHEN** the selected sidebar item has no content
- **THEN** the detail column shows a 24 pt Archivo headline and one system-font sentence, leading-aligned at the 20 pt content inset and not centered

### Requirement: Light and dark appearance
The main window SHALL follow the system appearance. Every Halo-drawn color in it SHALL come from the Touchstone tokens for the current appearance, and SHALL update when the appearance changes, without a relaunch.

#### Scenario: Switch to dark while running
- **WHEN** Halo is running in light appearance and the user switches macOS to dark appearance
- **THEN** the detail background changes from the ground token's light value (#e9edeb) to its dark value (#101412) and the headline changes from the ink token's light value to its dark value, without relaunching

### Requirement: Service failures are contained
A failed call from Halo to one of its embedded services SHALL NOT crash Halo or hide its windows or its menu bar item. Halo SHALL record an error-level unified-log entry that names the failed service.

#### Scenario: A service cannot be reached
- **WHEN** Halo calls an embedded service that is missing, refuses the connection or exits before replying
- **THEN** Halo keeps running with its main window and menu bar item as they were, and the unified log contains an error-level entry naming that service

### Requirement: No unrequested prompts or network at launch
Launching Halo and its services SHALL NOT trigger any privacy (TCC) permission prompt and SHALL NOT open any network connection unless the user starts or has enabled an action that needs one.

#### Scenario: Clean launch on a fresh user account
- **WHEN** Halo is launched for the first time on a user account that has never run it
- **THEN** no permission prompt appears and neither the app nor its services open a network connection

### Requirement: Unified logging identity
Halo's app and service processes SHALL log through the macOS unified logging system under the single subsystem `io.github.camkeith.halo`, with one category per area. Values that could contain user content SHALL be logged as private; only metadata such as timings, versions, ids and error codes MAY be public.

#### Scenario: Filter all Halo logs
- **WHEN** a developer runs `log show --last 5m --predicate 'subsystem == "io.github.camkeith.halo"'` after Halo has called both of its services
- **THEN** entries from the app process and from both service processes appear, each with a category that names its area

#### Scenario: Metadata is readable outside a debugger
- **WHEN** an entry recording the result of a service call is read with `log show` on a machine without a debugger attached
- **THEN** the service kind and the timing, version and build values it carries are shown in clear text, not as `<private>`
