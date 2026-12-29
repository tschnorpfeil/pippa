import Combine
import PippaCore
import SwiftUI

/// The list behind the AI's name in the question field: this Mac, and every model of the accounts that are signed in.
/// It opens with what was known last time; the current list comes from Pi on this Mac, without the network.
@MainActor
final class AIPickerModel: ObservableObject {
    static let shared = AIPickerModel()
    @Published private(set) var isOpen = false
    @Published var query = "" { didSet { if query != oldValue { refresh(keepsChoice: false) } } }
    @Published private(set) var sections: [PickSection] = []
    @Published var chosen: String?
    @Published private(set) var problem: String?
    let catalog: PiProviderSettingsModel
    private let chat: ChatModel
    private let settings = SettingsModel.shared
    private let setup = SetupModel.shared
    /// Services whose whole list the person asked for.
    private var expanded: Set<String> = []
    private var watching: AnyCancellable?

    init(chat: ChatModel = .shared, catalog: PiProviderSettingsModel = PiProviderSettingsModel()) {
        self.chat = chat; self.catalog = catalog
        watching = catalog.$providers.dropFirst().receive(on: DispatchQueue.main).sink { [weak self] _ in
            guard let self, self.isOpen else { return }
            self.refresh(keepsChoice: true)
        }
    }

    /// The running answer keeps its AI, so nothing can be changed until it ends (`SettingsModel.saveInferenceSettings`).
    var canOpen: Bool { !settings.isActiveWork }

    /// `loads: false` in checks: only what is known already, without asking Pi.
    func open(loads: Bool = true) {
        guard canOpen, !isOpen else { return }
        prepare()
        isOpen = true
        if loads { catalog.refresh(selection: settings.inferenceSettings.activePiModel) }
    }

    /// `focus`: back to the question field, unless what was chosen took the keyboard elsewhere.
    func close(focus: Bool = true) {
        guard isOpen else { return }
        isOpen = false
        if focus { chat.composerFocus += 1 }
    }

    func step(_ by: Int) { chosen = sections.step(from: chosen, by) }

    func run(_ row: PickRow? = nil) { (row ?? sections.rows.first { $0.id == chosen })?.run() }

    private func prepare() {
        expanded = []; problem = nil; query = ""
        refresh(keepsChoice: false)
    }

    /// Starts at the AI in use, or at the best match for typed words. A list that arrives late does not move the choice.
    private func refresh(keepsChoice: Bool) {
        sections = made()
        let rows = sections.rows
        if keepsChoice, rows.contains(where: { $0.id == chosen }) { return }
        chosen = (query.isEmpty ? rows.first(where: \.checked) : nil)?.id ?? rows.first?.id
    }

    // MARK: Lists

    /// The models of one service, as many as show at first.
    struct Group {
        var provider: PiProvider
        var models: [PiProvider.Model]
        /// All of them, when some are left out.
        var total: Int?
    }

    /// Above `most` a service starts with `first` models, the recommended one on top and always the one in use.
    static let most = 8, first = 5

    static func groups(_ providers: [PiProvider], active: PiModelSelection?, query: SearchQuery, expanded: Set<String> = []) -> [Group] {
        providers.filter { $0.configured && !$0.models.isEmpty }.compactMap { provider in
            let models = provider.orderedModels()
            guard query.isEmpty else {
                let service = OnlineServiceNames.displayName(for: provider.id, fallback: provider.name)
                let found = models.compactMap { model in
                    SearchEntry(id: model.id, title: name(model), more: [service, provider.name, model.id].joined(separator: " ")).score(query).map { ($0, model) }
                }.sorted { $0.0 > $1.0 }.map(\.1)
                return found.isEmpty ? nil : Group(provider: provider, models: found)
            }
            guard models.count > most, !expanded.contains(provider.id) else { return Group(provider: provider, models: models) }
            var shown = Array(models.prefix(first))
            if active?.providerID == provider.id, let used = models.first(where: { $0.id == active?.modelID }), !shown.contains(used) { shown.append(used) }
            return Group(provider: provider, models: shown, total: models.count)
        }
    }

    private static func name(_ model: PiProvider.Model) -> String { model.name.isEmpty ? model.id : model.name }

    private func made() -> [PickSection] {
        let query = SearchQuery(query), saved = settings.inferenceSettings, active = saved.activePiModel
        var sections: [PickSection] = []

        let mac = T("On this Mac", table: "App")
        if let server = saved.localServer, server.enabled, let valid = try? server.validated() {
            var rows: [PickRow] = []
            let serverTitle = valid.displayName
            if query.isEmpty || SearchEntry(id: "", title: serverTitle, more: [mac, valid.serverDisplayName, valid.modelID].joined(separator: " ")).score(query) != nil {
                rows.append(PickRow(id: "mac", icon: .none, title: serverTitle, checked: !saved.usesOnlineAI) { [self] in
                    guard saved.usesOnlineAI else { close(); return }
                    change { try settings.saveInferenceSettings(settings.inferenceSettings.onThisMac()) }
                })
            }
            if setup.isReady {
                let builtIn = setup.localModel ?? T("Built-in AI", table: "Composer")
                if query.isEmpty || SearchEntry(id: "", title: builtIn, more: mac).score(query) != nil {
                    rows.append(PickRow(id: "mac-builtin", icon: .none, title: builtIn, checked: false) { [self] in
                        change { try settings.useBuiltInLocalAI() }
                    })
                }
            }
            if !rows.isEmpty { sections.append(PickSection(title: mac, rows: rows)) }
        } else {
            let local = AIBadge.localName(setup)
            // A Mac that can't run the AI has nothing to choose here.
            if setup.isReady || setup.lead != .online, query.isEmpty || SearchEntry(id: "", title: local, more: mac).score(query) != nil {
                sections.append(PickSection(title: mac, rows: [
                    PickRow(id: "mac", icon: .none, title: local, checked: !saved.usesOnlineAI) { [self] in
                        guard saved.usesOnlineAI else { close(); return }
                        change { try settings.saveInferenceSettings(settings.inferenceSettings.onThisMac()) }
                    },
                ]))
            }
        }

        let groups = Self.groups(catalog.providers, active: active, query: query, expanded: expanded)
        // The AI in use is in the list before Pi has answered, and when it is an older connection Pi does not list.
        if saved.usesOnlineAI, query.isEmpty, !groups.contains(where: { $0.provider.id == active?.providerID && $0.models.contains { $0.id == active?.modelID } }) {
            sections.append(PickSection(title: OnlineServiceNames.activeLabel(for: saved), rows: [
                PickRow(id: "active", icon: .none, title: OnlineServiceNames.modelLabel(for: saved), checked: true) { [self] in close() },
            ]))
        }
        for group in groups {
            let provider = group.provider
            var rows = group.models.map { model in
                // Two of the same name are told apart by their ID.
                let twin = provider.models.contains { $0.id != model.id && Self.name($0) == Self.name(model) }
                let inUse = active?.providerID == provider.id && active?.modelID == model.id
                return PickRow(id: "model|\(provider.id)|\(model.id)", icon: .none, title: Self.name(model),
                               detail: twin ? model.id : model.id == provider.defaultModel ? T("Recommended", table: "Settings") : "", checked: inUse) { [self] in
                    guard !inUse else { close(); return }
                    change { try settings.use(provider, model) }
                }
            }
            if let total = group.total {
                rows.append(PickRow(id: "all|" + provider.id, icon: .symbol("ellipsis"), title: T("Show all %lld", table: "Composer", total), quiet: true) { [self] in
                    let known = Set(self.sections.rows.map(\.id))
                    expanded.insert(provider.id)
                    refresh(keepsChoice: true)
                    chosen = self.sections.rows.first { $0.id.hasPrefix("model|\(provider.id)|") && !known.contains($0.id) }?.id ?? chosen
                })
            }
            sections.append(PickSection(title: OnlineServiceNames.displayName(for: provider.id, fallback: provider.name), rows: rows))
        }
        guard query.isEmpty else { return sections }
        sections.append(PickSection(title: "", rows: [
            PickRow(id: "connect", icon: .symbol("plus"), title: T("Connect an Online AI…", table: "Composer")) { [self] in
                close(focus: false)
                // The sheet belongs to the window: the popover has to be gone first.
                Task { setup.showsOnlineSetup = true }
            },
            PickRow(id: "settings", icon: .symbol("gearshape"), title: T("AI Settings…", table: "Composer")) { [self] in
                close(focus: false)
                SettingsWindow.shared.show(.ai)
            },
        ], key: "more"))
        return sections
    }

    private func change(_ save: () throws -> Void) {
        do { try save(); close() } catch { problem = error.localizedDescription }
    }

    /// Snapshots and checks: the open list with made-up accounts, without asking Pi.
    func showForSnapshot(_ providers: [PiProvider], query: String = "") {
        catalog.providers = PiProvider.ordered(providers)
        prepare()
        self.query = query
    }
}
