import Foundation

/// What the server needs for reading. The app supplies the real connections; tests and the end-to-end run supply stand-in readers.
public struct PippaMCPHost: Sendable {
    public var integrations: any AppIntegrations
    public var sheets: any SheetReading
    public var hostData: any HostDataReading
    /// `true`: show the system prompt on first use (it names Pippa, because Pippa reads itself). The person just
    /// asked for it; this corresponds to "asks the first time" in Pippa's settings.
    public var askForAccess: Bool
    public var now: @Sendable () -> Date
    public var calendar: Calendar
    /// Before the **first** system prompt when reading, the
    /// app shows Pippa's own sentence (`PippaMCPTools.accessExplanation`). `true`: continue to the system prompt; `false` ("Later"):
    /// ask nothing, read nothing. `nil`: straight to the system prompt (tests, end-to-end).
    public var explainAccess: (@Sendable (PippaMCPAccessSubject, String) async -> Bool)?
    /// After each tool call, what was read (or not), for Pippa's read receipt.
    public var onRead: (@Sendable (PippaMCPReadNote) -> Void)?
    /// After each write call (event, reminder, mail draft), what happened, for Pippa's receipt.
    public var onWrite: (@Sendable (PippaMCPWriteReceipt) -> Void)?
    /// The running answer on the Pi RPC path (`read_document`; PippaMCPTurn.swift).
    public var turns: PippaMCPTurns = .shared
    /// The app requires an active answer for MCP writes. Standalone hosts/checks may use independent actions.
    public var requireActiveWriteTurn = false
    /// Create events and reminders (PippaMCPWrite.swift). `nil`: the three tools say "not available right now".
    public var writer: (any HostWriting)?
    /// Uses the existing execution journal; a system host fails closed if it cannot open the journal.
    public var reminderJournal: Executor?
    public var requiresReminderJournal = false
    /// Undo recipes for run journal rows of kinds Pippa does not know herself (a later tool's `mail.move`, checks).
    public var runRecipes: [String: RunUndoRecipe] = [:]
    /// The same durable file jobs used by the native tray; unavailable storage blocks preparation.
    public var filePreparationStore: DurableJobStore?
    /// The app in front at the call, as the chip shows it for the running answer (`front_read`). `nil`: no chip.
    public var shownFront: @Sendable () -> FrontApp? = { FrontAppStage.shared.current }
    /// Mail one account at a time (`mail_search` accounts, cursors and `mail_ref`). `nil`: the combined inbox search only.
    public var mailAccounts: (any MailAccountReading)?
    /// How `mail_move` and its Undo wait for Mail to settle after a move; checks inject a fake clock.
    public var mailMoveSettle: MailMoveSettle = .live
    /// `mail_move` calls still running per answer (shared by every copy of this host); the receipt waits for them.
    public var mailMoveRuns = MailMoveRuns()
    /// Snapshots, cursors and mail references of the running answer (shared by every copy of this host).
    public var mailPages = MailPageStore()
    /// Sends one saved draft for `mail_send` (PippaMCPMailSend.swift). `nil`: drafts get no id and nothing can be sent.
    public var mailSender: (any MailSending)?
    /// The drafts `mail_draft` saved, by conversation (shared by every copy of this host).
    public var mailDrafts = MailSendDrafts()
    /// How `mail_send` waits for the sent mail to show up in Sent; checks inject a fake clock.
    public var mailSendSettle: MailMoveSettle = .live
    /// Where read mails and their attachments are saved as files (`MailFiling`); checks use their own folder.
    public var mailFiles: URL = MailFiling.inbox
    /// Reads that app (Safari, Chrome, the front document); Mail and Excel go through their own readers.
    public var front: any FrontAppReading = SystemFrontApp()
    /// Read-only Apple Notes access (in-process Apple Events, zero Full Disk Access).
    public var notes: any NotesReading = SystemNotesReader()
    /// Read-only Apple Contacts access (`CNContactStore`, zero Full Disk Access).
    public var contacts: any ContactsReading = SystemContactsStore()
    /// Pippa's browser panel for `browse` (PippaMCPBrowser.swift). `nil`: the tool says it is not available.
    public var browser: (any BrowserOperating)?
    /// The person's OK before `browse` opens a new host or clicks, types or chooses. `lasts`: the yes opens more than this
    /// step, for the rest of the answer, and its button says so. `nil`: nothing happens.
    public var confirmBrowser: (@Sendable (_ action: String, _ title: String, _ message: String, _ lasts: Bool) async -> Bool)?
    /// The same card with a third button `standing`, one of the two yeses for the page's site during this answer
    /// (PippaMCPBrowser.swift). `nil`: `browse` asks for every step.
    public var confirmBrowserClicks: (@Sendable (_ action: String, _ title: String, _ message: String, _ standing: String) async -> BrowserClickAnswer)?
    /// How long a step waits while the person has the page, before the answer goes on without it.
    public var browserPatience: Duration = .seconds(120)
    /// Other apps for `app_use` (PippaMCPAppUse.swift). `nil`, the default: the tool is neither listed nor known. The app
    /// sets it only while the person's switch is on and the AI may use Mac tools.
    public var appUse: (any AppOperating)?
    /// The switch as it is now: turning it off ends the tool in the running answer too.
    public var appUseAllowed: @Sendable () -> Bool = { true }
    /// What was seen and allowed in the running answer (shared by every copy of this host).
    public var appUseSession = AppUseSession()
    /// The frame, the line and Stop. `nil`: Pippa may look but does nothing.
    public var appUseStage: (any AppUseStaging)?
    /// The person's answer on the card of `app_use`. `nil`: nothing is read or done.
    public var confirmAppUse: (@MainActor @Sendable (AppUseCard) async -> AppUseAnswer)?
    /// Before the looks that follow a step; checks do not wait.
    public var appUseWaits: [Duration] = [.milliseconds(300), .milliseconds(600)]
    /// The person's WhatsApp chats for `whatsapp_search`. `nil`, the default: the tool is neither listed nor known. The app
    /// sets it only for the AI on this Mac, after the person chose the folder.
    public var whatsApp: WhatsAppChats?
    /// The switch as it is now: turning it off ends the tool in the running answer too.
    public var whatsAppAllowed: @Sendable () -> Bool = { true }
    /// The person's yes on a card before an `irreversible` or `external` tool runs (`PippaMCPTools.gate`). The app answers
    /// from a button on its question card; `Pippa --ask` answers no. `nil`: nothing of those classes runs.
    public var confirmAction: (@Sendable (PippaMCPConfirmation) async -> Bool)?
    /// Opens locked PDFs for `read_document` and `prepare_files`. `nil` (checks, background routines): they stay locked.
    public var documentPasswords: DocumentPasswords?
    /// The app's secure password card. `nil`: only passwords that are already known are used.
    public var askDocumentPassword: DocumentPasswords.Ask?
    /// Checks only: extra tools that pass the same class gate. The app never sets any.
    public var extraTools: [PippaMCPHostTool] = []
    /// What `browse` may fill in, and what it takes out of a page.
    public var vault = Vault.shared
    /// A login, 2FA or CAPTCHA page is the person's to finish: the app reveals its browser panel.
    public var onBrowserHandoff: (@Sendable (_ reason: String, _ url: String?) -> Void)?
    /// Opens a page `write`, `edit` or `save_document` has just saved, alone and in no window, and says what came of it (PageCheck.swift).
    /// `nil`: nobody looks.
    public var checkPage: (@Sendable (_ html: String) async -> String)?
    /// Hosts the person already allowed in this answer (shared by every copy of this host).
    public var browserApprovals = PippaMCPBrowserApprovals()
    /// Set for an online AI's Pi process: only these tools are listed and callable, with scrubbed results (PippaMCPEgress).
    /// `nil`: the AI on this Mac, all tools.
    public var egress: PippaMCPEgress?
    /// Set for a background routine's Pi process: only `read` tools are listed and callable; everything else is refused
    /// before the class gate and before dispatch, so a routine can never change anything or reach anyone.
    public var readOnly: Bool = false
    /// Set for an answer in the chat of an AI that may work on its own: `tasks` is listed. `nil`: it is not.
    public var tasks: TaskDesk?
    /// Notes that this conversation holds something from WhatsApp chats, before a word of them is in it. `false`: that could
    /// not be written down, so nothing is read.
    public var readsChats: @Sendable (_ conversation: String?) async -> Bool = { _ in true }
    /// Set for a task's run: every call that changes something goes through it, `task_done` ends the run. `app_use`
    /// is not listed, `browse` only for a run that has it (`PippaTask.browses`).
    public var task: TaskGate?
    /// Before each tool of a run, so that an answer the person waits for goes first on the one AI of this Mac.
    public var beforeCall: (@Sendable () async -> Void)?
    /// Resolves whether a host points to a private/local address (defaults to `PippaMCPBrowserTool.resolvesToPrivateAddress`).
    public var resolveHostIsPrivate: @Sendable (_ host: String) async -> Bool = { host in
        await PippaMCPBrowserTool.resolvesToPrivateAddress(host)
    }

    public init(integrations: any AppIntegrations, sheets: any SheetReading, hostData: any HostDataReading, askForAccess: Bool = true,
                now: @escaping @Sendable () -> Date = { Date() }, calendar: Calendar = .autoupdatingCurrent,
                explainAccess: (@Sendable (PippaMCPAccessSubject, String) async -> Bool)? = nil,
                onRead: (@Sendable (PippaMCPReadNote) -> Void)? = nil) {
        self.integrations = integrations; self.sheets = sheets; self.hostData = hostData; self.askForAccess = askForAccess
        self.now = now; self.calendar = calendar; self.explainAccess = explainAccess; self.onRead = onRead
    }

    /// Real connections (EventKit, Apple Events in the Pippa process).
    public static func system() -> PippaMCPHost {
        let system = SystemIntegrations()
        var host = PippaMCPHost(integrations: system, sheets: system, hostData: system)
        host.writer = system
        host.mailSender = system
        host.mailAccounts = system.mailAccounts
        host.requiresReminderJournal = true
        host.reminderJournal = try? Executor()
        host.filePreparationStore = try? DurableJobStore()
        host.mailDrafts = MailSendDrafts(file: Pippa.supportDirectory.appendingPathComponent("mail-drafts.json"))
        return host
    }

    /// Invented data only, all permissions granted: PIPPA_DEMO=1 and end-to-end. Never touches real apps.
    public static func demo(now: Date = Date()) -> PippaMCPHost {
        let demo = DemoIntegrations(granted: true)
        var host = PippaMCPHost(integrations: demo, sheets: DemoSheetReader(granted: true), hostData: DemoHostData(integrations: demo, now: now),
                                now: { Date() })
        host.writer = demo
        host.front = DemoFrontApp()
        host.notes = DemoNotesReader()
        host.contacts = DemoContactsStore()
        host.browser = DemoBrowserOperator()
        return host
    }
}

/// What Pippa shows its own sentence for before the first system prompt.
public enum PippaMCPAccessSubject: Sendable, Equatable {
    case integration(Integration)
    case excel
    case photos
    /// The app in front (`front_read`), by its name.
    case front(String)

    public var appName: String {
        switch self {
        case .integration(let i): i.appName
        case .excel: ExcelScript.appName
        case .photos: PhotosLibrary.appName
        case .front(let name): name
        }
    }
}

/// A read receipt ("Kalender gelesen: heute", "Mail gelesen: „Betreff“"), built by Pippa's own
/// server from the call and its own result, never from model text. Reading changes nothing, so no undo.
public struct PippaMCPReadNote: Sendable, Equatable {
    /// Tool name without prefix, e.g. `calendar_read` (Pi calls it `mcp__pippa__calendar_read`).
    public var tool: String
    /// `false`: nothing read (no permission, app not open, wrong arguments).
    public var read: Bool
    /// The finished line in the app language.
    public var line: String
    /// For `mail_selected`: identity of the mail read (Message-ID, reply address, subject), so
    /// "Als Entwurf in Mail" replies to exactly this mail and not to whatever is selected at click time.
    public var mail: MailReplySource?
    /// What was read, as a card under the answer (calendar, mail search, photos search).
    public var card: ResultCard?
    /// Captured request origin, so late reads cannot appear under a newer answer.
    public var turnID: UUID?
    public var permissionRepair: PermissionRepairTarget?
    public init(tool: String, read: Bool, line: String, mail: MailReplySource? = nil, card: ResultCard? = nil,
                permissionRepair: PermissionRepairTarget? = nil) {
        self.tool = tool; self.read = read; self.line = line; self.mail = mail; self.card = card
        self.permissionRepair = permissionRepair
    }
}

/// Result of a tool: text (JSON) for the model, `isError` for Pi and Pippa's receipt.
public struct PippaMCPToolResult: Sendable, Equatable {
    public var text: String
    public var isError: Bool
    /// What a writing tool did, for Pippa's receipt (`PippaMCPHost.onWrite`; the model does not see it).
    public var receipt: PippaMCPWriteReceipt? = nil
    /// What a reading tool returned, as a card for the conversation (`PippaMCPReadNote.card`; the model does not see it).
    public var card: ResultCard? = nil
    /// Kept outside model-visible text; only native access checks can supply a repair destination.
    public var permissionRepair: PermissionRepairTarget? = nil
    /// A successful read's fuller JSON envelope (at most `PippaMCPTools.structuredMaxResultBytes`), sent as MCP
    /// `structuredContent`. Pi gives it to codemode scripts, never to the model directly, which sees only `text`.
    public var structured: String? = nil

    public init(text: String, isError: Bool, receipt: PippaMCPWriteReceipt? = nil, card: ResultCard? = nil,
                permissionRepair: PermissionRepairTarget? = nil) {
        self.text = text; self.isError = isError; self.receipt = receipt; self.card = card; self.permissionRepair = permissionRepair
    }
}
