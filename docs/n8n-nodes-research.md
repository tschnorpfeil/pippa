# Research: n8n Nodes and Everyday Personal Automation in Pippa

Status: research & product synthesis, 2026-12-18. Informed by [VISION.md](VISION.md), [development.md](development.md),
and [privacy-and-permissions.md](privacy-and-permissions.md).

## 1. Why study n8n nodes for a non-technical Mac assistant?

[n8n](https://n8n.io) has the largest open catalog of personal and productivity automation nodes (400+ integrations,
thousands of community templates, and native AI/MCP building blocks). Studying it answers two high-leverage questions for
Pippa:

1. **What everyday personal workflows actually stick?** Which triggers, filters, and actions deliver real value to normal
   people (bills, inbox triage, pre-meeting prep, daily digests, folder organization, voice notes)?
2. **Why do non-technical users abandon n8n?** And how can Pippa deliver the same everyday outcome on a Mac with zero
   node graphs, zero JSON expressions, zero Docker/webhooks, zero accounts, and zero Full Disk Access?

---

## 2. n8n's Node Taxonomy vs. Pippa's Native Mac Primitives

Every n8n workflow composes four node pillars: **Triggers**, **Core Logic / Transform**, **AI / LangChain**, and
**App Integrations**. Pippa already ships local, private macOS equivalents for almost all of them:

```text
[1. Zero-Token Trigger]  →  [2. Deterministic Filter / Diff]  →  [3. Optional Local AI]  →  [4. Calm Delivery + 1-Click Undo]
  (Schedule, Folder,         (SHA-256 dedup, Vision OCR,          (Apple FM Tier-0 or        (For You / Pippa Island,
   EventKit, Mail)            Calendar/Reminder diff)              read-only local oMLX)      human-closed, <= 2/day)
```

| n8n Node / Pattern | Job in n8n | Pippa Native Mac Equivalent | Token & Privacy Cost |
|---|---|---|---|
| `Schedule Trigger` (Cron / interval) | Time-based execution | `ProactiveSchedule` + `ProactiveScheduleCalculator` + exact timer | **0 tokens**, DST-safe, 100% local |
| `Local File Trigger` | Watch folder for new files | `DispatchSourceFileSystemObject` + security-scoped bookmarks (`ProactivityCoordinator`) | **0 tokens**, no Full Disk Access, multi-folder |
| `Extract from File` (PDF/DOCX/Image/XLSX) | Binary document → text | `TextReader.read` (PDFKit + Vision OCR + DOCX/RTF + `XLSXReader`) | **0 tokens**, on-device Vision OCR |
| `Remove Duplicates` + state diff | Suppress repeated alerts | `watched_files` SHA-256 (`ProactiveMatterStore`) + `routine_snapshots` | **0 tokens**, silent when unchanged |
| `Google / Outlook Calendar Trigger` | Upcoming meetings & schedule changes | `EKEventStoreChanged` observer + `CalendarRadarBuilder` + `UpcomingMeetingPrepBuilder` | **0 tokens**, native EventKit |
| `Information Extractor` + `Text Classifier` | Turn messy bills/mail into structured fields & buckets | `LocalReflexTriageSchema` (Apple Foundation Models `DynamicGenerationSchema`) + deterministic DE/EN fallback | **0 extra RAM**, ~0.5 s, offline fallback |
| `AI Agent` + `Summarization Chain` | Read multiple sources and synthesize | `RoutineAIRunner` (isolated local oMLX, read-only MCP, 45 s timeout) + `digest.ts` | Local only, strictly read-only, never goes online |
| `Merge` / `Aggregate` | Combine calendar + tasks + open items | `MorningBriefBuilder`, `EveningPreviewBuilder`, `WeeklyReviewBuilder` | **0 tokens**, pure Swift |
| `Apple Shortcuts + Webhook` (Voice Note) | Dictate messy thoughts → tasks & dates | On-device `AppleDictationTranscriber` (`VoiceInputModel`) + journaled Calendar/Reminders writers | On-device speech + 1-click Undo (`RunJournal`) |
| `Telegram / Slack / Email` delivery | Notify the person | `For You` desk + `Pippa Island` notch card gated by `ProactivityGate` (`<= 2`/day, Focus, quiet hours) | Zero external servers, human-closed permanence |

---

## 3. Top Personal Productivity Workflows in n8n (and How Pippa Translates Them)

Across n8n's workflow library, six everyday personal workflows drive most non-developer demand:

1. **Invoice & Receipt Catcher (`Local File Trigger` → `Extract from File` → `Information Extractor`)**
   - *User need:* Catch unpaid bills, tax letters, and contract deadlines dropped into Downloads/Scans without manually
     checking every PDF.
   - *Pippa translation:* Zero-token folder watcher with **scanned-PDF Vision OCR fallback** (`WatchedFolderScanner`),
     Apple Foundation Models triage filtering out newsletters/already-paid receipts, 1-click folder presets (`Downloads`,
     `Desktop`, `Documents`), and 1-click follow-up actions (*Explain simply*, *Find deadlines*) powered by Pippa's
     bundled skills.
2. **Pre-Meeting Brief (`Calendar Trigger` → gather attendees, links & related tasks → `Summarization Chain`)**
   - *User need:* Walk into every meeting with time, place, attendees, one-click video link, and matching open reminders.
   - *Pippa translation:* Zero-token `UpcomingMeetingPrepBuilder` extracting organizer, attendee list, video call links
     (Zoom/Teams/Meet/Webex/FaceTime from URL, location, and notes), and attendee-matched reminders/items.
3. **Daily & Weekly Overviews (`Schedule Trigger` → `Merge` Calendar + Tasks + Open Items)**
   - *User need:* Calm Morning Brief, Evening Preview, and Sunday Weekly Reset showing schedule clashes, overdue
     reminders, and open bills/letters.
   - *Pippa translation:* Zero-token `MorningBriefBuilder`, `EveningPreviewBuilder`, and `WeeklyReviewBuilder` presented
     as 1-click cards in **For You → Routines**.
4. **Smart Email Triage (`Email/IMAP Trigger` → `Text Classifier` → priority summary + reply draft)**
   - *User need:* Know which emails actually need a reply while ignoring newsletters and noise.
   - *Pippa translation:* Ask Pippa directly (*Check my emails*), or configure a quiet read-only check on this Mac that
     never sends or moves mail autonomously; reply drafts stay unsent until clicked.
5. **File Organizer (`Local File Trigger` → `Text Classifier` → rename & sort)**
   - *User need:* Keep `Downloads` and `Desktop` from turning into a graveyard of `IMG_4021.jpg` and `Scan.pdf`.
   - *Pippa translation:* Drop files onto Pippa Island for instant **One PDF** (no AI needed, draggable straight out of
     the notch) or ask Pippa to rename/move files with Trash-only safety and 1-click Undo.
6. **Voice Note → Tasks & Dates (`Apple Shortcut` → `Webhook` → `AI Agent` → Calendar / Tasks)**
   - *User need:* Speak a thought quickly and turn it into clean reminders and appointments.
   - *Pippa translation:* On-device dictation directly in the Composer and Pippa Island (`VoiceInputModel`), turning
     spoken thoughts into journaled Reminders/Calendar entries with 1-click Undo.

---

## 4. What Pippa Deliberately Steals vs. Rejects from n8n

### Steal
- **The human "When → Pippa prepares" recipe mental model:** Every automation reads as one plain sentence instead of a
  multi-section scheduler form.
- **Bounded, structured extraction over open-ended prompting:** Use deterministic Swift + Tier-0 schema extraction first;
  wake the main model only when genuine reasoning is needed.
- **Semantic noise suppression:** Stay completely silent on newsletters, duplicates, and unchanged state.
- **Outcome-first recipe discovery:** Group 1-click helpers by real-life jobs (*My Day*, *Files & Bills*, *Safety Nets*),
  never by technical trigger architecture.

### Reject (Hard Product Boundaries)
- **No node-and-wire canvas, JSON expressions (`{{ $json... }}`), or raw cron UI** for non-technical users.
- **No autonomous writes, sends, or external calls in background routines:** Background routines stay strictly read-only
  and offline; writes happen only through human-triggered actions with `RunJournal` Undo or explicit confirmation cards.
- **No consumer webhook server or external n8n MCP client/server UI:**
  - *n8n MCP Server Trigger (`@n8n/n8n-nodes-langchain.mcpTrigger`) & MCP Client Tool (`mcpClientTool`):* Connecting
    Pippa to arbitrary external n8n workflows would violate Pippa's core trust guarantees (`PippaMCPActionClass`,
    `RunJournal` Undo, and private-by-default egress isolation), because Pippa cannot inspect what an external workflow
    sends to third-party APIs or roll back its side effects.
  - *Inbound Webhooks:* Require persistent open ports, Bearer secrets, or cloud tunnels (`ngrok`/Cloudflare Tunnel), and
    turn untrusted payloads into indirect prompt-injection vectors—directly contradicting [VISION.md](VISION.md)
    (*"Not a developer tool, not a hosted service"*).
  - *Background RSS / HTTP Polling:* Kept out of read-only background routines so Pippa's promise (*"Background checks
    never go online"*) stays absolute and verifiable.

---

## 5. Recommended Future Bridge (Power Users Only, 2.x)

If Pippa ever adds extensibility for power users who also run n8n or Shortcuts:

1. **Preferred path — Native macOS `AppIntents` (Apple Shortcuts):** Expose bounded, OS-signed intents (*"Prepare note in
   Pippa For You"*, *"Check Pippa Routine"*, *"Ask Pippa"*). Power users can bridge Apple Shortcuts ↔ n8n Webhooks on
   their own terms, with zero inbound ports, zero credential UI, and zero clutter for non-technical users.
2. **If external MCP is ever considered for power users:** Keep it strictly opt-in, disabled in background routines,
   restricted to authenticated loopback (`127.0.0.1` + Bearer token), and hard-classed `.external` in
   `PippaActionClasses` so every call shows an explicit confirmation card naming destination and payload.
