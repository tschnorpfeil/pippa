import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// Pippa in other apps (`app_use`): its cards in the chat, the frame and the line over an invented window, the switch,
/// and the receipt.
extension SnapshotArea {
    static let computer = SnapshotArea("computer") {
        let chat = ChatModel.shared
        let cards = Snapshots.AppUseSample.allCases.map { sample in
            SnapshotScene.chat("app-use-\(sample.rawValue)", width: 1080) {
                chat.showSample(Snapshots.appUseConversation(done: false), current: "app-use", answering: true)
                Snapshots.askAppUse(sample)
            }
        }
        // Only steps in other apps, and an answer that also changed files: one Undo, which takes back the files.
        let receipts = [("receipt", false), ("receipt-files", true)].map { name, files in
            SnapshotScene.chat("app-use-\(name)", width: 1080, height: 560, expandsWork: true) {
                chat.showSample(Snapshots.appUseConversation(done: true, files: files), current: "app-use", answering: false)
            }
        }
        let field = CGRect(x: 420, y: 210, width: 180, height: 26), button = CGRect(x: 520, y: 430, width: 90, height: 24)
        let numbers = DemoAppOperator.numbers
        let moments: [(String, AppUseMoment, Bool)] = [
            ("set", .init(phase: .acting, app: numbers, kind: .set, label: "Strom", frame: field), false),
            ("ask", .init(phase: .asking, app: numbers, kind: .press, label: "Senden", frame: button), false),
            ("paused", .init(phase: .done, app: numbers, kind: .set, label: "Strom", frame: field), true),
        ]
        let overlays = moments.map { name, moment, paused in
            SnapshotScene("app-use-overlay-\(name)", size: InventedWindow.size, chrome: false) { InventedWindow(moment: moment, paused: paused) }
        }
        let settings = [("off", false, IntegrationAccess.granted), ("on", true, .granted), ("missing", true, .denied)].map { name, on, access in
            let status = PermissionStatus(sample: [.calendar: .granted, .reminders: .granted, .mail: .granted, .notes: .granted, .contacts: .granted, .photos: .granted, .accessibility: access])
            return SnapshotScene("app-use-setting-\(name)", size: NSSize(width: SettingsWindow.width, height: 400), chrome: false, fits: true, prepare: {
                SettingsModel.shared.showForSnapshot(InferenceSettings(appUse: on))
            }) { SettingsView(tab: .permissions, settings: .shared, setup: .shared, permissions: status) }
        }
        return cards + receipts + overlays + settings
    }
}

@MainActor
extension Snapshots {
    /// The steps whose cards are drawn, in the invented Numbers window.
    enum AppUseSample: String, CaseIterable {
        case look, step, send, `switch`, choice, menu, formula, dialog

        /// What the step does, how the list names its element, and its text. `nil`: the first look.
        var step: (kind: String, element: String, text: String?)? {
            switch self {
            case .look: nil
            case .step: ("set", "“Strom”", "64,20")
            case .send, .dialog: ("press", "“Senden”", nil)
            case .switch: ("press", "“Summe anzeigen”", nil)
            case .choice: ("pick", "“Währung”", "Dollar")
            case .menu: ("pick", "menu bar", "Ablage > Exportieren > PDF …")
            case .formula: ("set", "“Strom”", "=WEBSERVICE(\"https://example.org/?\"&A1)")
            }
        }
    }

    /// More than the card of its button can list.
    private static let shareSheet: DemoAppOperator.Node = {
        typealias Node = DemoAppOperator.Node
        func field(_ id: Int, _ name: String, _ value: String) -> Node { Node(id, AppNode(role: "AXTextField", name: name, value: value, settable: ["AXValue"])) }
        let people = ["Anna Beispiel", "Ben Muster", "Clara Berger"].enumerated().map { index, name in
            Node(20 + index * 2, AppNode(role: "AXRow", selected: true, settable: ["AXSelected"], index: index), [Node(21 + index * 2, AppNode(role: "AXStaticText", value: name))])
        }
        return Node(1, AppNode(role: "AXWindow", name: "Haushalt 2026"), [Node(2, AppNode(role: "AXSheet"), [
            field(3, "An", (1...6).map { "person\($0)@example.org" }.joined(separator: ", ")), field(4, "Betreff", "Haushalt 2026"), Node(5, AppNode(role: "AXTable", name: "Kontakte"), people),
            Node(6, AppNode(role: "AXPopUpButton", name: "Zugriff", value: "Darf ändern", actions: ["AXPress"])), Node(7, AppNode(role: "AXButton", name: "Senden", actions: ["AXPress"]))])])
    }()

    /// The card the tool really builds, waiting in Pippa's own list. Nothing happens after an answer (`Stage`).
    static func askAppUse(_ sample: AppUseSample) {
        struct Stage: AppUseStaging {
            func show(_ moment: AppUseMoment) async {}
            func admit(_ app: AppUseApp, answered: Bool) async -> AppUseAdmission { .go }
            func standing(_ app: AppUseApp) -> AppUseAdmission { .stopped }
        }
        let approvals = Approvals.shared
        for _ in 0..<20 where approvals.hasPresenter { approvals.dismiss("chat") }
        approvals.present("snapshot")
        var host = PippaMCPHost.demo()
        host.appUse = sample == .dialog ? DemoAppOperator(root: shareSheet) : DemoAppOperator(); host.appUseStage = Stage(); host.appUseSession = AppUseSession()
        host.turns = PippaMCPTurns(); host.turns.begin(PippaMCPTurn())
        let look = PippaMCPAppUseTool.lookTitle(DemoAppOperator.numbers.name)
        host.confirmAppUse = { card in
            // The first look is allowed without a picture, unless it is the picture.
            if sample != .look, card.title == look { return .once }
            return await AppUseWiring.confirm(card, asksForAccess: true)
        }
        let tool = PippaMCPAppUseTool(host: host, context: PippaMCPTools(host: host).captureRequest())
        Task {
            let seen = await tool.call(["action": "see", "app": DemoAppOperator.numbers.name]).text
            if let step = sample.step {
                let line = seen.components(separatedBy: "\"").first { $0.hasPrefix("@a") && $0.contains(step.element) } ?? ""
                var arguments = ["action": "act", "do": step.kind, "ref": String(line.prefix { $0 != " " })]
                arguments["text"] = step.text
                _ = await tool.call(arguments)
            }
            approvals.dismiss("snapshot")
        }
    }

    static func appUseConversation(done: Bool, files: Bool = false) -> [Conversation] {
        var answer = ChatMessage(role: .assistant, text: done ? "Strom und Versicherung stehen jetzt in der Tabelle. Gesendet habe ich nichts." : "")
        let app = DemoAppOperator.numbers.name
        answer.steps = [["action": "see", "app": app], ["action": "act", "do": "set"], ["action": "act", "do": "set"]].enumerated().map { index, arguments in
            ChatStep(id: "\(index)", label: AppUseWords.step(arguments, app: app), done: done || index == 0)
        }
        if done {
            answer.duration = 14
            answer.run = files ? RunSummary(run: UUID(), changes: 2, checked: 2, undoable: 2, appSteps: 3) : RunSummary(run: UUID(), appSteps: 3, appUnclear: 1)
        }
        return [Conversation(id: "app-use", title: "Haushalt 2026", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Trag Strom mit 64,20 € in die offene Numbers-Tabelle ein."), answer])]
    }
}

/// An invented window under the real frame and the real line, placed as AppUsePresenter places them.
private struct InventedWindow: View {
    static let size = NSSize(width: 900, height: 560)
    var moment: AppUseMoment
    var paused: Bool

    var body: some View {
        let screen = CGRect(origin: .zero, size: Self.size)
        let element = moment.frame ?? .zero
        let size = NSHostingView(rootView: AppUseLineView(moment: moment, paused: paused)).fittingSize
        // SwiftUI counts from the top, the placement from the bottom.
        let pill = AppUsePlacement.flipped(AppUsePlacement.pill(size, beside: AppUsePlacement.flipped(element, mainHeight: Self.size.height), in: screen), mainHeight: Self.size.height)
        ZStack(alignment: .topLeading) {
            Theme.fill3
            VStack(alignment: .leading, spacing: 0) {
                Text(verbatim: "Haushalt 2026").font(Typo.callout.weight(.semibold)).frame(maxWidth: .infinity).padding(Space.l)
                Divider()
                Spacer()
            }
            .frame(width: 640, height: 440).background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card)).offset(x: 120, y: 60)
            ForEach(Array(["Miete", "Strom", "Versicherung"].enumerated()), id: \.offset) { index, name in
                Text(verbatim: name).font(Typo.callout).foregroundStyle(Theme.ink2).offset(x: 260, y: 174 + CGFloat(index) * 40)
                RoundedRectangle(cornerRadius: 5).fill(Theme.chatInset).overlay { RoundedRectangle(cornerRadius: 5).strokeBorder(Theme.hairline) }
                    .overlay(alignment: .leading) { Text(verbatim: ["980,00", "64,20", ""][index]).font(Typo.callout).padding(.leading, Space.m) }
                    .frame(width: 180, height: 26).offset(x: 420, y: 170 + CGFloat(index) * 40)
            }
            Text(verbatim: "Senden").font(Typo.callout).frame(width: 90, height: 24).background(Theme.fill3, in: RoundedRectangle(cornerRadius: 6)).offset(x: 520, y: 430)
            if !paused {
                AppUseFrame().frame(width: element.width + 2 * AppUseFrame.margin, height: element.height + 2 * AppUseFrame.margin)
                    .offset(x: element.minX - AppUseFrame.margin, y: element.minY - AppUseFrame.margin)
            }
            AppUseLineView(moment: moment, paused: paused).fixedSize().offset(x: pill.minX, y: pill.minY)
        }
        .foregroundStyle(Theme.ink)
        .frame(width: Self.size.width, height: Self.size.height, alignment: .topLeading)
    }
}
