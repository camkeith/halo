# Proposal: add-agent-tools

## Why

Ask in 0.0.2 can only answer. It searches once, before the model runs, and it cannot change anything. The owner asked four times (November 30, December 2, 6 and 7) for an Ask that "should be able to edit notes and projects" with "all read/write permissions with the chat area too", that remembers what they say about themself, and that can use tools they connect.

The rule the owner set: Halo acts inside its own library without asking, shows each change where it happened, and every change can be undone, one by one or for the whole message. Text that other people wrote cannot make Halo replace, move or remove something the owner did not name. Anything that leaves the Mac is the owner's explicit choice and says so.

## What changes

- **Ask can look again.** The model can search the library a second time, open an item and list things, before it answers.
- **Ask can write.** Notes first (create, add to), then editing, renaming, moving, folders, tags and Trash, then action items, people, dictionary words and snippets.
- **Each change is a card under the answer:** what changed, where, the difference for text, **Open** and **Undo**. A message with several changes also has **Undo All**.
- **Outside text cannot give orders.** When a meeting, an attachment, pasted text, a web page or a connected tool was read, a change that replaces, moves or removes something runs at once only if the owner named it. Otherwise Halo shows the change and waits for **Do It**.
- **Ask about one thing.** Ask About This (⌘J) on an open or selected item, and @ in the message, name the items a message is about.
- **Ask can offer to remember.** When the owner states something lasting about themself, Ask can offer the Save card of `add-agent-memory`. It never saves on its own.
- **Connected tools.** The owner can add an MCP server by address and token, sign in to one in the browser, or run one as a program on this Mac. The first call of each tool in a chat shows everything it sends before it goes, and so does every call after outside text was read. The owner can let a tool run without asking; its card then shows what was sent.
- Settings › Ask gains **Let Ask change your library** and **Connected tools**. The Privacy Policy and the Terms say what Ask can change and what leaves the Mac.

## Capabilities

### New capabilities

- `agent-tools`: the tool loop, the read and write tools, cards, Undo, the rule for outside text, naming items, and the memory tools.
- `connected-tools`: MCP servers the owner connects.

### Modified capabilities

None. Ask has no archived spec yet (`openspec/specs/`), and this change adds to `add-ask`.

## Out of scope

- Writing to Calendar, Reminders or Contacts (`calendar-edit`).
- Filing meetings, dictations and recordings into folders or projects. Folders hold only notes today; `import-filing` changes that, and then adds its item kinds to `move_notes`.
- Commands by voice over selected text (`command-mode`). It can use the same tool contract.
- Running in the background, on a schedule, or without a message from the owner.
- Tools in an answer that used a web search. That answer is kept in memory only (`add-ask-web-search`), and a write from it would outlive it.
- Undo by asking ("undo that"). The buttons are under the answer.
- Removing folders, words, snippets or people, and renaming or removing a tag in the whole library. These keep their buttons. `AgentToolCoverageTests` names each one, so the gap is a list and not a surprise.
- A list of suggested servers, importing another app's MCP settings, MCP prompts, resources, sampling, elicitation, and MCP Apps.
- Permanent deletion, Empty Trash, Redact, Remove from History, "Mark as Mine", settings, permissions, keys, downloads and Memory's own switches. These are never tools.

## Impact

Code in HaloCore, HaloML (`HaloLLMEngine`), HaloData, HaloUI and App. New tables `ask_step`, `mcp_server` and `mcp_tool`, and one column on `ask_reply`. No new dependency. Needs `feature/engine-qwen4` (the tool dialect comes from each model's chat template) and the store and origin marks of `feature/add-agent-memory`. Slice 2 also needs prompt reuse from `engine-speed`.

`feature/add-agent` and `feature/add-mcp-host` are replaced by this change. `design.md` says what is kept from them.
