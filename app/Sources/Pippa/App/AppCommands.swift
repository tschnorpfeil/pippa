import AppKit
import PippaCore

/// One thing the app can do: its title, its shortcut and whether it can be done now. The menu bar and ⌘K are both made
/// from this list, so what one of them teaches is true in the other.
@MainActor
struct AppCommand: Identifiable {
    enum Place { case file, edit, view, none }
    let id: String
    var title: String
    var symbol: String
    /// What people call it, in every language (`T(_:table:everyLanguage:)`).
    var words = ""
    var key = ""
    var modifiers: NSEvent.ModifierFlags = [.command]
    var place = Place.none
    /// A line above it in the menu.
    var begins = false
    var enabled: @MainActor @Sendable () -> Bool = { true }
    var perform: @MainActor () -> Void

    /// "⇧⌘F", in the order macOS writes them; `nil` without one.
    var shortcut: String? {
        guard !key.isEmpty else { return nil }
        var text = ""
        for (flag, sign) in [(NSEvent.ModifierFlags.control, "⌃"), (.option, "⌥"), (.shift, "⇧"), (.command, "⌘")] where modifiers.contains(flag) { text += sign }
        return text + (Self.signs[key] ?? key.uppercased())
    }

    static let up = String(UnicodeScalar(NSUpArrowFunctionKey)!), down = String(UnicodeScalar(NSDownArrowFunctionKey)!)
    private static let signs = [up: "↑", down: "↓"]
}

@MainActor
enum AppCommands {
    /// In the order of the menus. ⌘F stays free for finding in what is open.
    static func all(_ chat: ChatModel = .shared) -> [AppCommand] {
        let panel = SidePanelModel.shared, sidebar = SidebarModel.shared
        func shown() { ProactivityCoordinator.shared.dismissDesk(); ChatWindow.shared.show() }
        let hasAnswer: @MainActor @Sendable () -> Bool = { chat.current?.messages.isEmpty == false }
        return [
            AppCommand(id: "new", title: T("New Conversation", table: "App"), symbol: "square.and.pencil",
                       words: T("new chat conversation start ask", table: "Composer", everyLanguage: true),
                       key: "n", place: .file) { chat.newConversation(); shown(); chat.composerFocus += 1 },
            AppCommand(id: "files", title: T("Add Files…", table: "Composer"), symbol: "paperclip",
                       words: T("add files attach document photo open", table: "Composer", everyLanguage: true),
                       key: "o", place: .file, enabled: { !chat.isAnswering }) { shown(); addFiles(to: chat) },
            AppCommand(id: "pdf", title: T("Export as PDF…", table: "Composer"), symbol: "arrow.up.doc",
                       words: T("export pdf save share conversation", table: "Composer", everyLanguage: true),
                       key: "e", modifiers: [.command, .shift], place: .file, begins: true, enabled: hasAnswer) { ConversationExport.save(chat.current.map { [$0] } ?? [], as: .pdf) },
            AppCommand(id: "markdown", title: T("Export as Markdown…", table: "Composer"), symbol: "doc.plaintext",
                       words: T("export markdown save share conversation", table: "Composer", everyLanguage: true), place: .file, enabled: hasAnswer) {
                ConversationExport.save(chat.current.map { [$0] } ?? [], as: .markdown)
            },
            AppCommand(id: "rename", title: T("Rename Conversation…", table: "Composer"), symbol: "pencil",
                       words: T("rename conversation title name", table: "Composer", everyLanguage: true),
                       key: "r", modifiers: [.command, .shift], place: .file, begins: true, enabled: { chat.current != nil }) {
                shown(); sidebar.reveal(); sidebar.renaming = chat.currentID
            },
            AppCommand(id: "pin", title: chat.current?.pinned == true ? T("Unpin Conversation", table: "Composer") : T("Pin Conversation", table: "Composer"),
                       symbol: "pin",
                       words: T("pin unpin conversation keep top favorite", table: "Composer", everyLanguage: true), key: "p", modifiers: [.command, .shift], place: .file,
                       enabled: { chat.current != nil }) { if let id = chat.currentID { chat.togglePin(id) } },
            AppCommand(id: "delete", title: T("Delete Conversation", table: "Composer"), symbol: "trash",
                       words: T("delete remove conversation trash", table: "Composer", everyLanguage: true), place: .file,
                       enabled: { chat.currentID.map(chat.canDelete) == true && chat.current != nil }) { if let id = chat.currentID { chat.delete(id) } },
            AppCommand(id: "undelete", title: T("Bring Back Deleted Conversations", table: "Composer"), symbol: "arrow.uturn.backward",
                       words: T("undo restore bring back deleted", table: "Composer", everyLanguage: true), place: .file, enabled: { !chat.deletions.isEmpty }) { shown(); chat.undoDeletion() },
            AppCommand(id: "palette", title: T("Go to Anything…", table: "Composer"), symbol: "command", key: "k", place: .edit, begins: true) {
                shown(); PaletteModel.shared.toggle()
            },
            AppCommand(id: "search", title: T("Search Conversations", table: "Composer"), symbol: "magnifyingglass",
                       words: T("search find text conversations", table: "Composer", everyLanguage: true),
                       key: "f", modifiers: [.command, .shift], place: .edit) { shown(); sidebar.reveal(); sidebar.searchFocus += 1 },
            AppCommand(id: "ask", title: T("Go to the Question Field", table: "Composer"), symbol: "text.cursor",
                       words: T("question field write type composer", table: "Composer", everyLanguage: true),
                       key: "l", place: .view) { shown(); chat.composerFocus += 1 },
            AppCommand(id: "ai", title: T("Choose AI…", table: "Composer"), symbol: "cpu",
                       words: T("choose change switch ai model provider chatgpt claude gemini", table: "Composer", everyLanguage: true),
                       key: "m", modifiers: [.command, .shift], place: .view, enabled: { AIPickerModel.shared.canOpen }) { shown(); AIPickerModel.shared.open() },
            AppCommand(id: "today", title: T("For You", table: "App"), symbol: "tray",
                       words: T("for you prepared routines desk", table: "Composer", everyLanguage: true), place: .view) {
                ChatWindow.shared.show(); ProactivityCoordinator.shared.openDesk()
            },
            AppCommand(id: "previous", title: T("Previous Conversation", table: "Composer"), symbol: "chevron.up",
                       words: T("previous conversation back", table: "Composer", everyLanguage: true), key: AppCommand.up,
                       modifiers: [.command, .option], place: .view, begins: true, enabled: { chat.conversations.count > 1 }) { shown(); step(chat, -1) },
            AppCommand(id: "next", title: T("Next Conversation", table: "Composer"), symbol: "chevron.down",
                       words: T("next conversation forward", table: "Composer", everyLanguage: true), key: AppCommand.down,
                       modifiers: [.command, .option], place: .view, enabled: { chat.conversations.count > 1 }) { shown(); step(chat, 1) },
            AppCommand(id: "panel", title: T("Show or Hide the Side Panel", table: "Composer"), symbol: "sidebar.right",
                       words: T("side panel sidebar show hide", table: "Composer", everyLanguage: true), key: "p", modifiers: [.command, .option],
                       place: .view, begins: true) {
                ChatWindow.shared.show()
                let transcript = hasAnswer()
                panel.toggle(shown: panel.shown(conversation: chat.currentID, showsTranscript: transcript),
                             offered: panel.offered(conversation: chat.currentID, showsTranscript: transcript))
            },
            AppCommand(id: "details", title: T("Details of This Conversation", table: "Composer"), symbol: "info.circle",
                       words: T("details sources facts read context info", table: "Composer", everyLanguage: true), key: "i", modifiers: [.command, .shift], place: .view,
                       enabled: hasAnswer) { shown(); panel.show(.details) },
            AppCommand(id: "browser", title: T("Pippa’s Browser", table: "Composer"), symbol: "globe",
                       words: T("browser web page internet", table: "Composer", everyLanguage: true),
                       key: "b", modifiers: [.command, .shift], place: .view) { shown(); panel.show(.browser) },
            AppCommand(id: "stop", title: T("Stop", table: "App"), symbol: "stop.fill",
                       words: T("stop cancel end answer", table: "Composer", everyLanguage: true), key: ".",
                       enabled: { chat.isAnsweringHere || chat.isMakingPDFHere }) { chat.stop() },
            AppCommand(id: "settings", title: T("Settings…", table: "App"), symbol: "gearshape",
                       words: T("settings preferences options", table: "Composer", everyLanguage: true), key: ",") { SettingsWindow.shared.show() },
            AppCommand(id: "updates", title: T("Check for Updates…", table: "App"), symbol: "arrow.down.circle",
                       words: T("check updates new version", table: "Composer", everyLanguage: true)) { Updates.shared.checkNow() },
        ]
    }

    /// The menu items of one menu. Titles and availability are asked for each time it opens.
    static func menu(_ place: AppCommand.Place) -> [NSMenuItem] {
        all().filter { $0.place == place }.flatMap { command -> [NSMenuItem] in
            let id = command.id
            let item = MenuAction.item(command.title, key: command.key, modifiers: command.modifiers,
                                       validate: { item in
                                           guard let now = all().first(where: { $0.id == id }) else { return false }
                                           item.title = now.title
                                           return now.enabled()
                                       }) { all().first { $0.id == id }?.perform() }
            return command.begins ? [.separator(), item] : [item]
        }
    }

    static func addFiles(to chat: ChatModel) {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        if panel.runModal() == .OK { chat.attach(panel.urls) }
    }

    /// The conversation above or below in the sidebar's order: pinned first, then the newest.
    private static func step(_ chat: ChatModel, _ by: Int) {
        let order = chat.conversations.filter { $0.pinned == true } + chat.conversations.filter { $0.pinned != true }
        guard !order.isEmpty else { return }
        let index = order.firstIndex { $0.id == chat.currentID }.map { $0 + by } ?? 0
        if order.indices.contains(index) { chat.select(order[index].id) }
    }
}

/// What the list on the left shows beyond the conversations: the search, several selected ones, a title being edited.
@MainActor
final class SidebarModel: ObservableObject {
    static let shared = SidebarModel()
    @Published var search = ""
    /// Conversations chosen together (⌘ or ⇧ click, ⇧ arrows). One alone is the open one.
    @Published var selection: Set<String> = []
    @Published var renaming: String?
    /// Counts up when the search field should take the keyboard.
    @Published var searchFocus = 0
    /// Counts up when the list must be on screen (`ChatView` shows it).
    @Published private(set) var revealed = 0

    func reveal() { revealed += 1 }
}
