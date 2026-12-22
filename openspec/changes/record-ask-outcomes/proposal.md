# Change: record-ask-outcomes

## Why

NVIDIA's computer-use toolkit NOCA follows five safety rules. Two of them show gaps in Halo's agent ([report 18](../../../docs/research/18-frontier-options.md#two-gaps-this-found)):

- **After a crash, look, never repeat.** `add-agent-tools` will let Ask send requests to connected tools such as Linear. Its step table has no state for "sent, outcome unknown". If Halo quits while a request is on its way, a call that came from a card returns with its Allow button, so a second press sends it twice. A call that ran without asking disappears, and nothing shows that text left the Mac. Both were reproduced on the library's real schema.
- **"Done" needs evidence.** Small models sometimes say they did something they did not do. All that `add-agent-tools` has against it is one sentence in the prompt and one bar in a test.

Neither can harm anyone yet: connected tools and Ask's write tools are switched off. This change closes both gaps before they are switched on.

## What a person gets

- After a crash or a quit, the card of a call that was on its way is still there. It says "Sent. Halo does not know whether it worked." and has no Allow button.
- Every card of a sent call keeps showing the server and its address for as long as the chat exists. It also shows the exact text that left, until something the answer read is erased. When the answer read a dictation, the text goes with it, which by default is 30 days after the dictation. When it read a meeting, the text goes as soon as the meeting is moved to Trash (design D3).
- A card that was not sent still says where the call would have gone, also after a restart or when the server was removed.
- After such an unknown call, Halo asks before it uses the same tool in that chat again, even if the tool is set to Always allow. Don't Allow does not end this. Only an answer from the server does.
- When Ask tried to change the library and nothing was changed, Halo itself writes under the answer: "Nothing was changed in your library."

## What Changes

Two slices, each with its own migration. Slice 1 comes in two parts: the store first, as a pull request of its own, then the wiring, inside tasks 5.5 to 5.8 of `add-agent-tools` (design D7).

1. **A record of every connected call.** Four more states in `ask_step`, a column for where the call goes, the store calls for each moment in the life of a card, and a list of what each answer has read and Halo does not record today: dictations, other chats, and notes and meetings that were found outside the search index. With it, erasing one reaches the text that was sent.
2. **The line about nothing changed.** One flag on the reply, set by the app from its own records.

## How it fits `add-agent-tools`

| There | Here |
|---|---|
| D8, the step table; D11, "Halo does not know whether it worked" | The states and the column that D11 needs to survive a quit |
| 5.5, the call while Halo runs: card, wait, Stop, no second send | The store calls that 5.5 makes: when the card appears, before the request, after it, and when the card is closed unsent |
| 5.6, the card's look and its fixtures | Building that card from the stored row, and two more fixtures |
| 5.8, the text of the Privacy Policy for connected tools | Three sentences more in it |
| 2.4, Do It and Not Now on a library card | Not touched. A connected card gets a call of its own, `declineCall` |
| D17, at most 1 false claim in 60 tasks | Stays the bar. The line helps the person, not the score |

It replaces one sentence of D8: for a connected call, `arguments` is not cleared once the call was sent.

## Owner decision

**May the encrypted library keep the text of a sent call with its chat?** Default: yes, until the chat or something the answer read is erased. `add-agent-tools` already asks for a card that shows what left the Mac, also for a call that ran without asking, and that needs the text. Nothing is stored unless the owner has added a server, and connected tools are off in this build.

The default holds only if the erasure tests of tasks 1.4 and 1.4a pass, and the migration is not merged before they do. If they do not, or if the owner says no, the smaller version of design D3 is built instead: Halo forgets the text as soon as the call ends.

## Out of scope

- NOCA itself, control of the screen, and virtual machines (report 18).
- Asking a server whether a call worked. MCP has no general way to do that.
- Finding false claims in the text of an answer. The line covers only answers that tried a change (design D6).
- Turning on connected tools or Ask's write tools.

## Impact

- Specs: `connected-tools`, `agent-tools`.
- Code: `HaloData` (two migrations, `AskStep.swift`, `LocalStore+Ask.swift`, `MemoryEraser.swift`, `RemovedText.swift`), `HaloCore` (`MCPGrants`, `MCPSendCard`), `App/Ask`, `HaloUI/Ask`.
- Needs `feature/agent-notes` merged. Slice 1 also needs the first part of `feature/connected-tools`, and its wiring lands with tasks 5.5 to 5.8, which are still open.
- No network, no permission, no dependency.
