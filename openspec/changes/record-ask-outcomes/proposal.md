# Change: record-ask-outcomes

## Why

NVIDIA's computer-use toolkit NOCA follows five safety rules. Two of them show gaps in Halo's agent ([report 18](../../../docs/research/18-frontier-options.md#two-gaps-this-found)):

- **After a crash, look, never repeat.** `add-agent-tools` will let Ask send requests to connected tools such as Linear. Its step table has no state for "sent, outcome unknown". If Halo quits while a request is on its way, a call that came from a card returns with its Allow button, so a second press sends it twice. A call that ran without asking disappears, and nothing shows that text left the Mac. Both were reproduced on the library's real schema.
- **"Done" needs evidence.** Small models sometimes say they did something they did not do. Today one sentence in the prompt asks them not to.

Neither can harm anyone yet: connected tools and Ask's write tools are switched off. This change closes both gaps before they are switched on.

## What a person gets

- After a crash or a quit, the card of a call that was on its way is still there. It says "Sent. Halo does not know whether it worked." and has no Allow button.
- Every card of a sent call keeps showing the server, its address and the exact text that left, for as long as the chat exists.
- After such an unknown call, Halo asks before it uses the same tool in that chat again, even if the tool is set to Always allow.
- When Ask tried to change the library and nothing was changed, Halo itself writes under the answer: "Nothing was changed in your library."

## What Changes

Two slices. Each is its own pull request with its own migration.

1. **A record of every connected call.** Four more states in `ask_step`, a column for where the call went, and the store calls that write the record before the request leaves.
2. **The line about nothing changed.** One flag on the reply, set by the app from its own records.

## How it fits `add-agent-tools`

| There | Here |
|---|---|
| D8, the step table; D11, "Halo does not know whether it worked" | The states and the column that D11 needs to survive a quit |
| 5.5, the call while Halo runs: card, wait, Stop, no second send | The two store calls that 5.5 makes around the request |
| 5.6, the card's look and its fixtures | Building that card from the stored row, and one more fixture |
| 5.8, the text of the Privacy Policy for connected tools | One sentence more in it |
| 2.4, library cards that end `declined` or `failed` | Not touched |
| D17, at most 1 false claim in 60 tasks | Stays the bar. The line helps the person, not the score |

It replaces one sentence of D8: for a connected call, `arguments` is not cleared once the call was sent.

## Owner decision

**May the encrypted library keep the text of a sent call until its chat is deleted?** Default: yes. The card promises to show what left the Mac, and it cannot without the text. Redact, Delete Now and Forget clear it as they clear a waiting card. Nothing is stored unless the owner has added a server, and connected tools are off in this build. If the owner says no, design D3 has the smaller version.

## Out of scope

- NOCA itself, control of the screen, and virtual machines (report 18).
- Asking a server whether a call worked. MCP has no general way to do that.
- Finding false claims in the text of an answer. The line covers only answers that tried a change (design D6).
- Turning on connected tools or Ask's write tools.

## Impact

- Specs: `connected-tools`, `agent-tools`.
- Code: `HaloData` (two migrations, `AskStep.swift`, `LocalStore+Ask.swift`, `RemovedText.swift`), `HaloCore` (`MCPGrants`, `MCPSendCard`), `App/Ask`, `HaloUI/Ask`.
- Needs `feature/agent-notes` merged. Slice 1 also needs the first part of `feature/connected-tools`.
- No network, no permission, no dependency.
