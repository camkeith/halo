## 1. Model footer

- [x] 1.1 Add the neutral hover fill to the existing installed-model button and run the focused HaloUI tests and strict OpenSpec validation. All 33 focused HaloUI methods passed with the pinned macOS SDK.
- [x] 1.2 Check hover entry and exit in light and dark, one-click routing to Models, and keyboard activation in a mounted Library window.
  - The signed exact `b7267156` Library fixture verified hover entry and exact restoration, stable sidebar selection, and one Models route from one click in light and dark. One unmodified native Space after verified accessibility focus routed to Models once. [Implementation](https://github.com/camkeith/halo/pull/105) · [Hosted App](https://github.com/camkeith/halo/actions/runs/48971418780).
