# Developing Pippa

How Pippa is put together, how to build, check and release it, and where it keeps things. The [README](../README.md)
covers what Pippa does; [What Pippa can do](what-pippa-can-do.md), [Pippa's local AI](models.md) and
[Privacy and permissions](privacy-and-permissions.md) give users the details. [Updating Pi](updating-pi.md) covers moving
to a new Pi release. The plan is [Pippa next](pippa-next-architecture.md), where things stand is in the
[roadmap](ROADMAP.md), and older plans and measurements are in [archive/](archive/).

## Architecture

Pi is the harness, Pippa is the window and the hands. [Pi](https://github.com/earendil-works/pi) does the reasoning,
tool choice, sessions, compaction, skills and memory. Pippa is a regular native Mac app: Dock icon, app menus, one chat window
with a conversation sidebar, a first-run card and settings, a menu bar symbol and Pippa Island. Mac access (Mail, Calendar, Reminders, Photos, documents,
PDF building) is one MCP server inside the app process, so macOS asks for "Pippa" and the permission belongs to the app.
[oMLX](https://github.com/jundot/omlx) (MLX) runs the local model on a loopback-only server; it and the model are
downloaded at setup, not bundled ([decision](omlx-switch.md)).

Work apart from the chat has a Pi process of its own per turn: [Tasks](tasks.md).

No code decides what the person means before Pi does, and no code rewrites Pi's answer afterwards. Tools return facts,
not raw data: sorted, with full timestamps, at most 20 entries, documents read to text.

```
Pippa.app (Swift, SwiftUI)
 ├─ oMLX (Python runtime)           local model on 127.0.0.1, started by the app, unloads the model when idle
 ├─ pi --mode rpc                   the agent, one Pi session per Pippa conversation
 │   ├─ --extension pippa-tools     file tools, memory, small-model helps (runtime/pippa-tools)
 │   ├─ --extension pippa-web       web search and pages: pi-web-access (runtime/pippa-web)
 │   └─ pippa-mcp.ts ─────────────► Pippa's MCP server inside the app (127.0.0.1, key per Pi process)
```

**Tools.** The model sees a fixed list (`PippaPiLaunch.tools`, passed with `--tools`):

| Owner | Tools |
|---|---|
| Pi | `read` (documents come back as text in the same call), `bash`, `write` |
| pi-web-access (`runtime/pippa-web`) | `web_search`, `fetch_content` |
| `runtime/pippa-tools/pippa-tools.ts` | `search_files` (Spotlight), Pi's `write` and `edit` behind the guard with a copy of the old file (the app shows the diff), `list_folder`, `move_files` (one item, groups by folder, or a list a script wrote; `to: "trash"` moves to the Trash), `ask` (one question to the person) |
| `runtime/pippa-tools/pippa-memory.ts` | `remember` (facts in `memory.md`, at most 30 lines) |
| App MCP server (`mcp__pippa__*`) | `calendar_read`, `reminders_read`, `mail_search`, `mail_read`, `mail_folders`, `photos_search`, `front_read`, `read_document`, `calendar_add`, `reminder_add`, `mail_draft`, `mail_move`, `mail_send`, `prepare_files`, `save_document` (a new PDF, Word, RTF, CSV or Excel file, or a text as it is; writers in `PippaCore/Documents`) |
| Pi, Mac-access route only | `codemode`: a short script that calls the same tools through the same hooks and gates |

`move_files` takes one item (`from`, `to`), many files by target folder (`folder`, `groups`) or a `list`: a file in her
working folder with one `from<TAB>to` per line, at most 1,000. The script that writes it only computes, so it needs no
consent; Pippa does the moving (`files.ts`). A list is checked as a whole first and moves everything or nothing: a
missing source, a taken or repeated target, a protected place, another disk or a line that is not understood is named
with its reason. So are a locked file, a read-only folder that would change its place, and two spellings of one target
(`ß` and `ss`, a link on the way). Chains and swaps are refused too: each line must be possible as things are. A line
whose two names are the same is left out, and `folder` counts only where a name is not a whole path. If a move still
fails, the finished ones go back and their new folders go; what cannot go back is named with its place and stays in the
receipt for Undo. Stop counts as such a failure; with `groups`, what moved until then stays, with its receipt. The app
hears of moves only when all are done, so each one is written down right before and after it (`movesNote`, a hidden file
in the backup folder). Should Pi end in between, the next start puts back what she moved herself, only while it is still
where and what it was then and its old place is free, and nothing after a day (`putBackMoves`). The next answer says
what went back and what stayed, in numbers and folders: it gets a message in `before_agent_start`, since the app shows
nothing of what happens at Pi's start. Nothing goes into a package or out of one, nor from there to the Trash: a folder
Finder shows as one file (`NSWorkspace.isFilePackage`, asked once per call through `osascript`). The guard looks up the
protected places once per call and every path anew (`movableGuard`). `groups` still moves what it can and names the
rest. Its targets lie below `folder`, or anywhere as a whole path. Missing folders are made; for `from` and `to` only
the last one. Folder names only Finder shows (`~/Dokumente`) are refused with the name on disk. When the sandbox refuses
a rename in `bash`, the result says how to hand over a list; a yes to changing files never opens renaming. The loop
brake counts a list written anew under the same name as another call.

`save_document` goes by the ending of `name` (`DocumentFormat`): Markdown becomes PDF, Word or RTF; a Markdown table or
CSV text becomes CSV or Excel; HTML, Markdown, plain text, ICS, VCF, SVG, JSON, XML, CSS, JavaScript, TSV and YAML are
saved as written, ICS and VCF with CRLF. The endings are an allow list by one rule: a text a person opens, nothing macOS
runs or follows on a double click. CSV text keeps its cells and its separator and is written like every table: byte
order mark, CRLF and an apostrophe before a cell a spreadsheet would run; a phone number of digits in groups (`+49 30
1234567`) stays as it is, one with `-` or `/` would be calculated and gets one. For Excel, the mark between the cells
and the language of the words each say how numbers are written (`NumberConvention`): commas go with a decimal point,
semicolons with a decimal comma. Where the two disagree and no cell of the column decides, such as "1,250" between
commas beside German words, the column stays text. It counts as CSV only when every row has the same number of cells,
two or more (`CSVReader`); spaces before an opening quote are no part of the cell; anything else is refused with the row
that differs, and an uneven table with semicolons or tabs is never read with commas instead.

`mail_folders` lists an account's folders with counts and sample mails. `mail_move` moves inbox mails into one existing
folder of the same account per call, never into Trash, Junk, Sent or Drafts: a dry run first, then batches, each
verified in the target folder by Message-ID, counting only live messages (IMAP leaves deleted-status leftovers in the
source). Verification looks again every second for up to 20 seconds per batch, 60 once Mail did not answer a lookup;
a lookup without an answer is "not known yet" and is read once more at the end of the answer and at Undo. A mail in
both folders or without an answer makes the batch unclear and stops the run. Undo moves back only a mail whose
identity in the target was read after the move and is unchanged. `mail_send` sends one draft Pippa
saved in this conversation, after the card. `codemode` is on only for an online AI with Mac access. The AI on this Mac
stays `direct`. `PIPPA_MCP_EXPOSURE` in `runtime/pippa-tools/pippa-mcp.ts` sets it per Pi process: `direct`,
`direct+codemode` for the Mac-access route, or `codemode` for measuring only. For `codemode` scripts, the MCP readers
(`mail_search`, `mail_folders`, `calendar_read`, `reminders_read`, `notes_read`, `contacts_search`) also attach bounded
`structuredContent` (up to 128 KB; `PippaMCPOutput.swift`), while the model-facing text block stays within 8 KB and
errors/refusals emit no structured payload.

**Action classes.** Every tool has exactly one class in one table, `PippaActionClasses.table` in
`app/Sources/PippaCore/MCP/PippaMCPActionClass.swift`: `read`, `undoable`, `irreversible` or `external`. A tool
without a class does not run. `irreversible` and `external` tools run only after the person pressed the button on a
card (`PippaMCPHost.confirmAction`). Tool arguments and model text cannot supply the yes, and headless runs (`--ask`)
answer no. MCP annotations are derived from the class. Pi's own tools are gated by the `tool_call` hook and the shell
sandbox, which also see calls from codemode scripts. `bash` is `external`: `runtime/pippa-tools/shell.ts` asks per
command before a command goes online and keeps no yes for a later call. Changing files in the person's folders is
still asked once per answer, with copies of the files the command names. `browse` keeps its own question per step
(`PippaActionClasses.asksPerStep`): a `form` step (several fields and an optional submit) is one question that lists every
value, a plain link without a query to another page of the current host, allowed in the same answer, loads like `open` without one, and `read` pages through the text of
the latest snapshot (up to 40,000 characters, 2,500 at a time). `wait` (for a text, or until the page is quiet) and
`scroll` change nothing and ask nothing; `press` sends one key of a short closed list. Steps return a compact page view
(800 characters and 40 refs) that says what is new (`BrowserChange`), while `open`, `snapshot` and handoffs keep the full
page. Two yeses last for the answer, each on one site; the reasoning is in the header of `PippaMCPBrowser.swift`.
"Allow Clicks on This Site for This Answer" covers an allow list judged by structure (`BrowserClickRules.covered`) and held
by the app (`BrowserAction.held`): from such a click on the page can only read (`WKBrowserSession.hold`). Forms, windows,
other sites and files are stopped, and a content rule blocks everything scripts load or send, by kind and not by method,
because WebKit compares a rule's `request-method` with the page's own request. That ends when the page is left or with the
person's next click, key or scroll in it, never by a clock, Stop or the end of the answer; the bar says when a page wanted to
load something. "Allow on <host> for This Answer" (`BrowserClickRules.frees`) covers typing, choosing and clicking and lets
the page load and send; words and addresses that act, forms other than a search, windows, files and other sites still ask.
An address acts by a whole word of its path (`actingWord`), on every site and also at the end of a redirect. An address is
loaded once for one yes: the new page starts without the block, the old one keeps it (`exempt`). A script of Pippa's that a
page does not answer in time ends the step, never the page: a line offers **End Page** (`endPage`).
Everything a page says reaches the model through `PippaMCPBrowserTool.seen(_:)`, and its words inside a sentence of Pippa's
go through `BrowserWords.label`. A click, key or inserted text of the person in the page, or **Take Over**, pauses her until
**Continue**; Stop and Take Over use the same `halt`. The frame and the line that show her steps are drawn by the app, never
in the page (`WKBrowserSession+Presence.swift`). Files are asked about by name, keep the quarantine mark and go to Downloads
(`BrowserDownloads`); a no lasts until the person uses the page or asks something new. In the local window (`WKBrowserSession`), each conversation keeps its own browser tab on
`WKWebsiteDataStore.default()` (at most 3 live `WKWebView`s, evicting the oldest idle tab while keeping its URL and
title), supports real child-window OAuth popups under the same URL and private-DNS guards, and lets web source chips
open directly in Pippa's browser panel. A page opened before the first question goes with the conversation once that has a
name (`renameConversation`), as it stands.

**WhatsApp (`whatsapp_search`).** WhatsApp has no interface for other apps, so `WhatsAppChats` reads the database WhatsApp for
Mac keeps in its group container. The person chooses that folder in Settings → Permissions, which is what makes macOS open it
to Pippa; `InferenceSettings.whatsAppFolder` keeps the bookmark, and no folder means no tool. The connection is read-only and
creates nothing there (`readonly_shm`, or `immutable` when WhatsApp left no log). Tables and columns are checked first: a
changed schema is the status `changed`, no access is `needs_access`, and neither may be told as "no such message". Results rank
by how many of the words are in a message, because a message seldom names what it is (a recipe is ingredients). Only the route to the AI on this Mac
sets `Capabilities.whatsApp`; `PIPPA_WHATSAPP` and `requiredTools` follow it. An online AI, with or without Mac access,
never gets the tool, and `SharingSource.chats` is always `.localOnly`, so an excerpt is not offered for sharing either.
The folder is in `ProtectedPaths`, so the shell and the file tools stay out. `PIPPA_WHATSAPP_CHECKS=1` runs its checks on an invented database.

**Other apps (`app_use`).** Off by default (`InferenceSettings.appUse`). The app sets `PippaMCPHost.appUse` only for a Pi
whose route may use Mac tools; without it the tool is neither listed nor known. `PippaPiLaunch.Capabilities.apps`,
`PIPPA_APP_USE` and `requiredTools` in `pippa-mcp.ts` follow the same switch, so readiness fails if they disagree. The
rules are pure code in `app/Sources/PippaCore/ComputerUse/`: `AppUseWalk` (the bounded element list), `AppUseRules` (what
a yes for the answer covers, everything else asks), `AppUseRules+Apps` (apps she never uses, by bundle ID and by what the
bundle declares), `AppUseSession` (refs and what was allowed in this answer). The yes for the answer is an allow list
(`AppUseRules.covers`). Menu commands are told by the action behind them (`AXIdentifier`, such as `selectAll:`), never by their
title, and run only while the window and sheet that were seen are in front (`AppWindowView.front`). Undo and Copy always ask:
the app's last step and the clipboard may be the person's. A button in a dialog, or Return there, asks with what is filled in
and selected (`DialogContent`), read anew and compared after the yes. Tabs and disclosure triangles with a word
from the word list ask too; elsewhere that list only makes the warning on a card stronger. Only `SystemAppOperator` talks to macOS,
behind `AppOperating`, and inside it only `Hand` acts: it asks right before every action whether Stop or a pause came in
between. Checks use `DemoAppOperator`. The tool (`PippaMCPAppUse.swift`) compares app, window, element, row, value and menu
item before the card and again after it. The Vault has no part in it: a placeholder in any argument is refused in
`PippaMCPTools` before a card, and what a window shows doesn't pass its filter. `AppUsePresenter` draws the frame, keeps it on the window and watches
for the person's own events. An answer may use the tool 60 times (`APP_CALLS` in `pippa-assist.ts`), counted apart from the
other tools; then the chat says so and offers **Continue**. Limits and loop brake reset on `before_agent_start`, once per
message of the person: Pi sends `agent_start` again inside one answer after a rate limit or a compaction. The declaration costs
610 bytes and only while the switch is on. A `tell` names at most the app; what the app wrote stands on a card between
quotation marks (`AppUseText.cited`).

A menu command goes to the window with the keyboard or to the main window, and an app in the background may name two
different ones: a window it opens itself becomes `AXMainWindow` while `AXFocusedWindow` stays with the old one. The menu
bar is therefore offered, and a command run, only while every window the app names is the one that was seen
(`AppUseMenu.goes`).

`scripts/check-app-use.sh` proves the guards in a real window, in a test app of its own (`scripts/app-use-test/`). It needs an
unlocked screen and hands off the keyboard: [check-app-use.md](check-app-use.md). `PippaChecks` runs the same guards
against an invented twin; `PIPPA_APP_USE_CHECKS=1` runs the `app_use` checks alone.

**Run journal.** `app/Sources/PippaCore/RunJournal.swift` writes one row per action into `journal.sqlite` before the
action starts, as `dispatched`, and after it reads the object back from its source (a mail by Message-ID in the target
mailbox, an event or reminder by its EventKit identifier, a file by path and identity) to mark it `done` or `unclear`.
Rows exist for MCP writes, Pi-side file changes, card-confirmed tools, acting browse steps, online shell commands and
steps in other apps (`app.press` and so on, without Undo and without the typed text).
Web searches, pages read and `remember` are not journaled. A row still `dispatched` at the next start was interrupted:
the receipt shows it as "unclear, please check" and nothing repeats it. The receipt under an answer comes from these
rows, with one Undo for the whole answer that walks the rows backwards and skips objects changed since; a click on it
lists them (`RunChange`), unclear ones first. Rows are kept 30 days.

**How long a yes lasts.** The button says it: "Allow" for this one time, "Allow for This Answer", "Allow for This
Conversation". Pi's `ctx.ui.confirm` has no field for it, so an extension of Pippa's that keeps a yes puts the line
`pippa:answer` or `pippa:conversation` in front of the title (`shell.ts`, `pippa-web/index.ts`), right where it decides
to keep it; `PiUIRequest.read(title:)` takes the line off. A card of the MCP host says it with its `lasts` parameter.

**Rate limits.** An online Pi gets retry settings in its private agent folder
(`PiRecipientSnapshot.retry` in `app/Sources/PippaCore/PiSetup/PiRecipientSnapshot.swift`: `maxRetries` 4,
`baseDelayMs` 15000, `maxAgentDelayMs` 60000, so 15, 30, 60 and 60 seconds). The shared `~/.pi/agent/settings.json`
keeps the person's own. `PiRPCClient` reads `auto_retry_start` and `auto_retry_end` and the chat and Pippa Island show
the countdown with Stop (`abort_retry`). When the retries run out on a rate limit, the answer offers **Continue** after
60 seconds, which sends one follow-up to the same Pi session. `PiProviderClient` tells a rate limit from a used-up
allowance, and only a rate limit gets Continue. Other online model failures are classified into fixed `ModelFailureClass`
categories (`Diagnostics.swift`), shown as calm sentences and logged via `ki-fehler` with only class and HTTP status
(never prompt or response text).

Settings → AI switches web search (pi-web-access) separately for the AI on this Mac and the online AI, and personal
notes (`pippa-memory.ts`) for the AI on this Mac (`InferenceSettings.capabilities`; missing values mean on). Off leaves
out the extension and its tools (`PippaPiLaunch.Capabilities`); `memory.md` stays. The choice is part of `PiSession`'s
launch key, so it applies from the next question while a running answer keeps its Pi.

**Online route (issue #193).** A Pi provider or an older Keychain connection starts Pi with
`PippaPiLaunch.Capabilities.online`: tools `ask`, web tools when on, and only the app's writers whose source is on
"Ask before sharing" (`PippaMCPEgress.tools`); no `read`, `bash`, `write`, file tools, `remember`, skills, notes file or
memory extension. The same limit is enforced three times: `--tools`; `runtime/pippa-tools/egress.ts`
(`PIPPA_EGRESS=online`: pippa-tools.ts registers only `ask`, blocks every other call, drops undeclared tools from each
provider request and replaces Pi's `cwd` prompt section); and the app's MCP server, started per Pi process with
`PippaMCPHost.egress`, which constrains each native action and constructs its result from allowed fields.
Online browsing uses a fresh, nonpersistent WebKit session for each answer. It declines authentication challenges and
requires a WebKit version that can disable managed single sign-on. The local browser panel retains its own sign-ins. Native readiness checks that exact set (`PippaPiLaunch.nativeTools`). Typed messages use a Pi session scoped to the conversation and the provider's
effective endpoint and account. Every approved turn starts a fresh session (`approved-<id>` or `handoff-<id>`); the AI on
this Mac keeps the conversation's own session. `PiSession.ask` takes `Outgoing`: `.local` (files, front app, undo notes)
is refused on an online route, `.typed` goes anywhere, `.approved(ShareApproval)` only to exactly its destination.
Files and app content reach an online AI only through `ShareExtraction` (Pippa's own readers) and the review
(`ShareReviewSheet`, `SharePlan`); the five rules are `InferenceSettings.sharing` (missing means "Ask"), the
single-question recipient `InferenceSettings.handoffModel`. Answers record what their tools read
(`ChatMessage.provenance`, from tool names); answers saved before that count as every source.

**Mac access (issue #196).** `InferenceSettings.macAccess` holds the one online recipient the person allowed the AI on
this Mac's tools (Settings → AI → **Allow Mac access**, `SettingsModel.saveMacAccess`), as a verified `ShareDestination`;
`allowsMacAccess` matches only the same configured key and recipient digest, so another account, key, endpoint or model
ends it, and `disconnected(provider:)` clears it. `PiSession.macAccess` grants it only to the active route for typed or
`.local` messages, never to approvals or single questions. Such a route keeps its destination, pinned recipient folder
and label, but launches with the local capabilities (web as chosen for online, notes by the local switch), so none of
the three limits apply, and uses its own session (`ShareDestination.macAccessTag`). `ChatModel.send` sends `.local` to
it; `PiSession.message` accepts `.local` there only, and the pre-send route comparison refuses a turn whose grant
changed while Pi started.

**Conversation path.** `PiSession` (app) starts the pinned Pi with Pippa's Node through `PippaPiLaunch` and
`PiRPCClient` (`app/Sources/PiRPC`). Flags: `--no-extensions` plus explicit `--extension`s, `--no-context-files` (an
`AGENTS.md` in a user folder could inject instructions), `--no-approve` (project-local `.pi/` settings are ignored),
`--session-dir` in Pippa's support folder and `--session-id` per conversation, `--system-prompt` with Pippa's short
prompt (under 300 tokens), `--tools` with the list above, `--no-skills --skill <bundle>/pippa-skills`, and
`--provider/--model` from the installer or the online route. The AI on this Mac uses the shared `~/.pi/agent`, but the
person's extensions, context files and MCP servers do not join Pippa's sessions. An online Pi gets a private agent folder
instead (`PiRecipientSnapshot`, `<Application Support>/Pippa/pi-recipients/<pid>/<id>`, 0700): only its provider's
models.json entry and cached catalog, Pi's settings, and the credential Pi prepared for the turn. Pi 1.5 rereads
auth.json for every request, so with the shared folder a sign-in or key change after `PiSession`'s last check would reach
the request. Before each online turn, `pi-providers.mjs prepare` runs the bundled Pi's own `ModelRuntime` on the shared
folder: a sign-in expiring within 15 minutes is renewed there, under Pi's auth.json lock, so two Pippa processes (or Pi
in the terminal) renew a rotating refresh token once. The credential then goes pinned into the private folder: an OAuth
sign-in keeps its access token, but its refresh token is replaced by a digest and its expiry by one Pi never acts on, so
the Pi that runs the turn never renews it. The helper resolves the folder as that Pi will and reports the endpoint Pi
derives from the credential (GitHub Copilot routes each access token to its `proxy-ep`). `PiRecipient.Identity` binds an
approval to configuration, account and that endpoint (`recipient`), and typed history to configuration and account only
(`account`): a renewal that moves the endpoint needs a fresh review, while typed words continue in the account's session
in a fresh Pi. A running Pi for the same recipient takes the next turn's credential (`adopt`); otherwise Pi restarts. Pi
deriving an endpoint for any other provider sends nothing. Before the first question, the client checks that every native
tool is registered (`PiNativeReadiness`).

**Cards and receipts.** Pi's `tool_execution_start` and `tool_execution_end` events say what ran. `PiTurnReceipt`
turns them into one line per call that changed something, never from model text: `move_files` to the Trash is a
trash line, any other destination a move, a list one move line. In the run journal every moved file has a row of its own;
the receipt under the answer counts them ("120 changes saved") and undoes them all. A folder made for them has a row
(`file.folder`) that is not counted: Undo removes it once it is empty and leaves one that holds anything else.
Cards for mail, expandable unsent Mail drafts (`MailDraftCardView`, with preview, Copy and **Open in Mail**, never direct
send), events, reminders, photos and prepared PDFs come from the in-process MCP server's own read and write notes
(`PippaMCPService`). In a window where the side panel covers the
conversation, it steps aside until a question there is answered, and Escape is a no only once the answers have been in
sight for a second (`QuestionCard`). Answered approvals and `ask` choices stay as
dimmed read-only `AnsweredQuestion` rows on `ChatMessage`.

**Artifacts.** Charts, SVG drawings, HTML pages, drafts and tables are blocks of an answer (`MarkdownBlock`,
`AnswerArtifact`). `ArtifactLibrary` offers those of finished answers to the panel and groups versions: same kind and name,
or a table that clearly goes on; when unsure, separate. `ArtifactWorkspace` is the panel's view.

- *Shut.* A page has no scripts, no network and no navigation: the policy and renamed tags in `ArtifactPage`, and a
  second time the rule list and delegates in `ShutPage`. Pressing a link would already look its address up, so
  `ArtifactPage.shut` takes every address out. A page can name its parts like what a script asks for
  (`<img name="querySelectorAll">`): that script asks nothing of the page directly, and nobody takes its word. `ShutPage` accepts
  a click, a key or VoiceOver only after a second look made another way (`ArtifactPage.look`, judged in Swift) found nothing;
  otherwise a picture of the page stands there with a sentence. `ShutPageChecks` proves it with a listener on this Mac and
  without a window, `ArtifactChecks` in the real view, each guard alone. Zoom, the ground for dark windows
  (`ArtifactPage.dress`) and measuring are Pippa's own scripts in a content world of their own.
- *Saved as SVG or HTML*, a file has none of these guards. `CleanMarkup` reads it as a tree and writes it anew from lists of
  allowed elements and attributes; never patch its text. A style goes in word for word or there is no file: a comment, an
  escaped letter, a rule with "@" or a function that takes any address but `url(#id)` ends it (`CleanMarkup.css`). A drawing
  it cannot read, or whose file would show less than Pippa does (animations, HTML inside it, any element it does not know),
  is not offered as SVG; words and shapes are counted once more in the source and in the file. A page with such a style
  leaves as a picture, PDF or Word. `ShutPageChecks` opens thousands of random styles in a browser.
- *Tables.* `ColumnReader` is the one reader for the screen, `LiveTable` and Excel. A cell is a number only as a whole: sign,
  currency, number, currency or unit, or "25,– €" (`CellValue`). A column has one way to write numbers, that of the answer's
  language (`NumberConvention`); the other one counts only where a cell is impossible in the first and every cell is possible in
  it. "1,759 €" in a German answer is 1.759. In Excel a column is all numbers or all text; "24.12" and "1.10" are text.
- *Sums.* The person chooses the column and so decides what its sum means; there are no lists of words. Every filled cell needs
  the same currency or unit, else the line names the first that does not fit. Per cents, days and times are never added.
  A row is a total by arithmetic alone, when the last row is one too; where a row could be one or not, there is no sum. The line
  always says how many rows are in it. `TableSumChecks` is one list of columns with what they show: add to it, not to the rules.
- *A finished table is read once*: `MarkdownRender` and `RenderedTable` keep what they read until the answer changes.
  `--check-artifacts reading` counts it.
- *While a table grows*, a word costs the cell it is in: `RenderedTable` keeps its finished rows, and only the columns in
  sight are laid out. `--check-artifacts speed` holds this under 8 ms.
- *What the person changes* changes the answer's text, so there is one text for the screen, the island, Copy, exports and a
  hand-over: a tick (`MarkdownBlock.tick`) and a corrected draft (`MarkdownBlock.replaceDraft`). `DraftEdit` keeps the first
  wording for Show Original, `ChatMessage.known` the text Pi knows; each question tells Pi the difference
  (`AnswerChanges`) until it has answered one (`ChatModel.told`). An online AI without Mac access gets only typed words. An
  answer still being written takes neither, and does not open in the panel. What is typed is on disk once the typing pauses
  or the conversation is left (`ChatModel.saveSoon`). Ask Again asks first when such work would go, or Undo for what the
  answer changed on the Mac (`ChatModel.keepsChanges`, as for an edit). **Add to Reminders** runs `reminder_add`'s writer
  with its journal, receipts and Undo.
- *Export.* `ArtifactExport` paints drawings with the same shut web view, always on a light ground, and hands them to the
  document writers as finished pictures (`DocumentPicture`); tables stay tables.

**Concurrency and follow-ups (`ChatModel`).** The composer's **Make one PDF** action (`PippaMCPService.makePDF`) runs in its
own `PippaMCPTurns` alongside an active answer. Other conversations can queue one pending message while Pippa answers
elsewhere; on dequeue, Pippa re-verifies settings, sharing rules and destination before sending. Mid-turn follow-ups
coalesce rapid bursts (250 ms) and send immediately when an approval card is open, cancelling open approval cards once Pi
accepts the follow-up.

**The day (`PippaCore/Proactivity/Today`).** `DayModel` keeps the start page's day while the page is on screen. It reads
through `DaySource` (which can't ask for a permission) off the main thread and turns the facts into at most five lines
(`Day.make`, pure code). It looks again on EventKit's change notice, at midnight, after sleep and when the clock changes; in
between it holds one wake-up, for the next moment a line changes. Clock, calendar, source and notification centers are
injected, so `TodayChecks` runs it without a calendar. `TodayModel` wires it to the app and does nothing before `start()`,
which only `AppDelegate` calls: snapshots, checks and `--ask` never read a day and never count a question. The day
suggests one question, which never holds a word from an event; `MeetingLink` decides what **Join** may open, and `Agenda`
which line gets the accent: never because of a stranger's link. `LearnedQuestions` counts repeated
questions as keyed digests; `QuestionDigest.normalize` decides which wordings are the same question. `MorningDesk` holds For
You's item in hand, its keys and Undo (`ProactiveMatterStore.applyUndoable` and `undo`).

**Pippa's extensions (`runtime/pippa-tools`).**

- Locked PDFs (`DocumentPasswords`): no tool takes a password. `read_document` and `prepare_files` find the lock, the app
  asks on its own card (`PiUIRequest` method `password`, answered with `PiUIResponse.secret`, which is never written to
  Pi) and the result only says `password_needed` when the card was closed. Saved entries: Keychain service
  `de.pippa.document-passwords`. Pi's `read` hands a locked PDF to `read_document`. Tasks in the background never open one.
- `pippa-tools.ts`: `search_files` (`search.mjs`; content, file name and folder search in the home folder and iCloud
  Drive, newest first; an empty result never proves absence and says to search once more with other words), `ask`
  (`ask.ts`; one question with 2-4 choices shown as direct selectable rows plus an inline free-text field in the chat
  and on Pippa Island through Pi's `select`/`input`; a closed card or a run without the app tells the model to
  go on with the most likely reading and name it; `--ask` declines it, so it ends as `needs_input`), `list_folder` (`list-folder.ts`), `move_files`
  (`files.ts`; never overwrites; up to 1,000 renames from a list; the Trash through `/usr/bin/trash`). It also shortens the parameter texts of Pi's
  built-in tools and caps each result to the context window (`budget.ts`), and wraps `bash` in a macOS sandbox
  (`shell.ts`). Without Apple's developer tools (`xcode-select -p`), `/usr/bin/python3`, `git`, `make` and the other
  placeholders that would open the install dialog are refused before a command starts and denied in the profile.
  `node` is there on every Mac: the app puts the folder of the Node Pi runs on first on Pi's PATH
  (`PiInstaller.baseEnvironment`), and a script in it gets what any command gets. A command can end only programs it
  started itself: a signal opens the debugger of any Node, Pi's own included, and from there a script allowed online
  could run code outside the sandbox.
  Without a yes a command writes in the working folder, in `$TMPDIR/pippa-shell` (its own TMPDIR and cache folder) and
  in `/tmp`, nowhere else. Everything else that a command could write is loaded or run by something outside the
  sandbox: the Mac's temporary folder (Pi's compiled extensions in `jiti/`, Node's `node-compile-cache/`, `xcrun_db`,
  what the app shares or downloads), `~/Library/Caches` and `~/.cache` (Python bytecode, pip, uv, Pippa's results),
  and the folder of Homebrew with the programs a Terminal starts. Pi keeps its caches: without them its start takes
  2.4 instead of 0.8 seconds. In `/tmp` the names of those two caches are shut, for a Pi or Node started without
  TMPDIR. The working folder itself was tried with extensions, settings, skills, an MCP server, `node_modules` and
  `.env` of its own: nothing of it runs at Pi's start. launchd takes no job from inside the sandbox, `launchctl` is
  shut all the same. Where no yes opens anything, nobody is asked, and `brew install` is refused before the question
  about the internet. What a yes for the person's files opens includes a `node_modules` in the home folder and a
  Pippa.app that lies there instead of in Applications.
  A PDF or Word text too long for one result comes back from `read` as notes on the whole document, taken part by
  part by the model and kept per document in `PIPPA_DIGEST_DIR` (`digest.ts`).
- `written.ts`: what becomes of a text `write` or `edit` saves. It is saved whole or not at all, so a full disk leaves
  the old version: into a copy beside the file (mode, rules, tags and dates come along), which then takes its name.
  Where the copy or the change of names is refused, or the file is somebody else's, it is written in place; if that
  breaks off, the result says that the file is damaged and that Undo brings the old version back. The result of the tool
  says in one line whether a program holds: `node --check` for `.js`, `.mjs` and `.cjs`, `JSON.parse`, `bash -n`;
  nothing of it runs. An `.html` page goes to the app (`pippa/check_page` on the MCP server, which is no tool and is
  listed to nobody), and `PageCheck` in PippaCore opens it in no window with its scripts on. A second after it has
  loaded, the line names uncaught errors and `console.error` with their line in the file, says whether the picture of
  the page is more than one color, and names what the page wanted to load, films and sounds too. An empty page is looked
  at again for up to four seconds, with its animations brought to their end; that it stays empty is said, but never as a
  mistake. A page that has not come to an end after 6 seconds is named, and every page is ended with its process. WebGL
  does not show in such a picture, so the line says that this was not checked. The words of the page stand in quotation
  marks, short, and are marked as data. Three guards shut the page in: its own policy, WebKit's switches (no calls, no
  early connections, no speech, no camera, no clipboard) and a proxy that does not exist; the navigation delegate
  refuses every other page. What the switches take away, and what only a person can give (an answer to `prompt` or
  `confirm`, a film that plays), is replaced by a refusal, which is named and not counted as an error. The switches and
  the end of the process have no public name in WebKit; where one is missing, the line is "Not checked". The line never
  changes what was saved. A page or script of 1,000 characters to 1 MB that could not be saved waits in a folder of its
  own in `pi-work/unsaved` for a week, and the error names the file for `move_files`, which makes the folder it belongs
  in; over a file that stays as it is, it names a free name beside it. A `write` without `path` ends in
  `prepareArguments`, before any guard or backup: a page or script waits there too, named after its `<title>` or its
  kind, and the error has the whole `move_files` call, to Downloads when the call names no place. Any other text gets
  Pi's own error. Old ones are deleted from inside the shell's sandbox, so a link in that place leads to nothing.
  Nothing is kept that has a word for a secret or a run of 20 letters and digits in it, and no other kind of file: no
  rule tells a letter from a list of passwords.
  An answer that reaches the model's output limit in the middle of a call goes on once by itself (`goOnAfterCut`): the
  half call never runs and leaves the conversation, and the AI reads that it was cut and how many characters fit. oMLX
  keeps a half call back, so it is known only by its tokens: far more than the words and thoughts that arrived. The entry
  `pippa-cut-off` tells the app, which shows a step meanwhile, and after a second cut a sentence with a way on.
- `protected.ts` and native `ProtectedPaths` keep app settings, account configuration and sessions out of model-facing
  filesystem tools. The working-directory exception is tied to its original entry; the shell receives an explicit
  environment without provider keys, MCP tokens or SSH-agent variables such as `SSH_AUTH_SOCK`; commands that need
  an independently authenticated CLI do not inherit those credentials. `transport.ts` refuses redirects for fetch
  requests carrying a body.
- `pippa-assist.ts` keeps a small local model on track: it stops identical repeated calls, sends documents that Pi's
  `read` would return as bytes to `read_document` (`document.ts`). The guarded file tools keep a backup of the same canonical target they change.
- `pippa-memory.ts`: "what Pippa knows about you", one fact per line in `memory.md` (`PIPPA_MEMORY_FILE`), added to the
  system prompt as its own section. `remember` refuses account, card, ID, tax and phone numbers and passwords. The end of a
  refusal for a number names its kind (`[vault:iban]`), and the app offers to open the Vault with it (`VaultPage.offer`).
- `vault.ts` refuses the Vault's placeholder in every tool of this process; see **Vault** below.
- `pippa-mcp.ts` registers the app's MCP server for this Pi session with `pi.registerMcpServer`, from `PIPPA_MCP_URL`
  and `PIPPA_MCP_TOKEN` (loopback only, a new key per Pi process, removed from `process.env` afterwards). Nothing is
  written to `~/.pi/agent/mcp.json`, so the terminal Pi never sees the server.

**MCP server (`app/Sources/PippaCore/MCP`).** Streamable HTTP on 127.0.0.1 inside the app (`PippaMCPServer`). Readers
are dispatched in `PippaMCPTools.swift`, one file per app (`PippaMCPCalendarReaders`, `PippaMCPMailReaders`,
`PippaMCPPhotoReaders`, `PippaMCPFrontReaders`), with `read_document` in `PippaMCPTurn.swift` (text recognition for
scans). `mail_search` with `read_status: unanswered` returns inbox mails of the last 14 days that were not answered (Mail's replied
flag, later replies in Sent; `MailWaiting`), and the card under an answer keeps only the mails the answer names
(`MailCard.focused`). With a `query` and no `mailbox` it searches every folder (`MailEveryFolder`): one pass per account
(`searchFolders`), each mail once by Mail id and Message-ID. A folder of more than 20,000 mails is
searched after all others through `MailHeaderCache`: whole columns (ids, senders, subjects, dates) read once and kept in
memory, later only the ids and what is new. Every folder that could not be searched is named in the result, which is then
not `complete`. To script Mail from a probe, run `NSApplication`, not `dispatchMain()`: without an app loop some of Mail's
answers never arrive and calls run into their timeout. Without a `query` it reads the inbox. `mail_search` selects the newest matches before applying its limit and returns each message's `message_id`;
`mail_read` opens the exact message by `message_id`, preserves inline document attachments, reports unsaved attachment
occurrences, and feeds an openable `message://` source chip. Writers are dispatched in `PippaMCPWrite.swift`, one file
per tool (`PippaMCPCalendarAdd`, `PippaMCPReminderAdd`, `PippaMCPMailDraft`; only during an answer). `prepare_files`
(`PippaMCPFilePreparation.swift`) puts ordered photos and PDFs into one verified PDF, optionally aimed at a size limit.

`calendar_read` takes a `period`, a `query` or both (`CalendarSearch`): every word must be in the title, place, notes,
organizer or attendees, whatever its case and accents. Without a period it looks a year back and two years ahead (EventKit
answers for at most four years at once) and keeps of a repeating event only the last date and the next two; the result
says so. More than 60 hits: the nearest to today, `truncated` is true. `calendar_add` takes `alert`, minutes before the
start. It cannot make repeating events: their Undo would have to delete a whole series.

**Vault (`app/Sources/PippaCore/Vault`).** Private details in the Keychain (service `de.pippa.vault`; name and kind are attributes,
so listing reads no value). Two rules, each in one place:

- *A page hands no number of the Vault to an AI.* `VaultFilter.page` (text in, text out) runs on the whole page before `browse` cuts it into
  parts (`seen` in `PippaMCPBrowser.swift`), names of downloads included; the file keeps its name, and `BrowserDownloads.realPath` leads from
  the path the AI reads to it. Cards show the page as it is. Nothing else passes the filter: letters, mails, files, other
  tools and Pi's requests stay as they are. It replaces every number that has the length of one in the Vault, letters and digits in
  the same places and the same first half (without the check digits of an IBAN) with `[private]`. The second half never decides
  anything. Counting equal places wherever they are would let a page set known digits wrong and try the others one at a time;
  `VaultChecks` does exactly that. There is one pattern for an entry (`VaultKind.pattern`), because an entry holds one thing:
  `VaultKind.isOneNumber` refuses a word, a date or a second number when it is saved. An address is decoded until it no longer changes, five
  times at most. While the
  Keychain does not answer, `pageByShape` takes out every long number instead.
- *A value leaves only through a field.* The AI writes `{{vault:Name}}` as the text of a field in `browse` (`fill` or `form`);
  anywhere else it is refused. `Vault+Browse.swift` shows one card and unlocks once per answer (`VaultUnlocking`). The card is a
  promise about the values it showed: when an entry has changed since, nothing is typed. A form that sends elsewhere, or unencrypted from an
  encrypted page, is refused. Until the page is left, `BrowserSnapshot.filledIn` names the entries in it, and a card for something kept back
  says so. Right before typing, the page script checks that the field is the one on the card and in sight
  (`BrowserFormField.isPrivate`, `isInSight` in `WKBrowserSession.actionScript`). The names come with a page that has fields (`vault`),
  so the tool list did not grow. The card offers no longer yes and none covers it. After the filling "Allow on <host> for This
  Answer" is over. A `submit` in the same call is not pressed: `filled` tells the AI that the button is a step of its own.

Checks, picture runs and `PIPPA_DEMO=1` use a Vault in memory and never reach the Keychain or Touch ID (`Vault.shared`).

**Web access (`runtime/pippa-web`).** `index.ts` loads the pinned `pi-web-access` with Pippa's settings in
`<Application Support>/Pippa/pi-web` (`PIPPA_WEB_DIR`): DuckDuckGo only, no switch to another signed-in provider. The
person's own `~/.pi` web settings are never read or changed. The first search of a conversation asks the person; the OK holds until a new conversation (`session_start`).

**Local model.** One model, Ornith 1.5 9B (MLX 4-bit), the only entry in
`app/Sources/PippaCore/Resources/catalog.json`. `ModelSelector` (`Models.swift`) only decides whether it fits: Apple
silicon with 16 GB or more, 32K context from 24 GB, 16K on 16 GB. `OMLXServer` runs oMLX from the Python runtime
(`MLXRuntime`, manifest `Resources/mlx-runtime.json`, built by `scripts/build-mlx-runtime.sh`; the published archive
with oMLX's native kernels comes from `.github/workflows/mlx-runtime.yml`) on a fixed loopback port
with a key file; oMLX unloads the model by itself after an idle timeout. Runtime and model are downloaded only after
consent (`ModelDownloader`: resumable, SHA256-verified, free space checked first), or the model is cloned from oMLX's
or Hugging Face's folders (`ExistingModels.swift`, `ModelDownloader+Adopt.swift`). A catalog model is pinned with
`scripts/pin-model.sh <catalog-key> <hf-repo> [<file>]`; `build-app.sh` refuses an unpinned model
(`scripts/check-default-models.py`). When Hugging Face fails, `ModelDownloader` falls back to the catalog's `mirror`
on GitHub releases (each failed attempt switches source, the 8 attempts are shared, the `.part` file carries over);
`scripts/mirror-model.sh <catalog-key> [--dry-run]` publishes that mirror from verified local files. See
[Pippa's local AI](models.md).

**Setup (`app/Sources/PippaCore/PiSetup`).** `PiInstaller` copies the bundled Pi payload into Pi's managed layout
(`~/.pi/agent/install/releases/<version>`), puts Node under `~/.local/share/pi-node` and writes the `pippa-local`
provider into `models.json`; one file per step (`PiInstaller+Detect`, `+Release`, `+Layout`, `+Model`, `+ModelsJSON`,
`+Launch`, `+TerminalExtension`). Preparation and publication share a lock so setup and a first question cannot race,
and incomplete installations owned by Pippa are repaired from the bundled payload while foreign installations stay
untouched. `PiLocalServer` plans the oMLX server for it, `PiModelTuning` sets thinking and
compaction per model in Pi's `settings.json`. See [Updating Pi](updating-pi.md).

**Online AI.** `PiProviderSettings` presents the bundled Pi’s provider catalog and authentication methods through
`PiProviderClient` and `runtime/pippa-auth/pi-providers.mjs`. The helper uses public `ModelRuntime` APIs; interactive
prompts are correlated JSONL over stdin/stdout. Credentials stay in Pi’s credential store and routing persists only
provider/model metadata (`InferenceSettings.piModel`). `PiSession` passes the selected provider/model directly to Pi.
Provider setup and online chat do not require a local model download. Before sign-in, `OnlineSetupSheet` shows a short
3-step data-flow summary (`OnlineDataFlowStrip`). When a provider catalog names a `defaultModel`, Pippa places it first
with a **Recommended** badge (`PiProvider.orderedModels()`), while activation still requires an explicit **Use [provider]**
click. `pi-providers.mjs` also reports each model's `supportedEfforts`, and `PiModelTuning` defaults reasoning-capable
online models to `medium` in Pi's `settings.json` unless a per-model or global default effort is already configured.
Browser, device-code, API-key, optional text,
secret, and select prompts use the same bridge. Pi owns credential refresh and provider-specific behavior.

Older `subscriptionModel` settings map to Pi’s `openai` provider. Existing Keychain connections retain their old
`pippa-online` route until the person chooses a Pi provider; their keys are not silently migrated. The compatibility
form appears only for existing connections. Online activation always requires an explicit **Use [provider]** action.

**Terminal autostart (`runtime/pippa-local-server`).** Installed as `~/.pi/agent/extensions/pippa-local-server`. When
the terminal `pi` uses provider `pippa-local` and nothing answers, it starts the oMLX server through a detached
supervisor from the app's launch file (`pippa-local-server.json`). One lock file (`local-server.lock`) keeps app and
terminal from running two.

**Skills (`runtime/pippa-skills`).** One Pi skill per folder (`SKILL.md`), in German, bundled and loaded with
`--skill`. `PIPPA_SKILLS_DIR` overrides the folder for development.

## Repository layout

| Path | Contents |
|---|---|
| `app/Sources/Pippa` | The app: Dock/app menus, menu bar symbol, Pippa Island, chat window, settings, first-run card, hotkey, Sparkle updates, `PiSession`, `Pippa --ask` |
| `app/Sources/PippaCore` | Model catalog and download, runtime download, oMLX server, Pi installer, MCP server, Mail/Calendar/Reminders/Photos readers and writers, PDF building, journal |
| `app/Sources/PiRPC` | Starts Pi with Pippa's flags, speaks JSON lines over stdin and stdout, turns tool events into receipts |
| `app/Sources/PippaChecks` | Checks without a model |
| `app/Sources/PiRPCChecks` | RPC lifecycle and receipts against a fake Pi process |
| `app/Sources/PippaUpdateProbe` | Probe for a real Sparkle update through a loopback feed |
| `app/Packaging` | `Info.plist` and its translations, entitlements, icon generator, pinned Node, Pi, fd and rg; `mlx-runtime/` (the runtime builder's lock files: dependencies, build tools) |
| `runtime/` | Pi extensions (`pippa-tools`), web access (`pippa-web`), provider discovery/sign-in bridge (`pippa-auth`), terminal autostart (`pippa-local-server`), skills (`pippa-skills`) |
| `scripts/` | Build, verify, DMG, release and check scripts |
| `site/` | Static website, German and English, no build step |
| `docs/` | This guide, user docs, [plan](pippa-next-architecture.md), [tasks](pippa-next-tasks.md), [roadmap](ROADMAP.md), [archive](archive/) |

## Requirements

Apple silicon Mac, macOS 26.2 or later, Command Line Tools with Swift 6 (`xcode-select --install`). Xcode is not needed, which is why checks run as executables instead of XCTest. Node 22.19 or later for the
runtime tests. The app ships its own pinned Node (`app/Packaging/node-release.json`) and Pi release
(`app/Packaging/pi-release`); users need neither Terminal nor npm.

## Build, verify, package

```sh
scripts/build-app.sh      # dist/Pippa.app (arm64); ad-hoc signed without PIPPA_SIGN_IDENTITY
scripts/verify-app.sh     # signature, entitlements, helpers, Pi payload, permission texts, runtime probe
scripts/make-dmg.sh       # dist/Pippa.dmg
```

`build-app.sh` runs a release `swift build`, fills `Contents/Info.plist` from `app/Packaging/Info.plist` (version from
`Pippa.version` in `PippaCore.swift`), copies the SwiftPM resources and the Info.plist translations, draws the icon
(`app/Packaging/make-icon.swift`), adds fd and rg (`search-tools.json`, SHA256-verified, cached in
`~/Library/Caches/pippa-build`), bundles Node and web access (`bundle-web.sh`), the Pi install payload
(`bundle-pi-payload.sh`), the skills, the sign-in helper and the extension sources Pi loads from
`runtime/pippa-tools` (without tests), and signs everything from the inside out. The oMLX runtime and the model are
not in the app; `scripts/build-mlx-runtime.sh` builds the runtime archive that setup downloads.

| Variable | Effect |
|---|---|
| `PIPPA_SIGN_IDENTITY` | `Developer ID Application: Name (TEAMID)`; without it signing is ad hoc |
| `PIPPA_NOTARY_PROFILE` | Keychain profile for `xcrun notarytool`; without it `make-dmg.sh` does not notarize |
| `PIPPA_SKIP_BUILD=1` | Package the existing release build |
| `PIPPA_CACHE` | Download cache (default `~/Library/Caches/pippa-build`) |
| `PIPPA_BUILD_JOBS` | Parallel compile jobs (default: cores minus two) |
| `PIPPA_ALLOW_UNPINNED=1` | Local test builds only: allow an unpinned default model |
| `PIPPA_DMG_LAYOUT` | Finder window layout in the DMG: unset only when the Terminal may already control Finder, `1` try and let macOS ask, `0` skip |
| `PIPPA_REQUIRE_DISTRIBUTION=1` | Developer ID, notarization and Gatekeeper become mandatory (`release.sh` sets it) |

`verify-app.sh` takes `--verify-runtime` (the default) or `--no-runtime`. The runtime probe runs
`Pippa --verify-runtime` in the unmodified signed bundle (`BundleVerification.swift`) and loads no user data.

**Signing and entitlements.** Pippa runs without the App Sandbox because a sandboxed app cannot set up and start Pi in
the home folder. `Pippa.entitlements` holds only Hardened Runtime rights; `Node.entitlements` adds JIT and turns
library validation off, because the terminal Pi loads add-ons the person installs. fd, rg and esbuild
carry no entitlements. With a Developer ID all code is signed with one team ID; ad-hoc builds run without Hardened
Runtime. `verify-app.sh` asserts all of this. An ad-hoc build runs on your own Mac; elsewhere macOS asks for *System
Settings → Privacy & Security → Open Anyway*. With a Developer ID and a notary profile (`xcrun notarytool
store-credentials …`), `make-dmg.sh` signs, notarizes and staples the DMG.

## Checks

```sh
swift build --package-path app                                          # all targets
swift run --package-path app PippaChecks                                # native checks, no model
swift run --package-path app PiRPCChecks                                # RPC lifecycle against a fake Pi process
python3 scripts/check-strings.py                                        # every UI text in en and de
python3 scripts/check-default-models.py                                 # the catalog model is pinned
python3 -m unittest discover -s scripts/tests -p 'test_*.py'            # release and fixture scripts
node --experimental-strip-types --test $(ls runtime/pippa-tools/*.test.mjs | grep -v /real-pi-)  # extensions, no Pi needed
PIPPA_PI_CLI=<pi>/dist/bundle/cli.js node --experimental-strip-types --test runtime/pippa-tools/real-pi-online.test.mjs  # online route, real Pi, scripted provider
PIPPA_PI_CLI=<pi>/dist/bundle/cli.js node --experimental-strip-types --test runtime/pippa-tools/real-pi-retry.test.mjs   # scripted 429s: Pi waits and the answer finishes
PIPPA_PI_CLI=<pi>/dist/bundle/cli.js node --experimental-strip-types --test runtime/pippa-tools/real-pi-codemode.test.mjs  # codemode scripts keep the hooks and gates
node --test runtime/pippa-auth/*.test.mjs                               # Provider/login bridge, turn preparation with the bundled Pi (no network)
node --experimental-strip-types --test runtime/pippa-local-server/test/autostart.test.mjs   # terminal autostart, fake server
scripts/check-downloads.sh                                              # downloader fixtures; build PippaChecks first
scripts/while-away.sh app/.build/debug/Pippa --check-approvals        # questions, conversation files, the side panel, the keyboard, answers, the browser, the start page and For You, no window on screen
scripts/while-away.sh app/.build/debug/Pippa --check-answers [turns|asking|window]    # the part of it about answers: words arriving, selection, next steps, editing; asking: a question in the middle of an answer, and what stands at its end; turns: what an edit, a quit, another AI or a correction must not lose
scripts/while-away.sh app/.build/debug/Pippa --bench-answer           # main-thread time and lag of an arriving answer, three recorded patterns
PIPPA_KEYBOARD_CHECKS=1 scripts/while-away.sh app/.build/debug/Pippa --check-approvals        # only ⌘K, @, /, what may leave the Mac, deleting with Undo
scripts/while-away.sh app/.build/debug/Pippa --check-artifacts [files|guards|dark|work|panel|answers|room|speed|reading|list|questions|reminders]    # its artifact part alone (list: beside a wide conversation list; questions: one that comes under the panel); PIPPA_ARTIFACT_PICTURES=<folder> keeps the pictures
PIPPA_TASK_CHECKS=1 app/.build/debug/PippaChecks                        # only tasks: the store, no call twice, what a yes is worth
scripts/bundle-pi-payload.sh .build/pi-payload --with-node && .build/pi-payload/bin/node scripts/check-tasks.mjs [name …]  # tasks killed, restarted, stopped and without their AI: real engine and Pi, scripted model, no window; browser*: a task in the browser on invented pages
PIPPA_PAGE_CHECK_CHECKS=1 app/.build/debug/PippaChecks                  # only the look at a page the AI has written: what it finds, each guard alone, nothing leaves the page
scripts/while-away.sh app/.build/debug/Pippa --check-browser          # only the browser part of it: invented and hostile pages, no network, and filling in from the Vault
PIPPA_VAULT_CHECKS=1 app/.build/debug/PippaChecks                       # only the Vault: the filter, every road out of a page, each way a filling can go wrong
app/.build/debug/Pippa --snapshot <folder>                              # sample windows as PNGs, no system glass
PIPPA_TODAY_CHECKS=1 app/.build/debug/Pippa --check-approvals           # only the start page and For You; the same switch works for PippaChecks
PIPPA_SETTINGS_CHECKS=1 scripts/while-away.sh app/.build/debug/Pippa --check-approvals        # only what the Settings pages say and offer
PIPPA_ACCESSIBILITY_CHECKS=1 scripts/while-away.sh app/.build/debug/Pippa --check-approvals   # only what VoiceOver finds on every main screen, contrast, and what is said aloud
PIPPA_SNAPSHOT_LIVE=1 app/.build/debug/Pippa --snapshot <folder>        # the same, drawn by the window server with Liquid Glass
PIPPA_SNAPSHOT_ONLY=answers,panel app/.build/debug/Pippa --snapshot <folder>  # only these areas, or scenes whose name starts like this
node scripts/check-site.cjs                                             # website content and behavior
```

### How an answer is shown

Chunks from Pi go to `ChatModel` without a redraw of the window (`quietly`, `wordsGrew`). `AnswerFlow` reads them 30 times
a second, `AnswerReveal` and `AnswerPace` (`PippaCore/Markdown`) decide how many whole words are shown next, and
`MarkdownTail` closes what is still open, so a half-typed link or bold word never shows its signs. Paragraphs, lists and
quotes are one `NSTextStorage` per run (`AnswerTextView`): a new word is appended, nothing above it is laid out again.
Tables, code and artifacts are SwiftUI hosts between those texts (`AnswerBody`). `ReadingPlace` holds the one rule about
scrolling: the end is followed until the reader moves up. While a question is open the running answer reserves no room,
so the card stands right under the line with the work; the words after it first fill the room it leaves. The limits are
4 ms of main thread per update on average at 10,000 characters and 300 ms behind; `--bench-answer` prints both and fails
above them. Run it on a quiet Mac: with other builds running, the same build measured two to three times as much.
`PIPPA_BENCH_PATTERN=0` to `3` runs one pattern.

`AnswerNextSteps` turns cards, receipts and checked dates into at most three steps; `FollowUpQuestions` checks what
Apple's on-device model proposes on top. Neither adds a word to Pi's prompt. A step that changes something goes into the
message field, never out by itself. Its words are Pippa's own with at most a day in them; the sentence, the question or the
mail goes along as a chip, so an online AI without Mac access gets it only through the review, also at a later Send. A
reminder needs a sentence that itself says the person must do it ("du musst", "you have to"; `AnswerNextSteps.duty`) by one
future day that Pippa read, and none for that day made in the conversation, also in a turn that was replaced since
(`Conversation.madeBefore`); in doubt there is none. Steps are judged again at the click (`ChatModel.stillOffers`), by the
AI chosen then.

There is one way to replace a turn (`ChatModel+Edit.swift`): editing a question, and Ask Again, which is an edit with the
same words. It takes the old question and all below it out of the window, not off the disk. Until the new answer has a word
or a step, `save` writes the conversation with the old turn, and Pi's sessions that know the old question wait in
`deleted-conversations/<old question>/edited`, with what stood before it in their place (`ConversationStore.holdSessions`).
Then the new conversation is saved and the folder goes. When nothing comes, the person presses Stop or Pippa ends before,
the old turn is back. At the next launch the folder counts only while the conversation on disk still shows the old question
and nothing asked since; otherwise it goes to the Trash. Ticks, corrections and Undo that a replaced question had told Pi
(`ChatMessage.told`) are told again with the next one. After Stop, nothing that still comes in changes the conversation.

### Sample windows

`Pippa --snapshot` draws the scenes of every area in `Snapshots.areas` (`app/Sources/Pippa/App/Snapshots.swift`) in light
and dark. A new area is one file, `Snapshots+<Area>.swift` with a `SnapshotArea`, and one line in that list. Pictures
without the window server lack glass and some system controls (search field, toolbar symbols), so judge color, contrast
and motion in live mode. Live mode needs the display to be on, and only one live run works at a time.

German pictures need an app bundle: the bare build has no list of languages, so macOS ignores `-AppleLanguages` and the
pictures come out in English. Pack a throwaway bundle the way `scripts/render-app-pictures.sh` does (its `Info.plist` names
`en` and `de` in `CFBundleLocalizations`, its own bundle ID keeps it away from the installed Pippa), then:

```bash
scripts/while-away.sh <bundle>/Contents/MacOS/Pippa --snapshot <folder> -AppleLanguages "(de)" -AppleLocale de_DE
```

`PIPPA_SNAPSHOT_ONLY` and `--snapshot-island` work the same way. Several processes may draw side by side, each into its own
folder.

### Headless evidence and the memory experiment

`Pippa --ask "question"` uses existing permissions and declines Pi's interactive questions. Grant native access in
Pippa's window first if needed. Every completed invocation ends with one standalone line:

```text
PIPPA_ASK_RESULT {"status":"completed"}
```

Statuses and exit codes are `completed` (0), `failed` (1), `needs_access` (2), and `needs_input` (3). A tool failure
or an answer cut off by the output limit keeps the run failed even if the model later answers, unless the AI went on by
itself after a call that was cut (`goOnAfterCut`). `completed` describes
execution only: verify the answer, quoted sources, dates and any card/Undo behavior separately. The existing
unsupported-date warning remains.

`scripts/quality/run-acceptance.py` collects local evidence for all five
[acceptance tasks](pippa-next-architecture.md#acceptance). Its `--help` describes a JSON manifest containing an app
binary and case entries such as `{"id": 1, "argv": ["--ask", "your test question"]}`. Arguments are passed literally.
Keep manifests with personal questions and transcripts outside the repository or under ignored `.build/`.

```sh
# Preview configured tasks; nothing runs by default.
python3 scripts/quality/run-acceptance.py --manifest .build/acceptance-cases.json
# Execute only the configured task once; the output directory must be new.
python3 scripts/quality/run-acceptance.py --manifest .build/acceptance-cases.json --only 1 --run --out .build/acceptance-run-1
```

Missing tasks stay `not_run`. Timeouts, access failures and missing terminal markers stay explicit; every answer
still needs review. The runner's own exit 0 means the report was written, not that acceptance passed. Reports and
transcripts use private file permissions. Timeouts stop process groups in the runner-created session; a process
that starts a different session can escape that cleanup. Do not repeat the calendar-write task merely to compare
timings. Run labels are supplied by the caller; the runner does not infer cold or warm model state.

The developer-only memory probe reads bounded metadata using existing grants, without a model or an index:

```sh
app/.build/debug/Pippa --memory-probe --from 2026-10-01 --to 2026-10-08
PIPPA_MEMORY_PROBE_CHECKS=1 swift run --package-path app --jobs 2 PippaChecks
```

Dates are inclusive/exclusive in the reported local time zone, with a maximum of 31 calendar days and 500 sampled
items per source. The JSON contains access states, visible totals, sample counts and timings, never titles, source
identifiers or coordinates. Photos includes visible photo/video assets and excludes hidden assets; undated assets
are not assigned to the window. Limited access and truncation are explicit. The OS fetch has no application timeout.
A bare development binary may lack the signed app's grants; `notDetermined` is not an empty library. Fixture checks
and aggregate coverage measurements do not establish that a recall feature is useful. See [the 0.6 scope](plan-0.6.md).

`Pippa --mail-move-probe` and `Pippa --mail-send-probe` are developer-only and exist only in debug builds and builds
made with `PIPPA_PROBES=1 scripts/build-app.sh`; `release.sh` refuses that flag and `verify-app.sh` fails a
distribution build that contains them. The move probe works only in two folders named "Pippa Test A" and "Pippa Test
B" with copies of old inbox mails; the send probe sends one test mail to the account's own address (`--read-only`
stops at the unsent draft, `--inspect` only counts earlier test mails and open drafts). Both need a
Developer ID build started with `open -n dist/Pippa.app --args …`, so the app's own Mail permission applies. The move
probe has run on iCloud ([measurement](archive/measurements/pippa-1.0-mail-probe-2026-11-19.md)). Gmail and Exchange
are unchecked.

`Pippa --mail-sort-probe --account <name>` is built and started the same way and changes nothing in Mail: it reads
senders of the folders `mail_move` may target and sender, read and flagged status of the inbox, and prints only numbers
for the sender-history rule of [mail-sort.md](mail-sort.md) (proposals, held-back mails, a leave-one-out score).

`Pippa --mail-triage-probe` measures `MailTriage`, which judges a new mail and its attachments on this Mac (answer needed,
something to do, nothing); nothing in the app uses it yet. It is built and started the same way and only reads.
`--list <new file>` writes the 200 newest inbox mails into a file only its owner can read, to be marked by hand: `x` needed
a step, `!` a payment or a deadline. `--score <file>` judges exactly those mails as if they had just arrived and prints
numbers only: found, missed, false cards per day, mails not judged, model failures and times. The questions in
`MailTriage` were measured on 72 invented mails: 39 of 39 found with 10 false; with the owner's name in place of "the
owner" 8 false. Change them only with a new measurement.

**Against the real Pi.** `runtime/pippa-tools/real-pi-*.test.mjs`, `runtime/pippa-local-server/test/real-pi.test.mjs`
and the Pi-dependent parts of `shell.test.mjs` load the pinned Pi and are skipped without one. Point them at it with
`PIPPA_PI_CLI`:

```sh
mkdir -p .build/pi-release && cp app/Packaging/pi-release/package*.json .build/pi-release/
(cd .build/pi-release && npm ci --ignore-scripts)
export PIPPA_PI_CLI="$PWD/.build/pi-release/node_modules/@earendil-works/pi-coding-agent/dist/bundle/cli.js"
node --experimental-strip-types --test runtime/pippa-tools/*.test.mjs runtime/pippa-local-server/test/*.test.mjs
(cd runtime/pippa-web && npm ci --ignore-scripts && npm test)           # web access in the real Pi
```

The `real-pi-protected.test.mjs` and `real-pi-redirect.test.mjs` fixtures use synthetic files and loopback providers
to check protected paths, normal workspace operations, shell environment and redirect refusal. Native path checks
also run with `PIPPA_PROTECTED_PATH_CHECKS=1 swift run --package-path app PippaChecks`.

`MCPMailAccountChecks.swift` covers account-qualified snapshots, exact references, cancellation at native dispatch,
turn-scoped cards and byte-bounded Mail results. Mail search pages share a 100-preview turn budget. Account discovery
and mailbox-root classes were checked with a metadata-only run on a three-account Mac; actual message reads are
covered by synthetic readers and compiled AppleScripts, without reading real user mail in the development checks.

`scripts/bump-pi.sh <version>` runs these, `scripts/pi-rpc-smoke.mjs` and the installer checks against a new Pi release.

`PippaChecks` runs everything by default; `PIPPA_<AREA>_CHECKS=1` (see `app/Sources/PippaChecks/main.swift`) runs one
area only. Some areas need extra input: `PIPPA_SETUP_CHECKS=1` and `PIPPA_MCP_CHECKS=1` use a real payload from
`PIPPA_PI_PAYLOAD` (build one with `scripts/bundle-pi-payload.sh .build/pi-payload --with-node`). `PIPPA_PERF=1`
enables the slow speed checks; `PIPPA_OCR_FAST=1` uses the fast text recognizer.

**CI.** `.github/workflows/ci.yml` is the fast gate on pull requests and pushes to `main` (not for documentation-only
changes): string check, script tests, `swift build`, `PippaChecks`, `PiRPCChecks` and the runtime tests that don't need
the real Pi. `.github/workflows/heavy.yml` runs the real-Pi tests, the web access tests
and, if asked, an ad-hoc `Pippa.app` artifact; it runs only by hand (`workflow_dispatch`) and on release tags (`v*`).
`.github/workflows/pages.yml` checks `site/` and publishes it to GitHub Pages from `main`.

## Working with a real model

**Headless.** `Pippa --ask "…"` asks one question through the same `PiSession` path as the window and prints each tool
call, its result, the cards and the answer, then quits (`HeadlessAsk.swift`). It uses the person's real setup, Pi and
model, so run it with the AI already set up:

```sh
swift build --package-path app --product Pippa
app/.build/debug/Pippa --ask "What's on my calendar this week?"
dist/Pippa.app/Contents/MacOS/Pippa --ask "Find my lease and tell me the notice period"
```

`Pippa --make-pdf <files…>` runs the **Make one PDF** button's job (`prepare_files`, no model) and prints the result.

A debug build without a bundle loads the extensions and web access from this checkout's `runtime/`. macOS asks for
Calendar, Mail or Photos in the name of the process that runs it; a re-signed development copy asks again.

**Developer switches.** `PIPPA_PI_HOME` (a fake home for Pi's install and for Pippa's tools), `PIPPA_PI_PAYLOAD`, `PIPPA_PI_MODEL` (a model
id from `models.json` instead of the first), `PIPPA_PI_EXTENSIONS`, `PIPPA_PI_WEB`, `PIPPA_PI_MCP`, `PIPPA_SKILLS_DIR`,
`PIPPA_MLX_RUNTIME_DIR` (an unpacked oMLX runtime, used as it is), `PIPPA_MLX_RUNTIME_ARCHIVE` (install the runtime
from a local archive instead of the download; the hash is still checked), `PIPPA_HF_ENDPOINT` (another Hugging Face
endpoint), `PIPPA_TRASH_DIR` (a test folder instead of the real Trash), `PIPPA_LOG_DIR` and `PIPPA_RESULTS_DIR`.
`PI_CODING_AGENT_DIR` is passed through to Pi, so a test can keep `~/.pi` untouched.

**Clicking through the real app.** Pippa is a regular app with a Dock icon, app menus, and Command-Tab support.
The chat opens on launch; closing it keeps Pippa running, and clicking the Dock icon restores it. Pippa Island is
on unless switched off in Settings or the menu bar menu; an explicit saved preference is retained. For a clean first start, point Foundation at a fake home and Pi's setup at its own folder:
`open --env PIPPA_NO_MOVE=1 --env CFFIXED_USER_HOME=$PWD/.build/fakehome --env HOME=$PWD/.build/fakehome --env PIPPA_PI_HOME=$PWD/.build/fakehome dist/Pippa.app`.
Preferences (`io.github.tschnorpfeil.pippa`) still go to the real account through `cfprefsd`: export them first
(`defaults export io.github.tschnorpfeil.pippa ~/pippa-prefs.plist`) and import them afterwards. `PIPPA_NO_MOVE=1`
skips the "move to Applications" question (`AppMover`); debug builds ask only with `PIPPA_TRY_MOVE=1`.

**A trial copy next to the installed Pippa.** `scripts/make-trial.sh <folder> [<home with a finished setup>]` makes
`Pippa Trial.app` from `dist/Pippa.app`: its own name and bundle id, no updates, no entry in the Services menu, and
`<folder>/Home` as its home with conversations, settings, files and a Keychain of its own. With a second folder it takes
over that home's AI as a copy that needs no extra space, instead of downloading it. `PIPPA_PI_HOME` makes all of Pippa's tools treat that
folder as the home; files from elsewhere are read when they are given to her, the installed Pippa's data never. Quit the
installed Pippa while trying it: both would answer to Option-Space, and each loads its own AI.

**Synthetic test files.** `python3 scripts/create-usability-fixtures.py [<folder>] [--language en]` writes made-up
letters and invoices and a shareable ZIP (default `dist/Pippa-Testdateien`), so a tester never needs real data. It
refuses to overwrite an existing folder.

## Localization

English is the development language and the fallback; German is a full translation, chosen by the system language.
Only text a person sees is translated. German document analysis and the German skills stay German by design.

**Format.** Plain `.strings` files, not `.xcstrings`, because the build uses only the Command Line Tools.
`Package.swift` sets `defaultLocalization: "en"`. `<language>.lproj` folders inside a `.process` resource directory
become localized resources in `Bundle.module` and must not contain subfolders.

| Module | Call | Files |
|---|---|---|
| `PippaCore` | `L("…", table: "Core")` | `app/Sources/PippaCore/Resources/{en,de}.lproj/<Table>.strings` |
| `Pippa` | `T("…", table: "App")` | `app/Sources/Pippa/Localization/{en,de}.lproj/<Table>.strings` (`App`, `Settings`, `Views`, …; full list in `scripts/check-strings.py`) |
| App bundle | system | `app/Packaging/Localization/{en,de}.lproj/{InfoPlist,ServicesMenu}.strings`, copied by `build-app.sh` |

**Rules.**

- The key is the English text: `L("Nothing was changed.", table: "Core")`. A missing key shows the English key.
- Keys are plain string literals without interpolation; values go in as arguments:
  `T("Moved %lld files to %@", table: "Views", count, folderName)`. Use `%@` for text, `%lld` for `Int`.
- If German needs another word order, use positions in the German value: `"%2$@: %1$lld Dateien verschoben"`.
- Every key goes into both `en.lproj` and `de.lproj` of its table.
- In SwiftUI pass a `String`: `Text(T("Open", table: "Views"))`. Do not rely on `LocalizedStringKey` lookups.
- In the `Pippa` module a generic type parameter must not be called `T`; it would hide the function.
- No `.stringsdict`: write sentences that work for any number, or use separate keys for one and many.
- Tone: English is calm and plain (no "model", "token", "prompt", "agent"); German addresses the person as "du".

`python3 scripts/check-strings.py` (also in CI; `--verbose` for details) checks that every literal key is in `en` and
`de` of the right table, that both languages have the same keys and placeholders, that no key is left without a call,
and that the packaging strings match `Info.plist`.

## Releasing

```sh
PIPPA_SIGN_IDENTITY='Developer ID Application: … (TEAMID)' PIPPA_NOTARY_PROFILE=<profile> scripts/release.sh [tag]
```

Everything is local: no push, tag or GitHub release. The script requires a clean commit and the Sparkle EdDSA key in
the Keychain (account `ed25519`, or `PIPPA_SPARKLE_ACCOUNT`). It checks the public key against `SUPublicEDKey` in
`Info.plist`, runs `build-app.sh`, `make-dmg.sh` and `verify-app.sh` with `PIPPA_REQUIRE_DISTRIBUTION=1`, and writes
`dist/releases/<tag>/` (default `v<version>-<build>`) with the versioned DMG, a stable-name `Pippa.dmg`, `appcast.xml`
(`write-appcast.py`), `SHA256SUMS` and `commit.txt`. The DMG and `appcast.xml` go into the same GitHub release, because
the in-app update feed is `releases/latest/download/appcast.xml`. The release body is `docs/releases/<version>.md`, in
English only ([format](releases/README.md)). Without the Sparkle key, `PIPPA_NO_SPARKLE=1` still builds the signed,
notarized DMG; its `appcast.xml` names the new version without a download. Never attach an older release's
`appcast.xml`.

**Update key.** Run once on the Mac that builds releases:

```sh
swift package --package-path app resolve
app/.build/artifacts/sparkle/Sparkle/bin/generate_keys             # creates the key in the login Keychain, or shows it
app/.build/artifacts/sparkle/Sparkle/bin/generate_keys -x pippa-update-key.txt   # backup: into the password manager, then delete
```

The printed public key goes into `SUPublicEDKey` in `app/Packaging/Info.plist`. Keep `SUVerifyUpdateBeforeExtraction`
on: it lets a new key take over from an old one for a DMG signed by the same team.

**Updates.** Sparkle 2.10.0 is pinned exactly. Pippa checks daily, downloads in the background and installs on quit or
after a while without input. To test a real update from an installed build without touching it:

```sh
PIPPA_PROBE_AUTOMATIC=1 PIPPA_SIGN_IDENTITY=… scripts/prepare-update-probe.sh /Applications/Pippa.app dist/releases/<tag>
python3 -m http.server 18765 --bind 127.0.0.1 --directory dist/update-probe/feed
open -n "dist/update-probe/Pippa Updateprobe.app"
```

The result is in `dist/update-probe/events.log` (`UPDATE INSTALLED`). Sparkle records its check state in the host's
defaults domain, so back up that preferences file first.

**Pi.** Move to a new Pi release with `scripts/bump-pi.sh <version>`; see [Updating Pi](updating-pi.md).

## Where Pippa keeps things

| What | Where |
|---|---|
| Conversations (`conversations/`), deleted ones while Undo works, then in the Trash, and Pi's sessions from before an edited question until its answer begins (`deleted-conversations/`), Pi sessions (`pi-sessions/`), Pi's working folder (`pi-work/`, with pages and scripts that could not be saved in `unsaved/`), `memory.md`, `Backups/`, tasks (`Tasks/tasks.sqlite`), drafts waiting for a yes to send (`mail-drafts.json`), web settings (`pi-web/`), `journal.sqlite`, oMLX and its model (`omlx/`), the Python runtime (`mlx-runtime/`), `settings.json` | `~/Library/Application Support/Pippa/` |
| Tool results (`Results/`), read mails and their attachments (`Inbox/`), `pippa.lock` | `~/Library/Caches/Pippa/` |
| Preferences | `~/Library/Preferences/io.github.tschnorpfeil.pippa.plist` |
| Log `pippa.log` (version and events, no file contents; `PIPPA_LOG_DIR` overrides) | `~/Library/Logs/Pippa/` |
| Pi release, settings, `models.json`, the person's own Pi extensions | `~/.pi/agent` |
| Node for the terminal `pi` | `~/.local/share/pi-node` |
| Build cache (developers) | `~/Library/Caches/pippa-build` |

**Network.** Only these go out: the model download from Hugging Face (or, when that fails, from its mirror on Pippa's
GitHub releases) and the oMLX runtime from Pippa's GitHub releases (both after consent), Sparkle's update check, web
search and page reads (the first search of a conversation is asked for), and the online AI the person switches on. Files,
conversations and the model otherwise stay on the Mac.

**Uninstall.** Quit Pippa, move `Pippa.app` to the Trash, then remove `~/Library/Application Support/Pippa`, the
preferences file above, `~/Library/Caches/Pippa`, `~/Library/Caches/io.github.tschnorpfeil.pippa` and
`~/Library/Logs/Pippa`.

## Website

`site/` is static HTML with self-hosted fonts and scripts, in German with an English version under `site/en/`.
Production pages count visits and download clicks through a GoatCounter image request; this is disabled on localhost
and when Do Not Track is enabled. The app collects no usage analytics.

```sh
python3 -m http.server 8088 --directory site
node scripts/check-site.cjs           # content and behavior checks
node scripts/check-site-launch.cjs    # publication gate: required files
```

**Pictures.** Nothing on the website or in the README is retouched by hand. Both scripts overwrite their output; look
at the result before committing, and bump `?v=` on every og/twitter image URL in both pages when a preview changes.

```sh
scripts/render-app-pictures.sh        # real app views with made-up conversations: docs/images, site/img
node scripts/render-site-media.mjs    # from the website demo: site/og*.jpg and docs/images/demo-undo.gif
```

`render-app-pictures.sh` runs `Pippa --snapshot-press` (`app/Sources/Pippa/App/PressSnapshots.swift`) from a throwaway
bundle, in English and German. Its window pictures have the pixel density of the display they are rendered on, so run it
on a Retina display for a release. The words to use for Pippa are in [messaging.md](messaging.md).

### Provider integration checks

```sh
node --test runtime/pippa-auth/*.test.mjs
PIPPA_PROVIDER_CHECKS=1 PIPPA_PI_PAYLOAD="$PWD/.build/pi-payload-1.5.0" swift run --package-path app --jobs 2 PippaChecks
node scripts/provider-setup-smoke.mjs dist/Pippa.app
python3 scripts/check-cloud-sharing.py dist/Pippa.app   # native chat, edited approval and follow-up; requires Accessibility
node scripts/recipient-binding-smoke.mjs dist/Pippa.app   # rotates auth.json and models.json inside Pi before its request
```

`PIPPA_SHARING_CHECKS=1` with `PIPPA_PI_PAYLOAD` runs the bundled Pi's turn preparation from Swift: two turns prepared at
once renew a rotating sign-in once, and a GitHub Copilot renewal that moves the endpoint changes the recipient but not
the account. It also checks that a commented models.json, an empty `proxy-ep` ahead of the real one and an OpenRouter
sign-in without a refresh token name the same recipient in Pippa's reading as in the folder Pi prepares. Sign-in services are faked in-process (`runtime/pippa-auth/fixtures/fake-sign-in.mjs`).

The focused Swift checks cover settings compatibility and the duplex helper lifecycle. The app smoke uses a fresh
HOME and a loopback scripted responder to exercise the actual chat route without a local model or real credentials.
`verify-app.sh --verify-runtime` also checks provider discovery inside the signed bundle. Real account login requires
a person’s interaction and is not part of these offline checks.

Pi 1.5 includes Anthropic, OpenAI/ChatGPT, OpenRouter, OpenCode, and xAI. Its separate `openai-codex` provider is marked
legacy. Google Antigravity is not built in; Google Gemini and Vertex are listed with their actual Pi capabilities.

### Pippa Island checks

```sh
PIPPA_ISLAND_CHECKS=1 app/.build/debug/PippaChecks   # geometry, selected text, Replace and Undo with an invented app, what the island tells
app/.build/debug/Pippa --check-approvals             # among others: the same through the island's own models, and its words in both languages
app/.build/debug/Pippa --check-island [folder]       # the real island: one movement, and every way out ends clean; the folder gets the film
app/.build/debug/Pippa --snapshot-island <folder>    # every state as a picture; PIPPA_SNAPSHOT_ONLY=selection,event draws some
scripts/check-selection.sh                           # through macOS itself: the real island (`Pippa --check-selection`) and two invented apps
```

`--check-island` steps the springs by hand and works while the screen is locked. `check-selection.sh` needs an unlocked
screen and Accessibility for the app it runs in; it exits with 2 when it could not run or
build.

What the closed island tells is decided in one place, `IslandActivity` (`PippaCore`): what wins, when it appears and when
it goes. Events are the start page's (`IslandEvent.next`): the same read, choice and `MeetingLink`, and none before the
person said yes to showing their day. A notice from For You comes last and stays until the island was open with its card
and closed again (`ProactivityCoordinator.noticeSeen`); it stays open in For You. The apps whose selections are read at
once, and those where they never are, are in `SelectionRules`.

### Mac app window checks

After building the app, run `scripts/check-window-lifecycle.sh`. It clones the bundle with APFS, assigns a temporary
bundle identifier, and launches it through LaunchServices with an isolated HOME, so real preferences and Pi state
stay untouched. It exercises closing, minimizing, reopening, draft preservation, app menus, hiding/unhiding, and the
non-key Pippa Island. Setup, updates, and model servers do not run. If macOS reports `loginwindow` as the frontmost
app, three checks that need real keyboard focus are explicitly skipped; rerun from an unlocked interactive desktop
to exercise them. Background replies update a Dock badge and do not activate Pippa.
