import AppKit
import PippaCore
import SwiftUI

struct PiProviderSettings: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject private var chat = ChatModel.shared
    var embedded = false
    private let providerState = StateObject(wrappedValue: PiProviderSettingsModel())
    private var provider: PiProviderSettingsModel { providerState.wrappedValue }
    private let showServicesState = State(initialValue: false)
    private var showServices: Bool {
        get { showServicesState.wrappedValue }
        nonmutating set { showServicesState.wrappedValue = newValue }
    }
    private let serviceSearchState = State(initialValue: "")
    private var serviceSearch: String {
        get { serviceSearchState.wrappedValue }
        nonmutating set { serviceSearchState.wrappedValue = newValue }
    }
    private let versionSearchState = State(initialValue: "")
    private var versionSearch: String {
        get { versionSearchState.wrappedValue }
        nonmutating set { versionSearchState.wrappedValue = newValue }
    }
    private let confirmDisconnectState = State(initialValue: false)
    private var confirmDisconnect: Bool {
        get { confirmDisconnectState.wrappedValue }
        nonmutating set { confirmDisconnectState.wrappedValue = newValue }
    }
    private let allServicesExpandedState = State(initialValue: false)
    private var allServicesExpanded: Bool {
        get { allServicesExpandedState.wrappedValue }
        nonmutating set { allServicesExpandedState.wrappedValue = newValue }
    }

    private var blocked: Bool { provider.busy || settings.isActiveWork || chat.isAnswering }
    private var active: PiModelSelection? { settings.inferenceSettings.activePiModel }
    private var preferredSelection: PiModelSelection? { active ?? settings.inferenceSettings.handoffModel }

    private var matchingVersions: [PiProvider.Model] {
        (provider.selected?.orderedModels() ?? []).filter {
            versionSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(versionSearch) || $0.id.localizedCaseInsensitiveContains(versionSearch)
        }
    }

    /// Friendly everyday name for a service.
    private func displayName(for item: PiProvider) -> String {
        OnlineServiceNames.displayName(for: item.id, fallback: item.name)
    }

    private var selectedDisplayName: String {
        provider.selected.map(displayName(for:)) ?? T("Online AI", table: "Settings")
    }

    /// The version's display name; its raw ID only when no name is listed.
    private func versionName(_ version: PiProvider.Model) -> String {
        version.name.isEmpty ? version.id : version.name
    }

    private var statusLine: String {
        if settings.inferenceSettings.usesOnlineAI {
            return T("Using %@", table: "Settings", OnlineServiceNames.activeLabel(for: settings.inferenceSettings))
        }
        return T("Off · Pippa uses the AI on this Mac.", table: "Settings")
    }

    var body: some View {
        Group {
            if embedded {
                VStack(alignment: .leading, spacing: 0) {
                    embeddedContent
                }
            } else {
                SettingsSection(title: T("Online AI", table: "Settings")) {
                    SettingsRow(title: statusLine,
                                detail: T("Connect an online AI account for your conversations. You can switch back to this Mac anytime.", table: "Settings"),
                                selectable: true) {
                        if settings.inferenceSettings.usesOnlineAI {
                            Button(T("Use this Mac", table: "Settings")) { useLocal() }.pippa(.quiet).disabled(blocked)
                        }
                    }
                    if provider.providers.isEmpty && provider.loading {
                        SettingsDivider()
                        loadingRow
                    } else if !provider.providers.isEmpty {
                        serviceFields
                    }
                    problemRow
                }
            }
        }
        .onChange(of: provider.selectedID) { _, _ in versionSearch = "" }
        .onAppear { provider.refresh(selection: preferredSelection) }
        .onDisappear { provider.cancel() }
        .sheet(isPresented: Binding(get: { provider.connecting }, set: { if !$0 { provider.cancel() } })) {
            ProviderLoginSheet(provider: provider)
        }
        .confirmationDialog(T("Disconnect %@?", table: "Settings", selectedDisplayName),
                            isPresented: confirmDisconnectState.projectedValue) {
            Button(T("Disconnect", table: "Settings"), role: .destructive) { provider.disconnect(settings: settings) }
            Button(T("Cancel", table: "Settings"), role: .cancel) {}
        } message: {
            Text(T("Pippa will sign out of %@ and switch back to this Mac. You can reconnect anytime.", table: "Settings", selectedDisplayName))
        }
    }

    @ViewBuilder private var embeddedContent: some View {
        if provider.providers.isEmpty && provider.loading {
            loadingRow
        } else if !provider.providers.isEmpty {
            if let selected = provider.selected, selected.configured {
                accountActionsRow(selected)
                SettingsDivider()
            }
            HStack(spacing: Space.xl) {
                Button(T("Refresh list", table: "Settings")) { provider.refresh(online: true) }
                    .pippa(.quiet)
                    .disabled(blocked)
                Spacer()
            }
            .settingsBlock()
            SettingsDivider()
            DisclosureGroup(isExpanded: allServicesExpandedState.projectedValue) {
                VStack(alignment: .leading, spacing: 0) {
                    serviceFields
                }
                .padding(.top, Space.xs)
            } label: {
                Text(T("All services & options…", table: "Settings"))
                    .font(Typo.callout)
                    .foregroundStyle(Theme.ink)
            }
            .settingsBlock()
        }
        problemRow
    }

    private var loadingRow: some View {
        HStack(spacing: Space.m) {
            ProgressView().controlSize(.small)
            Text(T("Loading online AIs…", table: "Settings")).foregroundStyle(Theme.ink2)
        }
        .settingsBlock()
    }

    @ViewBuilder private var problemRow: some View {
        if let problem = provider.problem {
            SettingsDivider()
            HStack(spacing: Space.l) {
                Text(problem)
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.need)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.m)
                if provider.providers.isEmpty {
                    Button(T("Try again", table: "Settings")) { provider.refresh(selection: preferredSelection) }
                        .pippa(.secondary)
                        .disabled(blocked)
                        .fixedSize()
                }
            }
            .settingsBlock()
        }
    }

    /// Plain-language consumer label for a login method instead of raw Pi method names.
    private func methodLabel(_ method: PiProvider.Method, in selected: PiProvider) -> String {
        if OnlineServiceNames.isAPIKeyMethod(method) {
            return T("Enter access key…", table: "Settings")
        }
        let signInMethods = selected.methods.filter { !OnlineServiceNames.isAPIKeyMethod($0) }
        if signInMethods.count == 1 {
            return T("Sign in with %@", table: "Settings", displayName(for: selected))
        }
        return method.name
    }

    private func accountActionsRow(_ selected: PiProvider) -> some View {
        let name = displayName(for: selected)
        return HStack(spacing: Space.l) {
            if selected.configured {
                SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok,
                               text: T("%@ connected", table: "Settings", name))
            } else {
                Text(T("Connect your account", table: "Settings")).foregroundStyle(Theme.ink)
            }
            Spacer(minLength: Space.m)
            if selected.configured {
                HStack(spacing: Space.xl) {
                    if !selected.methods.isEmpty {
                        Menu(T("Reconnect", table: "Settings")) {
                            ForEach(selected.methods) { method in
                                Button(methodLabel(method, in: selected)) { provider.connect(method: method.id) }
                            }
                        }
                        .menuStyle(.borderlessButton)
                        .foregroundStyle(Theme.accent)
                        .fixedSize()
                        .disabled(blocked)
                    }
                    Button(T("Disconnect", table: "Settings")) { confirmDisconnect = true }
                        .pippa(.quiet)
                        .disabled(blocked)
                }
                .fixedSize()
            }
        }
        .settingsBlock()
    }

    @ViewBuilder private var serviceFields: some View {
        if !embedded { SettingsDivider() }
        SettingsRow(title: T("Online service", table: "Settings")) {
            Button { showServices = true } label: {
                HStack(spacing: Space.m) {
                    Text(provider.selected.map(displayName(for:)) ?? T("Choose a service", table: "Settings"))
                    Image(systemName: "chevron.up.chevron.down").font(Typo.caption)
                }
            }
            .pippa(.secondary)
            .disabled(blocked)
            .popover(isPresented: showServicesState.projectedValue) { servicePicker }
        }
        if let selected = provider.selected {
            let serviceName = displayName(for: selected)
            if !embedded {
                SettingsDivider()
                accountActionsRow(selected)
            }
            if !selected.configured || selected.models.isEmpty {
                SettingsDivider()
                VStack(alignment: .leading, spacing: Space.l) {
                    if !selected.configured {
                        OnlineDataFlowStrip(providerName: serviceName)
                    }
                    ForEach(selected.methods) { method in
                        Button(methodLabel(method, in: selected)) { provider.connect(method: method.id) }.pippa(.secondary).disabled(blocked)
                    }
                    SettingsNote(T("Your sign-in is kept on this Mac.", table: "Settings"))
                    if selected.methods.isEmpty {
                        SettingsNote(T("This service needs extra setup outside Pippa. Once it’s set up, refresh the list here.", table: "Settings"))
                    }
                }
                .settingsBlock()
            }
            if selected.configured && !selected.models.isEmpty {
                SettingsDivider()
                versionChooser(selected)
                SettingsDivider()
                HStack(spacing: Space.l) {
                    SettingsNote(T("What you type will be sent to %@. Anything from your Mac goes along only after you check it.", table: "Settings", serviceName))
                    Spacer(minLength: Space.m)
                    Button(T("Use %@", table: "Settings", serviceName)) { useSelected(selected) }
                        .pippa(.primary)
                        .disabled(blocked || !selected.configured || !selected.models.contains(where: { $0.id == provider.modelID })
                                  || (active?.providerID == selected.id && active?.modelID == provider.modelID))
                        .fixedSize()
                }
                .settingsBlock()
            } else if selected.configured {
                SettingsDivider()
                SettingsNote(T("No options are available for this account yet. Refresh or reconnect to try again.", table: "Settings"))
                    .settingsBlock()
            }
        }
        if !embedded {
            SettingsDivider()
            Button(T("Refresh list", table: "Settings")) { provider.refresh(online: true) }
                .pippa(.quiet)
                .disabled(blocked)
                .settingsBlock()
        }
    }

    /// The search field and list of AI versions for the chosen service.
    private func versionChooser(_ selected: PiProvider) -> some View {
        VStack(alignment: .leading, spacing: Space.l) {
            Text(T("Choose a version", table: "Settings")).font(Typo.callout).foregroundStyle(Theme.ink)
            TextField("", text: versionSearchState.projectedValue, prompt: Text(T("Search versions", table: "Settings")))
                .textFieldStyle(.roundedBorder)
                .labelsHidden()
                .accessibilityLabel(T("Search versions", table: "Settings"))
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: Space.xxs) {
                        ForEach(matchingVersions) { version in
                            let chosen = provider.modelID == version.id
                            Button { provider.modelID = version.id } label: {
                                HStack(spacing: Space.m) {
                                    Text(versionName(version)).foregroundStyle(Theme.ink).lineLimit(1)
                                    if version.id == selected.defaultModel { RecommendedBadge() }
                                    Spacer(minLength: Space.xs)
                                    if chosen { Image(systemName: "checkmark").foregroundStyle(Theme.accent) }
                                }
                                .padding(.horizontal, Space.l)
                                .padding(.vertical, Space.m)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(chosen ? Theme.accentTint : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .id(version.id)
                            .disabled(blocked)
                            .accessibilityAddTraits(chosen ? .isSelected : [])
                        }
                        if matchingVersions.isEmpty {
                            Text(T("No matching versions", table: "Settings"))
                                .font(Typo.footnote)
                                .foregroundStyle(Theme.ink2)
                                .padding(Space.l)
                        }
                    }
                    .padding(Space.xs)
                }
                .frame(minHeight: 140, maxHeight: 220)
                // Concentric with the group's 12 pt corners: 8 pt here, 6 pt for the chosen row inside.
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                .onAppear { proxy.scrollTo(provider.modelID, anchor: .center) }
            }
        }
        .settingsBlock()
    }

    private var servicePicker: some View {
        VStack(spacing: Space.m) {
            TextField(T("Search services", table: "Settings"), text: serviceSearchState.projectedValue)
                .textFieldStyle(.roundedBorder)
                .padding(.horizontal, Space.ml)
                .padding(.top, Space.ml)
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(provider.providers.filter { item in
                        let friendly = displayName(for: item)
                        return serviceSearch.isEmpty
                            || friendly.localizedCaseInsensitiveContains(serviceSearch)
                            || item.name.localizedCaseInsensitiveContains(serviceSearch)
                            || item.id.localizedCaseInsensitiveContains(serviceSearch)
                    }) { item in
                        Button {
                            provider.select(item.id, preferredModel: active?.providerID == item.id ? active?.modelID : nil)
                            showServices = false
                        } label: {
                            HStack {
                                Text(displayName(for: item))
                                Spacer()
                                if item.configured { Image(systemName: "checkmark.circle.fill").foregroundStyle(Theme.ok) }
                            }
                            .font(Typo.callout)
                            .foregroundStyle(Theme.ink)
                            .padding(Space.ml)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .frame(width: 360, height: 350)
    }

    private func useLocal() {
        do { try settings.saveInferenceSettings(settings.inferenceSettings.onThisMac()) } catch { provider.report(error) }
    }

    /// Signing in only connects; this button, naming the service, is what sends conversations there.
    private func useSelected(_ selected: PiProvider) {
        guard let model = selected.models.first(where: { $0.id == provider.modelID }) else { return }
        do {
            try settings.saveInferenceSettings(FirstRunSetup.activated(settings.inferenceSettings, provider: selected, model: model))
            if let (roots, agent) = try? PiSession.installation(ProcessInfo.processInfo.environment) {
                PiInstaller(roots: roots).writeOnlineModelEffort(providerID: selected.id, modelID: model.id,
                                                                 supportedEfforts: model.supportedEfforts,
                                                                 agentDirectory: agent)
            }
        } catch { provider.report(error) }
    }
}

struct ProviderLoginSheet: View {
    @ObservedObject var provider: PiProviderSettingsModel
    private let answerState = State(initialValue: "")
    private var answer: String {
        get { answerState.wrappedValue }
        nonmutating set { answerState.wrappedValue = newValue }
    }

    private var serviceName: String {
        provider.selected.map { OnlineServiceNames.displayName(for: $0.id, fallback: $0.name) } ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Text(T("Connect %@", table: "Settings", serviceName)).font(Typo.headline)
            SettingsNote(provider.prompt?.type == "secret"
                         ? T("Pippa keeps your access key on this Mac and uses it only for %@.", table: "Settings", serviceName)
                         : T("Pippa keeps your sign-in on this Mac and uses it only for %@.", table: "Settings", serviceName))
            if !provider.progress.isEmpty {
                ScrollView {
                    Text(provider.progress)
                        .textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 120)
            }
            if let code = provider.deviceCode {
                HStack(spacing: Space.l) {
                    Text(code).font(Typo.body.monospaced()).textSelection(.enabled)
                    Button(T("Copy code", table: "Settings")) {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(code, forType: .string)
                    }
                    .pippa(.secondary)
                }
            }
            if let url = provider.browserURL {
                Button(T("Open sign-in page", table: "Settings")) { NSWorkspace.shared.open(url) }.pippa(.secondary)
            }
            if let prompt = provider.prompt {
                Text(Self.plain(prompt.message, T("Access key", table: "Settings"))).fixedSize(horizontal: false, vertical: true)
                if prompt.type == "select" {
                    ForEach(prompt.options ?? []) { option in
                        Button(option.label) { provider.respond(option.id) }.pippa(.secondary)
                    }
                } else if prompt.type == "secret" {
                    SecureField(Self.plain(prompt.placeholder, T("Enter access key…", table: "Settings")), text: answerState.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submit)
                } else {
                    TextField(prompt.placeholder ?? "", text: answerState.projectedValue)
                        .textFieldStyle(.roundedBorder)
                        .onSubmit(submit)
                }
            } else {
                HStack(spacing: Space.m) {
                    ProgressView().controlSize(.small)
                    Text(T("Waiting for sign-in…", table: "Settings"))
                }
            }
            // One row: the way back, then the one main action when the sheet asks for typed text.
            HStack(spacing: Space.xl) {
                Spacer()
                Button(T("Cancel", table: "Settings")) { answer = ""; provider.cancel() }
                    .keyboardShortcut(.cancelAction)
                    .pippa(.secondary)
                if let prompt = provider.prompt, prompt.type != "select" {
                    Button(T("Continue", table: "Settings"), action: submit)
                        .pippa(.primary)
                        .disabled(prompt.type == "secret" && answer.isEmpty)
                }
            }
        }
        .font(Typo.callout)
        .foregroundStyle(Theme.ink)
        .padding(Space.x3)
        .frame(width: 460)
        .background(Color(nsColor: Theme.chatTint))
        .onChange(of: provider.prompt?.id) { _, _ in answer = "" }
    }

    /// Pi's own words, except its many forms of "Enter OpenRouter API key": those in the app's language and Pippa's word.
    static func plain(_ text: String?, _ key: String) -> String {
        guard let text else { return "" }
        return text.hasSuffix("API key") ? key : text
    }

    private func submit() {
        let value = answer
        answer = ""
        provider.respond(value)
    }
}
