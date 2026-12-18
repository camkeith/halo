# Spec Delta: app-shell

## ADDED Requirements

### Requirement: Inactive main window on macOS 27
On macOS 27 and later, "no seam, band or hairline between the toolbar region and a column" SHALL hold while the main window is active. While it is inactive, Halo SHALL keep the toolbar look the system draws and SHALL NOT override it.

#### Scenario: Active window
- **WHEN** the main window is key on macOS 27 and is captured in the light or the dark appearance
- **THEN** the toolbar region matches the detail ground, with no band and no hairline

#### Scenario: Inactive window
- **WHEN** another window becomes key on macOS 27
- **THEN** the main window shows the system's inactive toolbar, as a stock window does
