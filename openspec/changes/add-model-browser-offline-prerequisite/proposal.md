## Why

Existing model downloads can start from onboarding or Settings and must honor the same saved Offline choice before they reach the network. Model Browser owns that choice. Landing its download policy first gives Model Browser and future Ask Web work a single way to admit and cancel requests.

## What Changes

- Add the Model Browser Offline preference to Privacy settings and load it before automatic model downloads can start.
- Apply the policy to existing model download entry points. Going Offline pauses queued downloads, preserves staged files, and stops a revoked request from continuing. Returning online leaves paused jobs waiting for an explicit resume.
- Keep local verification, selection, and removal available. Keep the current online Re-download action and reject a Re-download in Offline mode before it can affect the installed copy.

## Capabilities

### New Capabilities

- `network-offline` governs the saved preference and admission for Halo's existing managed model downloads.

## Impact

Touches app startup, Privacy settings, onboarding, the model download coordinator and store, and the existing Hub download client. Model discovery, user-supplied models, Ask Web, and external link opening have their own scope and acceptance checks.
