import AppKit
import PippaCore
import SwiftUI

/// Opt-in setup sheet for connecting a model server already running on this Mac (LM Studio, Ollama, or custom
/// OpenAI-compatible loopback server). Every address is restricted to loopback (`127.0.0.1`, `localhost`, `[::1]`)
/// and tested with one short message before anything is saved.
struct LocalServerSheet: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var setup: SetupModel
    var close: () -> Void

    private let _detected: State<[LocalServerClient.DetectedServer]>
    private var detected: [LocalServerClient.DetectedServer] { get { _detected.wrappedValue } nonmutating set { _detected.wrappedValue = newValue } }
    private let _detecting: State<Bool>
    private var detecting: Bool { get { _detecting.wrappedValue } nonmutating set { _detecting.wrappedValue = newValue } }
    private let _preset: State<LocalServerPreset>
    private var preset: LocalServerPreset { get { _preset.wrappedValue } nonmutating set { _preset.wrappedValue = newValue } }
    private let _endpointText: State<String>
    private var endpointText: String { get { _endpointText.wrappedValue } nonmutating set { _endpointText.wrappedValue = newValue } }
    private let _models: State<[LocalServerClient.DiscoveredModel]>
    private var models: [LocalServerClient.DiscoveredModel] { get { _models.wrappedValue } nonmutating set { _models.wrappedValue = newValue } }
    private let _selectedModelID: State<String>
    private var selectedModelID: String { get { _selectedModelID.wrappedValue } nonmutating set { _selectedModelID.wrappedValue = newValue } }
    private let _manualModelID: State<String>
    private var manualModelID: String { get { _manualModelID.wrappedValue } nonmutating set { _manualModelID.wrappedValue = newValue } }
    private let _serverRespondedEmpty: State<Bool>
    private var serverRespondedEmpty: Bool { get { _serverRespondedEmpty.wrappedValue } nonmutating set { _serverRespondedEmpty.wrappedValue = newValue } }
    private let _loadingModels = State(initialValue: false)
    private var loadingModels: Bool { get { _loadingModels.wrappedValue } nonmutating set { _loadingModels.wrappedValue = newValue } }
    private let _testing = State(initialValue: false)
    private var testing: Bool { get { _testing.wrappedValue } nonmutating set { _testing.wrappedValue = newValue } }
    private let _problem = State<String?>(initialValue: nil)
    private var problem: String? { get { _problem.wrappedValue } nonmutating set { _problem.wrappedValue = newValue } }
    private let _userEdited = State(initialValue: false)
    private var userEdited: Bool { get { _userEdited.wrappedValue } nonmutating set { _userEdited.wrappedValue = newValue } }

    private let _detectTask = State<Task<Void, Never>?>(initialValue: nil)
    private var detectTask: Task<Void, Never>? { get { _detectTask.wrappedValue } nonmutating set { _detectTask.wrappedValue = newValue } }
    private let _modelsTask = State<Task<Void, Never>?>(initialValue: nil)
    private var modelsTask: Task<Void, Never>? { get { _modelsTask.wrappedValue } nonmutating set { _modelsTask.wrappedValue = newValue } }
    private let _testTask = State<Task<Void, Never>?>(initialValue: nil)
    private var testTask: Task<Void, Never>? { get { _testTask.wrappedValue } nonmutating set { _testTask.wrappedValue = newValue } }

    private let loadsOnAppear: Bool

    /// `detected` and `loadsOnAppear: false` are for snapshots without touching the network.
    init(settings: SettingsModel, setup: SetupModel, detected: [LocalServerClient.DetectedServer]? = nil,
         loadsOnAppear: Bool = true, close: @escaping () -> Void) {
        self.settings = settings
        self.setup = setup
        self.loadsOnAppear = loadsOnAppear
        self.close = close

        let initialDetected = detected ?? []
        _detected = State(initialValue: initialDetected)
        _detecting = State(initialValue: loadsOnAppear && detected == nil)

        if let saved = settings.inferenceSettings.localServer {
            let address = saved.canonicalBaseURL.isEmpty ? saved.endpoint.absoluteString : saved.canonicalBaseURL
            let matched = initialDetected.first { $0.endpoint.absoluteString == address }
            _preset = State(initialValue: saved.preset)
            _endpointText = State(initialValue: address)
            _models = State(initialValue: matched?.models ?? [])
            _selectedModelID = State(initialValue: saved.modelID)
            _manualModelID = State(initialValue: saved.modelID)
            _serverRespondedEmpty = State(initialValue: matched?.models.isEmpty == true)
        } else if let first = initialDetected.first {
            let firstModel = first.models.first?.id ?? ""
            _preset = State(initialValue: first.preset)
            _endpointText = State(initialValue: first.endpoint.absoluteString)
            _models = State(initialValue: first.models)
            _selectedModelID = State(initialValue: firstModel)
            _manualModelID = State(initialValue: firstModel)
            _serverRespondedEmpty = State(initialValue: first.models.isEmpty)
        } else {
            _preset = State(initialValue: .lmStudio)
            _endpointText = State(initialValue: LocalServerPreset.lmStudio.defaultEndpoint?.absoluteString ?? "http://127.0.0.1:1234/v1")
            _models = State(initialValue: [])
            _selectedModelID = State(initialValue: "")
            _manualModelID = State(initialValue: "")
            _serverRespondedEmpty = State(initialValue: false)
        }
    }

    private var effectiveModelID: String {
        (models.isEmpty ? manualModelID : selectedModelID).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private var canSubmit: Bool {
        !endpointText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !effectiveModelID.isEmpty
            && !settings.isActiveWork
    }

    private var hasEnabledLocalServer: Bool {
        settings.inferenceSettings.localServer?.enabled == true
    }

    private var normalizedTypedEndpoint: String? {
        let trimmed = endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
        return (try? LocalServerConnection.parseEndpoint(trimmed))?.absoluteString
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            VStack(alignment: .leading, spacing: Space.xs) {
                Text(T("Use a Local Model Server", table: "Settings"))
                    .font(Typo.headline)
                    .accessibilityAddTraits(.isHeader)
                SettingsNote(T("Pippa only connects to addresses on this Mac (127.0.0.1, localhost, [::1]).", table: "Settings"))
            }

            detectedSection

            VStack(alignment: .leading, spacing: Space.l) {
                presetPicker
                endpointRow
                modelSection
            }
            .padding(Space.xl)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.card, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
                    .strokeBorder(Theme.hairline, lineWidth: 1)
            }

            VStack(alignment: .leading, spacing: Space.s) {
                note("wrench.and.screwdriver", T("Pippa’s tools and prompts are only tested with her built-in local AI. Load the model with at least a 32k context window on your server.", table: "Settings"))
                note("laptopcomputer", T("Make sure the model itself runs on this Mac, not in the server’s cloud.", table: "Settings"))
            }

            if let problem { SettingsProblem(problem) }

            HStack(spacing: Space.l) {
                if hasEnabledLocalServer {
                    Button(setup.lead == .online ? T("Disconnect", table: "Settings") : T("Use Built-in AI", table: "Settings")) {
                        disconnect()
                    }
                    .pippa(.quiet)
                    .disabled(testing || settings.isActiveWork)
                }
                Spacer()
                Button(T("Cancel", table: "Settings")) {
                    cancelTasks()
                    close()
                }
                .keyboardShortcut(.cancelAction)
                .pippa(.secondary)
                Button(testing ? T("Testing…", table: "Settings") : T("Test & Use", table: "Settings")) {
                    testAndUse()
                }
                .pippa(.primary)
                .disabled(testing || !canSubmit)
            }
        }
        .font(Typo.callout)
        .foregroundStyle(Theme.ink)
        .padding(Space.x3)
        .frame(width: 520)
        .background(Color(nsColor: Theme.chatTint))
        .onAppear {
            if loadsOnAppear { startDetection() }
        }
        .onDisappear { cancelTasks() }
    }

    private func note(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: symbol).font(Typo.caption).foregroundStyle(Theme.ink3).frame(width: 16).accessibilityHidden(true)
            SettingsNote(text)
        }
    }

    @ViewBuilder private var detectedSection: some View {
        if detecting {
            HStack(spacing: Space.m) {
                ProgressView().controlSize(.small)
                Text(T("Looking for LM Studio and Ollama on this Mac…", table: "Settings"))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
            }
        } else if !detected.isEmpty {
            VStack(alignment: .leading, spacing: Space.m) {
                Text(T("Detected on this Mac", table: "Settings"))
                    .font(Typo.callout.weight(.semibold))
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                VStack(spacing: Space.s) {
                    ForEach(detected) { server in
                        detectedRow(server)
                    }
                }
            }
        }
    }

    private func detectedRow(_ server: LocalServerClient.DetectedServer) -> some View {
        let isSelected = normalizedTypedEndpoint == server.endpoint.absoluteString
        let shape = RoundedRectangle(cornerRadius: Radius.card, style: .continuous)
        let models = switch server.models.count {
        case 0: T("No models loaded", table: "Settings")
        case 1: T("1 model", table: "Settings")
        default: T("%lld models", table: "Settings", server.models.count)
        }
        return Button {
            userEdited = true
            selectDetected(server)
        } label: {
            HStack(spacing: Space.l) {
                SettingsIcon(symbol: "server.rack")
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(server.preset.displayName)
                        .font(Typo.callout.weight(.medium))
                        .foregroundStyle(Theme.ink)
                    Text(verbatim: server.endpoint.absoluteString)
                        .font(Typo.caption.monospaced())
                        .foregroundStyle(Theme.ink2)
                        .lineLimit(1)
                }
                Spacer(minLength: Space.m)
                Text(models).font(Typo.footnote).foregroundStyle(Theme.ink2)
                HStack(spacing: Space.xs) {
                    Circle().fill(Theme.ok).frame(width: 6, height: 6).accessibilityHidden(true)
                    Text(T("Running", table: "Settings")).font(Typo.caption.weight(.medium)).foregroundStyle(Theme.ok)
                }
                .padding(.horizontal, Space.m)
                .padding(.vertical, Space.xxs)
                .background(Theme.okTint, in: Capsule())
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.ml)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.accentTint : Theme.chatCard, in: shape)
            .overlay { shape.strokeBorder(isSelected ? Theme.accent.opacity(0.45) : Theme.hairline, lineWidth: 1) }
            .contentShape(shape)
        }
        .buttonStyle(.plain)
        .disabled(testing)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private var presetPicker: some View {
        Picker(T("Server", table: "Settings"), selection: Binding(
            get: { preset },
            set: { next in
                userEdited = true
                selectPreset(next)
            }
        )) {
            ForEach(LocalServerPreset.allCases) { choice in
                Text(choice.displayName).tag(choice)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
        .disabled(testing)
        .accessibilityLabel(T("Server", table: "Settings"))
    }

    private var endpointRow: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(T("Local server address", table: "Settings"))
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
            HStack(spacing: Space.m) {
                TextField("", text: Binding(
                    get: { endpointText },
                    set: { value in
                        let before = normalizedTypedEndpoint
                        userEdited = true
                        endpointText = value
                        problem = nil
                        // Another address is another server: the models of the one before don't belong to it.
                        // What stands in the field for the model stays.
                        if normalizedTypedEndpoint != before { forgetModels() }
                        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                        if let parsed = try? LocalServerConnection.parseEndpoint(trimmed) {
                            preset = LocalServerPreset.infer(from: parsed)
                        }
                    }
                ), prompt: Text(verbatim: "http://127.0.0.1:1234/v1"))
                    .textFieldStyle(.roundedBorder)
                    .font(Typo.callout.monospaced())
                    .disabled(testing)
                    .onSubmit { refreshModels() }
                    .accessibilityLabel(T("Local server address", table: "Settings"))

                Button(T("Refresh Models", table: "Settings")) {
                    refreshModels()
                }
                .pippa(.secondary)
                .disabled(loadingModels || testing)
                .fixedSize()
            }
        }
    }

    @ViewBuilder private var modelSection: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Text(models.isEmpty ? T("Model ID", table: "Settings") : T("Model", table: "Settings"))
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
            if loadingModels {
                HStack(spacing: Space.m) {
                    ProgressView().controlSize(.small)
                    Text(T("Loading models…", table: "Settings"))
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink2)
                }
                .padding(.vertical, Space.xs)
            } else if !models.isEmpty {
                Picker(T("Model", table: "Settings"), selection: _selectedModelID.projectedValue) {
                    ForEach(models) { model in
                        Text(model.name).tag(model.id)
                    }
                }
                .labelsHidden()
                .disabled(testing)
                .onChange(of: selectedModelID) { _, next in
                    manualModelID = next
                    problem = nil
                }
            } else {
                if serverRespondedEmpty {
                    SettingsNote(T("Server is running, but no model is loaded yet. Load a model there, then refresh.", table: "Settings"))
                        .padding(.bottom, Space.xxs)
                }
                TextField("", text: Binding(
                    get: { manualModelID },
                    set: { value in
                        userEdited = true
                        manualModelID = value
                        selectedModelID = value
                        problem = nil
                    }
                ), prompt: Text(T("Model ID on your server", table: "Settings")))
                    .textFieldStyle(.roundedBorder)
                    .disabled(testing)
                    .onSubmit { if canSubmit && !testing { testAndUse() } }
                    .accessibilityLabel(T("Model ID", table: "Settings"))
            }
        }
    }

    // MARK: Actions

    private func startDetection() {
        detectTask?.cancel()
        detecting = true
        detectTask = Task {
            let found = await LocalServerClient.detectRunning()
            guard !Task.isCancelled else { return }
            detected = found
            detecting = false

            if let saved = settings.inferenceSettings.localServer {
                if let match = found.first(where: { $0.endpoint.absoluteString == saved.canonicalBaseURL }) {
                    if !userEdited { applyModels(match.models) }
                } else if !userEdited {
                    refreshModels(quiet: true)
                }
            } else if let first = found.first, !userEdited {
                selectDetected(first)
            }
        }
    }

    private func selectDetected(_ server: LocalServerClient.DetectedServer) {
        modelsTask?.cancel()
        loadingModels = false
        problem = nil
        preset = server.preset
        endpointText = server.endpoint.absoluteString
        applyModels(server.models)
    }

    private func selectPreset(_ next: LocalServerPreset) {
        preset = next
        problem = nil
        guard let defaultURL = next.defaultEndpoint else { return }
        if let match = detected.first(where: { $0.endpoint == defaultURL }) {
            selectDetected(match)
            return
        }
        endpointText = defaultURL.absoluteString
        forgetModels()
        refreshModels(quiet: true)
    }

    private func forgetModels() {
        modelsTask?.cancel()
        loadingModels = false
        if !models.isEmpty {
            selectedModelID = ""
            manualModelID = ""
        }
        models = []
        serverRespondedEmpty = false
    }

    private func applyModels(_ fetched: [LocalServerClient.DiscoveredModel]) {
        models = fetched
        serverRespondedEmpty = fetched.isEmpty
        guard !fetched.isEmpty else { return }
        let current = effectiveModelID
        if fetched.contains(where: { $0.id == current }) {
            selectedModelID = current
            manualModelID = current
        } else if let first = fetched.first?.id {
            selectedModelID = first
            manualModelID = first
        }
    }

    private func refreshModels(quiet: Bool = false) {
        modelsTask?.cancel()
        problem = nil
        let trimmed = endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
        let url: URL
        do {
            url = try LocalServerConnection.parseEndpoint(trimmed)
        } catch {
            models = []
            serverRespondedEmpty = false
            if !quiet { problem = error.localizedDescription }
            return
        }
        loadingModels = true
        modelsTask = Task {
            do {
                let fetched = try await LocalServerClient.fetchModels(at: url)
                guard !Task.isCancelled else { return }
                loadingModels = false
                applyModels(fetched)
            } catch is CancellationError {
                loadingModels = false
            } catch {
                guard !Task.isCancelled else { return }
                loadingModels = false
                models = []
                serverRespondedEmpty = false
                if !quiet { problem = error.localizedDescription }
            }
        }
    }

    private func testAndUse() {
        problem = nil
        let trimmedEndpoint = endpointText.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = effectiveModelID
        let candidate: LocalServerConnection
        do {
            let url = try LocalServerConnection.parseEndpoint(trimmedEndpoint)
            let discovered = models.first { $0.id == trimmedModel }
            let modelName = discovered.flatMap { $0.name == $0.id ? nil : $0.name }
            let inferred = LocalServerPreset.infer(from: url)
            let serverName = inferred == .custom ? nil : inferred.displayName
            let contextWindow = discovered?.contextWindow ?? 32768
            candidate = try LocalServerConnection(
                endpoint: url,
                modelID: trimmedModel,
                modelName: modelName,
                serverName: serverName,
                contextWindow: contextWindow,
                enabled: true
            ).validated()
        } catch {
            problem = error.localizedDescription
            return
        }

        testTask?.cancel()
        testing = true
        testTask = Task {
            do {
                try await LocalServerClient.testConnection(candidate)
                guard !Task.isCancelled else { return }
                try settings.useLocalServer(candidate)
                testing = false
                close()
            } catch is CancellationError {
                testing = false
            } catch {
                guard !Task.isCancelled else { return }
                testing = false
                problem = error.localizedDescription
            }
        }
    }

    private func disconnect() {
        cancelTasks()
        do {
            try settings.useBuiltInLocalAI()
            close()
        } catch {
            problem = error.localizedDescription
        }
    }

    private func cancelTasks() {
        detectTask?.cancel()
        detectTask = nil
        modelsTask?.cancel()
        modelsTask = nil
        testTask?.cancel()
        testTask = nil
    }
}
