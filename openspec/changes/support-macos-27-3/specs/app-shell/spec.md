# Spec Delta: app-shell

## ADDED Requirements

### Requirement: Main window toolbar on macOS 27
On macOS 27 and later, "no seam, band or hairline between the toolbar region and a column" SHALL hold while the main window is key. While it is not key, Halo SHALL keep the toolbar look the system draws and SHALL NOT override it.

#### Scenario: Key window
- **WHEN** the main window is key on macOS 27 and is captured in the light or the dark appearance
- **THEN** the toolbar region matches the detail ground, with no band and no hairline

#### Scenario: Window that is not key
- **WHEN** another window or a panel takes the keyboard on macOS 27
- **THEN** the main window shows the system's toolbar band, as a stock window does
