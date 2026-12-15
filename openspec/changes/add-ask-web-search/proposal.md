# Web search in Ask and Quick Ask

## Why

Issue #53 asks for citable public information in both Ask hosts. At private local Ask revision 768b4052, the shared composer sends questions to the local runner and retrieval uses a fixed local scope. Public search needs separate owner approval for the text sent to its recipient.

## What Changes

- Add a Debug-only, injectable Web boundary for an inert recording transport. Disclose and bind the exact bounded public query and provider to a single dispatch under the shared Offline policy.
- Compose the boundary into both hosts, offer an independent local Look in selector and a visible Web off switch, and preserve ordinary local Return and existing reply actions.
- Let the owner configure an HTTPS SearXNG instance or supply an Exa API key in Settings. Keep provider credentials in the device's Keychain.
- Ground on-device replies in bounded public excerpts. Keep live provider results, citations and the resulting Web-informed reply in memory for the session while durable retention rights are unresolved.
- Add local long-paste cards in both private composers, with the existing attachment limits and a memory-only editor for text and the own-writing choice.

## Capabilities

### New Capabilities

- `ask-web-search` covers consent, request construction, Offline, reply grounding and citation behavior in both hosts.

## Impact

The recording transport and its existing storage fixtures remain available for regression testing. Live providers use the same composer, consent and Offline policy, with a separate in-memory publication path. Settings, in-app privacy copy and the bundled and website Privacy Policy describe the selected recipient and public-query disclosure before real egress is enabled.
