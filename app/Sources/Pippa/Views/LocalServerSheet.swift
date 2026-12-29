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

    @State private var detected: [LocalServerClient.DetectedServer]
    @State private var detecting: Bool
    @State private var preset: LocalServerPreset
    @State private var endpointText: String
    @State private var models: [LocalServerClient.DiscoveredModel]
    @State private var selectedModelID: String
    @State private var manualModelID: String
    @State private var serverRespondedEmpty: Bool
    @State private var loadingModels = false
    @State private var testing = false
    @State private var problem: String?
    @State private var userEdited = false

    @State private var detectTask: Task<Void, Never>?
    @State private var modelsTask: Task<Void, Never>?
    @State private var testTask: Task<Void, Never>?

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
            Text(T("Use a Local Model Server", table: "Settings"))
                .font(Typo.headline)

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
                SettingsNote(T("Pippa’s tools and prompts are only tested with her built-in local AI. How well tool calls work depends on the model you choose.", table: "Settings"))
                SettingsNote(T("Pippa only connects to addresses on this Mac (127.0.0.1, localhost, [::1]). Make sure the model itself runs locally on your Mac.", table: "Settings"))
            }

            if let problem {
                Text(problem)
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.need)
                    .fixedSize(horizontal: false, vertical: true)
            }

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

    @ViewBuilder private var detectedSection: some View {
        if detecting {
            HStack(spacing: Space.m) {
                ProgressView().controlSize(.small)
                Text(T("Looking for LM Studio and Ollama on this Mac…", table: "Settings"))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink2)
            }
        } else if !detected.isEmpty {
            VStack(alignment: .leading, spacing: Space.s) {
                Text(T("Detected on this Mac", table: "Settings"))
                    .font(Typo.footnote.weight(.medium))
                    .foregroundStyle(Theme.ink2)
                VStack(spacing: Space.xs) {
                    ForEach(detected) { server in
                        detectedRow(server)
                    }
                }
            }
        }
    }

    private func detectedRow(_ server: LocalServerClient.DetectedServer) -> some View {
        let isSelected = normalizedTypedEndpoint == server.endpoint.absoluteString
        let statusText: String
        if server.models.isEmpty {
            statusText = T("Running", table: "Settings") + " · " + T("No models loaded", table: "Settings")
        } else if server.models.count == 1 {
            statusText = T("Running", table: "Settings") + " · " + T("1 model", table: "Settings")
        } else {
            statusText = T("Running", table: "Settings") + " · " + T("%lld models", table: "Settings", server.models.count)
        }
        return Button {
            userEdited = true
            selectDetected(server)
        } label: {
            HStack(spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(server.preset.displayName)
                        .font(Typo.callout.weight(.medium))
                        .foregroundStyle(Theme.ink)
                    Text(verbatim: server.endpoint.absoluteString)
                        .font(Typo.caption.monospaced())
                        .foregroundStyle(Theme.ink3)
                        .lineLimit(1)
                }
                Spacer(minLength: Space.m)
                SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok, text: statusText)
            }
            .padding(.horizontal, Space.l)
            .padding(.vertical, Space.ml)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(isSelected ? Theme.accentTint : Theme.fill,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .overlay {
                if isSelected {
                    RoundedRectangle(cornerRadius: Radius.control, style: .continuous)
                        .strokeBorder(Theme.accent.opacity(0.45), lineWidth: 1)
                }
            }
            .contentShape(Rectangle())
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
            Text(T("Server address", table: "Settings"))
                .font(Typo.footnote)
                .foregroundStyle(Theme.ink2)
            HStack(spacing: Space.m) {
                TextField("", text: Binding(
                    get: { endpointText },
                    set: { value in
                        userEdited = true
                        endpointText = value
                        problem = nil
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
                    .accessibilityLabel(T("Server address", table: "Settings"))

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
                Picker(T("Model", table: "Settings"), selection: $selectedModelID) {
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
        models = []
        serverRespondedEmpty = false
        refreshModels(quiet: true)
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
