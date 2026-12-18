import AppKit
import PippaCore
import SwiftUI

/// First run, the online way: pick a familiar online AI (ChatGPT, Claude, Google Gemini), sign in, then switch it on
/// with one button naming that service. Signing in alone changes nothing about where answers come from. The chat window
/// behind keeps its draft and attachments; a download on this Mac keeps going.
struct OnlineSetupSheet: View {
    @ObservedObject var settings: SettingsModel
    @ObservedObject var setup: SetupModel
    var close: () -> Void
    private let providerState: StateObject<PiProviderSettingsModel>
    private var provider: PiProviderSettingsModel { providerState.wrappedValue }
    private let pickedState: State<String?>
    private var picked: String? {
        get { pickedState.wrappedValue }
        nonmutating set { pickedState.wrappedValue = newValue }
    }
    private let moreProvidersOpenState = State(initialValue: false)
    private let accessKeyOpenState = State(initialValue: false)
    private let modelSearchState = State(initialValue: "")
    private var modelSearch: String {
        get { modelSearchState.wrappedValue }
        nonmutating set { modelSearchState.wrappedValue = newValue }
    }
    private let loadsOnAppear: Bool

    /// `provider`, `picked` and `loadsOnAppear: false` are for snapshots, which can't sign in.
    init(settings: SettingsModel, setup: SetupModel, provider: PiProviderSettingsModel = PiProviderSettingsModel(),
         picked: String? = nil, loadsOnAppear: Bool = true, close: @escaping () -> Void) {
        self.settings = settings; self.setup = setup; self.close = close
        providerState = StateObject(wrappedValue: provider)
        pickedState = State(initialValue: picked)
        self.loadsOnAppear = loadsOnAppear
    }

    private var pickedProvider: PiProvider? { picked.flatMap { id in provider.providers.first { $0.id == id } } }

    private func serviceName(_ item: PiProvider) -> String {
        OnlineServiceNames.displayName(for: item.id, fallback: item.name)
    }

    private var stage: FirstRunSetup.OnlineStage {
        FirstRunSetup.onlineStage(providers: provider.providers, picked: pickedProvider, modelID: provider.modelID,
                                  loading: provider.loading, connecting: provider.connecting, failed: provider.problem != nil,
                                  active: settings.inferenceSettings.activePiModel)
    }

    private var confirmsProvider: Bool {
        switch stage {
        case .activate, .inUse: true
        default: false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: Space.xl) {
            Text(T("Use an Online AI", table: "Settings")).font(Typo.headline)
            // The confirmation step says once where data goes; the strip belongs to the steps before it.
            if !confirmsProvider {
                OnlineDataFlowStrip(providerName: pickedProvider.map(serviceName))
            }
            content
            if let problem = provider.problem, stage != .unavailable {
                Text(problem).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
            }
            if case .downloading = setup.state {
                SettingsNote(T("The download for this Mac keeps going.", table: "Settings"))
            }
            HStack(spacing: Space.xl) {
                Spacer()
                if picked != nil {
                    Button(T("Back", table: "Views")) {
                        picked = nil
                        provider.problem = nil
                        accessKeyOpenState.wrappedValue = false
                        modelSearch = ""
                    }
                    .pippa(.quiet).disabled(provider.busy)
                }
                Button(T("Cancel", table: "Settings")) { provider.cancel(); close() }.keyboardShortcut(.cancelAction).pippa(.secondary)
                primaryButton
            }
        }
        .font(Typo.callout).foregroundStyle(Theme.ink)
        .padding(Space.x3).frame(width: 520)
        .background(Color(nsColor: Theme.chatTint))
        .onAppear { if loadsOnAppear { provider.refresh(selection: settings.inferenceSettings.activePiModel) } }
        .onDisappear { provider.cancel() }
        .sheet(isPresented: Binding(get: { provider.connecting }, set: { if !$0 { provider.cancel() } })) {
            ProviderLoginSheet(provider: provider)
        }
    }

    @ViewBuilder private var content: some View {
        switch stage {
        case .loading:
            HStack(spacing: Space.m) {
                ProgressView().controlSize(.small)
                Text(T("Getting online AIs ready…", table: "Settings"))
            }
        case .unavailable:
            HStack(spacing: Space.l) {
                Text(provider.problem ?? T("Online AIs aren’t available right now. Please try again.", table: "Settings"))
                    .font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: Space.m)
                Button(T("Try again", table: "Settings")) { provider.refresh(selection: settings.inferenceSettings.activePiModel) }
                    .pippa(.secondary).disabled(provider.busy).fixedSize()
            }
        case .choose:
            let partitioned = OnlineServiceNames.partition(provider.providers)
            let connectableMore = partitioned.more.filter { $0.configured || !$0.methods.isEmpty }
            let primary = partitioned.primary.isEmpty ? connectableMore : partitioned.primary
            let overflow = partitioned.primary.isEmpty ? [] : connectableMore
            VStack(alignment: .leading, spacing: Space.m) {
                VStack(spacing: Space.xs) {
                    ForEach(primary) { item in
                        serviceRow(item)
                    }
                }
                if !overflow.isEmpty {
                    DisclosureGroup(isExpanded: moreProvidersOpenState.projectedValue) {
                        ScrollView {
                            VStack(spacing: Space.xs) {
                                ForEach(overflow) { item in
                                    serviceRow(item)
                                }
                            }
                            .padding(.top, Space.xs)
                        }
                        .frame(maxHeight: 180)
                    } label: {
                        Text(T("More online AIs…", table: "Settings"))
                            .font(Typo.footnote.weight(.medium))
                            .foregroundStyle(Theme.ink2)
                    }
                }
            }
        case .signIn(let item), .signingIn(let item):
            let name = serviceName(item)
            let signInMethods = item.methods.filter { !OnlineServiceNames.isAPIKeyMethod($0) }
            let keyMethods = item.methods.filter { OnlineServiceNames.isAPIKeyMethod($0) }
            VStack(alignment: .leading, spacing: Space.l) {
                Text(T("Sign in to %@", table: "Settings", name)).font(Typo.callout.weight(.semibold))
                if item.methods.isEmpty {
                    SettingsNote(T("This online AI needs to be set up outside Pippa first. Once it’s ready, come back and try again.", table: "Settings"))
                } else if !signInMethods.isEmpty {
                    if signInMethods.count == 1 {
                        Button(T("Sign in with %@", table: "Settings", name)) {
                            provider.connect(method: signInMethods[0].id)
                        }
                        .pippa(.primary)
                        .disabled(provider.busy)
                    } else {
                        ForEach(Array(signInMethods.enumerated()), id: \.element.id) { index, method in
                            Button(method.name) { provider.connect(method: method.id) }
                                .pippa(index == 0 ? .primary : .secondary)
                                .disabled(provider.busy)
                        }
                    }
                    if !keyMethods.isEmpty {
                        DisclosureGroup(isExpanded: accessKeyOpenState.projectedValue) {
                            VStack(alignment: .leading, spacing: Space.s) {
                                ForEach(keyMethods) { method in
                                    Button(keyMethods.count == 1 ? T("Enter access key…", table: "Settings") : method.name) {
                                        provider.connect(method: method.id)
                                    }
                                    .pippa(.secondary)
                                    .disabled(provider.busy)
                                }
                            }
                            .padding(.top, Space.xs)
                        } label: {
                            Text(T("Use your own access key", table: "Settings"))
                                .font(Typo.footnote.weight(.medium))
                                .foregroundStyle(Theme.ink2)
                        }
                    }
                } else {
                    ForEach(Array(keyMethods.enumerated()), id: \.element.id) { index, method in
                        Button(keyMethods.count == 1 ? T("Enter access key…", table: "Settings") : method.name) {
                            provider.connect(method: method.id)
                        }
                        .pippa(index == 0 ? .primary : .secondary)
                        .disabled(provider.busy)
                    }
                }
                SettingsNote(T("Signing in doesn’t switch anything yet: you choose afterwards.", table: "Settings"))
            }
        case .noModels:
            if provider.loading { ProgressView().controlSize(.small) }
            SettingsNote(T("Pippa couldn’t find an available option for this account yet. Try again or reconnect.", table: "Settings"))
            Button(T("Try again", table: "Settings")) { provider.refresh(online: true) }.pippa(.secondary).disabled(provider.busy)
        case .chooseModel(let item):
            let matching = item.orderedModels().filter {
                modelSearch.isEmpty || $0.name.localizedCaseInsensitiveContains(modelSearch) || $0.id.localizedCaseInsensitiveContains(modelSearch)
            }
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(spacing: Space.m) {
                    Text(serviceName(item)).font(Typo.callout.weight(.semibold))
                    SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok, text: T("Connected", table: "Settings"))
                }
                Text(T("Choose an option", table: "Settings")).foregroundStyle(Theme.ink2)
                if item.models.count > 6 {
                    TextField("", text: modelSearchState.projectedValue, prompt: Text(T("Search", table: "App")))
                        .textFieldStyle(.roundedBorder).labelsHidden().accessibilityLabel(T("Search", table: "App"))
                }
                ScrollView {
                    LazyVStack(spacing: Space.xxs) {
                        ForEach(matching) { model in
                            Button { provider.modelID = model.id } label: {
                                HStack(spacing: Space.m) {
                                    Text(model.name.isEmpty ? model.id : model.name).foregroundStyle(Theme.ink).lineLimit(1)
                                    if model.id == item.defaultModel { RecommendedBadge() }
                                    Spacer(minLength: Space.xs)
                                    Image(systemName: "chevron.right").font(Typo.caption).foregroundStyle(Theme.ink3)
                                }
                                .padding(.horizontal, Space.l).padding(.vertical, Space.m)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }.buttonStyle(.plain).disabled(provider.busy)
                        }
                        if matching.isEmpty {
                            Text(T("Nothing found", table: "App")).font(Typo.footnote).foregroundStyle(Theme.ink2)
                                .padding(Space.l)
                        }
                    }.padding(Space.xs)
                }
                .frame(minHeight: 120, maxHeight: 200)
                .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            }
        case .activate(let item, let model):
            connected(item, isRecommended: model.id == item.defaultModel)
        case .inUse(let item):
            connected(item, isRecommended: false)
        }
    }

    private func serviceRow(_ item: PiProvider) -> some View {
        let name = serviceName(item)
        let subtitle = OnlineServiceNames.subtitle(for: item.id)
        return Button { pick(item) } label: {
            HStack(spacing: Space.m) {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(name).font(Typo.callout.weight(.medium)).foregroundStyle(Theme.ink)
                    if let subtitle, !item.configured {
                        Text(subtitle).font(Typo.footnote).foregroundStyle(Theme.ink2)
                    }
                }
                Spacer(minLength: Space.m)
                if item.configured {
                    SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok, text: T("Connected", table: "Settings"))
                }
                Image(systemName: "chevron.right").font(Typo.caption).foregroundStyle(Theme.ink3)
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.ml)
            .background(Theme.fill, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(provider.busy)
    }

    private func connected(_ item: PiProvider, isRecommended: Bool = false) -> some View {
        let name = serviceName(item)
        return VStack(alignment: .leading, spacing: Space.m) {
            HStack(spacing: Space.m) {
                Text(name).font(Typo.callout.weight(.semibold))
                SettingsStatus(symbol: "checkmark.circle.fill", color: Theme.ok, text: T("Connected", table: "Settings"))
                if isRecommended { RecommendedBadge() }
            }
            Text(isRecommended
                 ? T("Ready with the recommended setting", table: "Settings")
                 : T("Ready to use", table: "Settings"))
                .foregroundStyle(Theme.ink2)
            SettingsNote(T("What you type will be sent to %@. Anything from your Mac goes along only after you check it.", table: "Settings", name))
        }
    }

    @ViewBuilder private var primaryButton: some View {
        switch stage {
        case .activate(let item, let model):
            Button(T("Use %@", table: "Settings", serviceName(item))) { activate(item, model) }
                .pippa(.primary).disabled(provider.busy)
        case .inUse:
            Button(T("Done", table: "Views")) { close() }.pippa(.primary)
        default:
            EmptyView()
        }
    }

    private func pick(_ item: PiProvider) {
        let active = settings.inferenceSettings.activePiModel
        provider.select(item.id, preferredModel: active?.providerID == item.id ? active?.modelID : nil)
        picked = item.id
        accessKeyOpenState.wrappedValue = false
        modelSearch = ""
        // A signed-in account lists its models only after an online catalog; one click, no sign-in.
        if item.configured && item.models.isEmpty { provider.refresh(online: true) }
    }

    private func activate(_ item: PiProvider, _ model: PiProvider.Model) {
        do {
            try settings.saveInferenceSettings(FirstRunSetup.activated(settings.inferenceSettings, provider: item, model: model))
            if let (roots, agent) = try? PiSession.installation(ProcessInfo.processInfo.environment) {
                PiInstaller(roots: roots).writeOnlineModelEffort(providerID: item.id, modelID: model.id,
                                                                 supportedEfforts: model.supportedEfforts,
                                                                 agentDirectory: agent)
            }
            close()
        } catch { provider.report(error) }
    }
}
