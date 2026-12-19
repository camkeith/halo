# Change: support-macos-27-3

## Why

The development Mac, which is also the self-hosted CI runner, moved to macOS 27.3 (26C62) and Xcode 27.3 (27C47) on 2026-12-18. Xcode 26.0.1 is gone from it, so `make bootstrap` and every pull request run stop at the version check. Four groups of app tests also fail on macOS 27.3.

## What changes

- `.xcode-version` is 27.3. GitHub-hosted jobs that build move from the `macos-26` image, which has no Xcode 27, to `xcode-27`.
- The notch's sensor and approach views add their tracking area when they are created.
- A Year month title takes keyboard focus with the system's Keyboard navigation setting off, as a Month pill does, and opens its month with Return or Space.
- The main window's toolbar check captures the key window on macOS 27. Two click tests lay the window out before they click, and a date picker test follows its field.

## Out of scope

- The deployment target stays macOS 26.0.
- Dependency upgrades that Xcode 27 allows (`upgrade-toolchain-xcode-27`).
- Hiding the toolbar band that macOS 27 draws in windows that are not key (design D2).

## Magic moment

Halo builds, tests and behaves the same on macOS 27.3 as before the upgrade, and a keyboard user can open a month from Year without changing a system setting.
