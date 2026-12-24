# Pippa 2: from answers to finished work

Status: in progress, started 2026-12-24 on `feat/pippa-10x-overhaul`. This is the shared contract for everyone who
builds or reviews a part of it. Direction stays [VISION.md](VISION.md); how Pippa works today is in
[development.md](development.md).

## The thesis

Pippa 1.3 answers well and changes little by herself. She is ten times more useful when each of these is true:

1. **She starts from your day, not from an empty field.** The start page and the island know what is next.
2. **An answer is a workplace.** Tables sort, checklists tick, drafts edit, files preview, and the next step is one click.
3. **She works where you work.** In web pages and Mac apps, visibly, with a Stop that always works.
4. **She can use what is secret without seeing it.** The Vault fills in an IBAN that no AI ever reads.
5. **You reach anything from the keyboard.** ⌘K, `@` and `/`, and selected text in any app.
6. **It feels alive and calm.** One motion language, no jumps, no approval storms.

## What does not change

These rules hold for every part. A reviewer rejects work that breaks one.

- **Gates live in code.** Every tool has one class in `PippaActionClasses.table`. `irreversible` and `external` need the
  person's press. Tool arguments, model text, web pages and app content can never supply a yes.
- **No router.** No code guesses what the person means before Pi does, and no code rewrites Pi's answer. Suggestions are
  offers the person clicks.
- **Facts from tools, not from model text.** Cards and receipts are built from Pippa's own results.
- **Private by default.** New data sources are read on this Mac only. An online AI without Mac access gets nothing new.
  Nothing new is logged with content.
- **Never prompts unasked.** macOS permission dialogs appear only after the person asked for something that needs them.
- **Prompt budget.** The fixed prompt and tool list are paid on every turn by a 9B model. Prefer zero-prompt designs. A
  tool that is switched off is not declared. Raise a ceiling in `ComputeAndBudgetChecks` only with a measured number.
- **Undo.** What Pippa changes on this Mac goes through the run journal and can be taken back.
- **For people who never open Terminal.** Plain words, no jargon, German and English both complete.
- **Reduce Motion, VoiceOver, keyboard, light and dark** work for everything new. Text contrast is at least 4.5:1.

## Design direction

Calm, precise, a little playful in one place only: Pippa's mark and handwriting. Everything else is quiet and native.

- **One column.** Text, cards, tables and the composer share the same left and right edge (`Layout.column`). Today cards
  stop at 560 pt while text runs to 736 pt, which looks accidental.
- **Three levels of surface**, never more: window, card, control inside a card. No card inside a card.
- **One accent.** Blue marks the single primary action on screen. State colours only for state.
- **Motion has meaning.** Things arrive from where they came from, leave faster than they arrive, and never move text
  that someone is reading. Durations and curves come only from `Theme`'s motion tokens.
- **Every surface has five designed states:** empty, loading, partial, full, failed.
- **Density by importance.** What the person asked for is large; how Pippa got there is small and folded.

## Workstreams

Each owns its files. To touch a file another stream owns, keep the change to a few lines and name it in the report.

| Wave | Stream | Owns |
|---|---|---|
| 1 | **F Foundation** | `Theme`, `ChatView`, `ContextPanel` shell, `CardComponents`, snapshot harness, string tables |
| 1 | **V Vault** | `PippaCore/Vault/`, Vault settings page, substitution at fill time |
| 1 | **C Computer use** | `PippaCore/ComputerUse/`, `app_use` tool, its overlay |
| 1 | **E Files** | `edit`, `save_document`, file results card, diff card, `runtime/pippa-tools` |
| 2 | **A Answers** | `Transcript`, `MessageView`, `MarkdownText`, `WorkView`, next steps, streaming |
| 2 | **B Artifacts** | `Artifact*`, tables, checklists, artifact panel, export |
| 2 | **W Browser** | `BrowserPanelView`, `WKBrowserSession*`, `PippaMCPBrowser*` |
| 2 | **T Today** | `Welcome`, `ProactiveDeskView`, `ProactivityCoordinator`, `PippaCore/Proactivity/` |
| 2 | **I Island** | `Island*`, selected text in any app |
| 2 | **K Keyboard and context** | `Composer`, `Sidebar`, command palette, `@` and `/`, details panel content |
| 3 | **Integration** | end-to-end runs, docs, release notes, a whole-product review |

### F Foundation

- **One side panel.** Details, Artifact and Browser become tabs of one resizable right panel (`SidePanel`) with one
  toolbar button, a remembered width and a compact mode under 1100 pt. `SidePanelModel.shared.show(.details | .artifact(id) | .browser)`
  is the only way to open it. Streams B, W and K fill their tab.
- **Tokens.** Motion tokens for arrive, leave, move, press and stream. Cards at column width. Fix weak contrast (sidebar
  section titles, window title) and the clipped count badge on the panel button.
- **Snapshots per area.** Split `Snapshots.swift` so that each stream adds scenes in its own file
  (`Snapshots+Answers.swift`, …) and one run can be limited: `PIPPA_SNAPSHOT_ONLY=answers,vault`. The offscreen mode
  shows the sidebar as a white block; make it draw or skip it. `site-stack-*` fails in live mode; fix it.
- **Strings per area.** Empty-but-registered tables for `T` (Answers, Artifacts, Browser, Computer, Vault, Files, Today,
  Composer) and `L` (Vault, Computer, Files, Today) in both languages, so streams do not collide in `App.strings`.

### V Vault

The person keeps details she needs often: name, address, birthday, IBAN, insurance and customer numbers, ID numbers, and
free entries. Decided by the owner on 24 December 2026, after five reviews of stricter designs. The protection covers what
Pippa fills in on websites, and nothing else.

- **Numbers that identify or pay** (IBAN, card, tax, ID, passport and insurance numbers, and every other entry with nine or
  more letters and digits that contains a digit): the AI never gets the complete value from a page. Everything a page hands to
  the AI passes one filter, which replaces complete occurrences, whatever the spaces, grouping or case, and numbers so alike
  that trying them out would tell the real one.
- **Everything else** (name, address, birthday, short numbers) and the **last digits** a website shows again: filled in
  without passing through the AI, but the AI may read them once the website displays them. The card says so in one
  sentence, before the person agrees.
- **Letters, mails and files the person gives Pippa are read as they are**, numbers included, as before the Vault. A filter
  there wrote its own marks into the person's files, hid file names, and stopped answers. The Vault page says so.

How it works:

- Values live in the Keychain through the existing credential store. Labels and kinds are in the item's attributes.
  Seeing or using a value needs Touch ID or the Mac's password, once per answer.
- The model writes `{{vault:IBAN}}` as the text of a field. The app replaces it after the person's yes on one card that
  shows the label, the masked value and **where it goes** (host and field). The placeholder works in a field only, never in
  an address, a search or a file.
- What the app itself writes about a fill (journal, logs, diagnostics) holds the label, never the value.
- No recipients to keep track of, no questions on arrival, no piecewise masking, no list of public suffixes. A field that
  is not on the page's own host is refused.
- No new tool: labels reach the model with the results of `browse` when a page has fields. `app_use` never fills in from the
  Vault.
- `remember` refuses numbers today. It then offers a card that opens the Vault with the kind preselected.
- Saved PDF passwords move into the Vault page as their own section; the Keychain items stay where they are.

### C Computer use

One MCP tool, `app_use`, class `external` and `asksPerStep`. Off by default behind **Let Pippa use other apps**, and not
declared while off. Needs Accessibility. Only the AI on this Mac or an online AI with Mac access.

- `see` returns a bounded list of elements with refs (`@a1`) for one app window. `act` presses, sets text, picks a menu
  item, scrolls or sends a named key. A ref belongs to one `see`; a stale ref fails before anything happens.
- **Consent.** The first step in an app asks, and the card offers "Allow in Numbers for This Answer". That yes is an allow
  list: setting text in a plain field, selecting a row or cell, scrolling, a tab or disclosure triangle without a warning
  word, and a few menu commands macOS knows by identity (Find, Select All, Zoom).
  Every button, other menu item (also Undo: the last change may be the person's; and Copy: the clipboard is theirs), pop-up
  choice, checkbox, link, key and formula asks each time, and so does filling in and selecting in a dialog. The title of the
  card says what happens; a reason stands there only when it is a special one. The card of a dialog's button shows what is
  filled in and selected there.
- **Links.** Only to web pages, and the card shows the host. Any other scheme can start a shortcut, a call or another app.
- **No Vault.** She fills in nothing from the Vault here, and what a window shows doesn't pass its filter: the Vault protects
  what she fills in on websites, and nothing else.
- **Never:** Pippa herself, terminals, System Settings, password managers, Keychain Access, Script Editor, Automator,
  Shortcuts, stores, screen sharing and virtual machines, Finder (file tools do that with Undo), web browsers
  (`browse` does that with its guards) and apps for mail, messages and calls (`mail_send` shows recipients and text).
  Never a secure field. Never coordinates or synthetic clicks outside the element's own action.
- **Visible.** A frame around the element she uses, one line that says what she does, and Stop. Esc in that app
  stops her too. The person using the mouse or keyboard in that app pauses her.

### E Files

- **Edit.** Turn on Pi's own `edit` behind the existing guard and backup. The answer shows a diff card (removed, added,
  line numbers, folded context) with Undo through the journal.
- **Make documents.** `save_document`: Markdown to PDF, Word or RTF, and a table to CSV or Excel, as a new file that never
  overwrites, journaled, with a file card.
- **Find.** `search_files` results also show as a card: icon or thumbnail, name, folder, date, the matching passage,
  Quick Look with Space, drag out, Show in Finder, and "Ask about this".

### A Answers

- **Streaming.** Text appears in an even flow whatever the size of the chunks, with a soft edge on the newest words and
  no reflow of finished blocks. It must never lag more than 300 ms behind the model and must flush at the end. Long
  answers stay smooth: at most 4 ms of main thread per update at 10,000 characters, measured.
- **Next steps.** Up to three quiet chips under the last answer. First from facts: an answer with a deadline offers a
  reminder, a mail card offers a reply, a file offers opening it. Then from Apple's on-device model where it is
  available. They fill the composer or send, never act by themselves. None is better than a poor one.
- **Work row.** What she is doing in human words, grouped by step, with sources as they come in.
- **Selecting text** in an answer offers Ask about this, Copy and Add to Reminders.
- Read aloud, copy as formatted text, and a branch-free Edit that says what it will replace.

### B Artifacts

- **Panel.** Every chart, drawing, page, table and draft opens large, with zoom and versions: the same artifact asked for
  again becomes version 2, with a switch between them.
- **Live tables.** Any Markdown table sorts by a click on its heading, sums a selected column, copies and saves as CSV or
  Excel. **Live checklists.** `- [ ]` ticks, keeps its state with the conversation and can go to Reminders.
- **Drafts** edit in place before Copy or Open in Mail.
- **Dark mode** for drawings and pages: no white block in a dark window, without breaking colours the drawing sets.
- **Export** of an artifact or a whole answer: PDF, Word, picture, Print, Share.

No scripts and no network in artifacts, as today.

### W Browser

- **Presence.** A frame on the element she uses, the field she fills, and one line with what she does. "Take over" hands
  the page to the person and back, and she continues from what is there now.
- **Fewer questions, same safety.** The card for the first click on a site offers "Allow clicks on this site for this
  answer". Forms, submits, purchases, sign-ins, downloads and other hosts ask every time.
- **Better hands.** `wait` for text or navigation, `scroll`, `press` for named keys, and a compact diff of what changed
  after a step, within today's size limits.
- **A real panel.** Find in page, zoom, forward, open in Safari, reader text, downloads that become files in the
  conversation, and "Ask about this page".

### T Today

- **Start page.** Next event with its join link, reminders due, what waits in For You and new documents, only from
  sources that are already allowed. No model, no permission dialog, no network. It must be on screen in 200 ms.
- **Suggestions from real context.** "Prepare for Team meeting at 14:00" beats "My week ahead". The fixed list stays as
  the fallback.
- **For You** reads as a morning page: what needs you, what is prepared, what she watches. Each item has its main action
  first, and Done and Later are swipes and keys.
- **Learned routines.** The same question on three separate days offers a routine once. Counted on this Mac, only
  as a digest of the text, and off with one switch.
- A setting hides the day from the start page.

### I Island

- **Selected text.** ⌥Space with text selected in any app shows it as a chip with Rewrite, Shorten, Explain, Translate and
  Reply. A result can go back in place of the selection after a press on **Replace**, and only if the selection is still
  the same.
- **Live activities.** Next event ten minutes ahead with Join, a running answer, a download, a finished file to drag out.
  One at a time, the most urgent.
- **Next steps** from stream A under a finished answer. No clipped placeholder ("Next question.") and no cut status
  line while she works.
- Opening, closing and changing height is one movement, never two.

### K Keyboard and context

- **⌘K.** Conversations, actions, routines, settings and recent files in one list, ranked, in under 50 ms per key.
- **`@`** adds a file, person, event, reminder, mail or open Safari tab to the question as a visible chip. **`/`** offers
  Pippa's skills in human words.
- **What she knows here.** The details tab shows what this conversation rests on: files, sources, saved facts used, which
  AI, and how full it is, each with a way to open or remove it.
- **Sidebar.** Search shows the matching passage, conversations can be exported, and several deleted at once with Undo.

## How a part gets done

1. A worker builds it in its own worktree from the commit it was given, with checks for behaviour.
2. The gate: build, `PippaChecks`, `PiRPCChecks`, `check-strings.py`, runtime tests and `Pippa --check-approvals` are
   green, and the worker has looked at live snapshots of every new state in light and dark.
3. A reviewer with a fresh context gets the diff, this page and the task, not the worker's opinion. They try to break it:
   privacy and gates first, then behaviour, then the look.
4. Findings are fixed or answered with evidence, then checked again.
5. The orchestrator looks at the pictures, runs the gate on the merged branch and merges.

Tests and pictures use made-up data. Nobody sends mail, writes to a real calendar or uses the person's files, accounts or
online AI. `Pippa --ask` with the AI on this Mac is run by the orchestrator only, because it is shared with the installed
app.
