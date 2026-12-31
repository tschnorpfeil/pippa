import AppKit
import Combine
import Foundation
import Network
import PippaCore

/// Setting up the AI on this Mac: Pi, Node, the model folder and models.json happen quietly (`PiSetupFlow`); the only
/// question is the download. An online AI chosen in Settings needs none of this.
@MainActor
final class SetupModel: ObservableObject {
    @Published var showsOnlineSetup = false
    @Published var showsLocalServerSetup = false
    static let shared = SetupModel()

    @Published private var status = PiSetupStatus()
    var state: PiSetupState { status.state }
    /// An update brought a stronger AI for this Mac: the offer, its download, or what went wrong. The earlier one keeps
    /// answering, so `state` stays `.ready`. `nil`: nothing to offer.
    var upgrade: PiSetupState? { status.upgrade }
    /// The person put the stronger AI off: the start page stays free of it, Settings keeps the offer.
    @Published private(set) var isUpgradePostponed = false
    /// True while the initial local-setup check is running on a Mac that isn't already ready, so Welcome doesn't
    /// briefly flash an inactive composer before `.askDownload` settles.
    @Published private(set) var isCheckingInitialState = false
    /// True while a started download is paused waiting for the internet connection to return.
    @Published private(set) var isWaitingForNetwork = false
    /// True when the current connection is a hotspot or Low Data Mode.
    @Published private(set) var isExpensiveNetwork = false
    /// Briefly true for 6 seconds after a download completes and Pippa becomes ready.
    @Published private(set) var justBecameReady = false

    let hardware = MacHardware.summary()
    private var flow: PiSetupFlow?
    private var roots: PiInstallRoots?
    private var task: Task<Void, Never>?
    private var readyFlashTask: Task<Void, Never>?
    private nonisolated(unsafe) var activeObserver: NSObjectProtocol?
    private nonisolated(unsafe) var pathMonitor: NWPathMonitor?
    private var isSnapshot = false
    private var lastProgressAt = Date.distantPast
    /// The running attempt (`begin`, `load`): results and progress of an older, cancelled one are dropped.
    private var attemptID = UUID()
    private var resumeConsent = false
    /// True once the person consented to download (loaded from saved consent or clicked "Set Up on This Mac").
    private var hadDownloadConsent = false

    var isReady: Bool { status.isReady }
    /// The name of the AI on this Mac ("Qwen 4 35B"), as its conversations start it (`PiSession`): while a stronger one
    /// waits to be loaded, the earlier one. Known once it is ready.
    @Published private(set) var localModel: String?

    private func readLocalModel() {
        guard isReady, let id = try? PiSession.installTarget(ProcessInfo.processInfo.environment).model else { localModel = nil; return }
        localModel = ModelCatalog.bundled().model(id)?.label ?? id
    }
    /// An online AI is switched on in Settings: Pippa can answer without the download.
    /// Reads the settings in memory (`SettingsModel`), never from disk: SwiftUI asks this on every redraw.
    var usesOnlineAI: Bool {
        let settings = SettingsModel.shared.inferenceSettings
        return settings.usesOnlineAI
    }
    /// The person's own model server on this Mac (LM Studio, Ollama, …) is switched on in Settings.
    var usesLocalServer: Bool { SettingsModel.shared.inferenceSettings.usesLocalServer }
    /// Either Pippa's built-in AI or the person's own configured model server on this Mac can answer locally.
    var hasLocalAI: Bool { isReady || SettingsModel.shared.inferenceSettings.configuredLocalServer != nil }
    var canAnswer: Bool { hasLocalAI || usesOnlineAI }
    /// The setup card shows: a question, a download or a problem, and no online AI or local server in use already.
    var needsAttention: Bool { FirstRunSetup.needsAttention(state, usesOnlineAI: usesOnlineAI, usesLocalServer: usesLocalServer) }
    /// What the setup card draws: the stronger AI while there is one to load, otherwise the setup itself.
    var shown: PiSetupState { status.shown }
    /// The start page offers the stronger AI below the composer.
    var offersUpgrade: Bool { upgrade != nil && !isUpgradePostponed && !usesOnlineAI && !usesLocalServer }
    /// Online leads on the card only when this Mac can't run the AI itself.
    var lead: FirstRunSetup.Lead { FirstRunSetup.lead(state) }

    /// Snapshots only: they cannot click "Details", so the card starts with it open.
    private(set) var detailsOpenForSnapshot = false

    /// Snapshots only.
    func showForSnapshot(_ state: PiSetupState, upgrade: PiSetupState? = nil, detailsOpen: Bool = false) {
        isSnapshot = true
        stopPathMonitor()
        readyFlashTask?.cancel()
        readyFlashTask = nil
        status = PiSetupStatus(state: state, upgrade: upgrade)
        isUpgradePostponed = false
        detailsOpenForSnapshot = detailsOpen
        localModel = status.isReady ? "Qwen 4 35B" : nil
        isCheckingInitialState = false
        isWaitingForNetwork = false
        isExpensiveNetwork = false
        justBecameReady = false
    }

    private init() {
        let env = ProcessInfo.processInfo.environment
        guard let payload = PiPayload.locate(environment: env) else {
            status = PiSetupStatus(state: .failed(PiSetupProblem(.payloadMissing(env["PIPPA_PI_PAYLOAD"] ?? "Contents/Resources/pi-payload"))))
            return
        }
        let roots = PiInstallRoots.forApp(payload: payload, environment: env)
        let saved = PippaSettings.load(from: roots.support)
        let choice: ModelChoice
        switch ModelSelector.choose(physicalMemory: ProcessInfo.processInfo.physicalMemory) {
        case .success(let fits): choice = fits
        case .failure(let error):
            status = PiSetupStatus(state: .failed(PiSetupProblem(message: error.localizedDescription, details: "No local model fits this Mac", canRetry: false)))
            return
        }
        self.roots = roots
        let localFlow = PiSetupFlow(roots: roots, model: choice.model, contextWindow: choice.ctx)
        flow = localFlow
        // An interrupted download goes on by itself: the person already said yes.
        if saved.downloadConsent == choice.model.key {
            resumeConsent = true
            hadDownloadConsent = true
        }
        isUpgradePostponed = saved.postponedModel == choice.model.key
        let wasReady = localFlow.installer.state.steps[PiInstallStep.ready.rawValue]?.status == "done"
            && localFlow.runtime?.isInstalled == true
        let isInstalled = localFlow.installer.modelDirectory(choice.model).map { ModelDownloader(directory: $0).isInstalled(choice.model) } == true
        // After an update that brought a stronger AI the earlier one answers: no "Getting Pippa ready…" page either.
        isCheckingInitialState = !usesOnlineAI && !usesLocalServer && !(wasReady && (isInstalled || localFlow.installedEarlierModel != nil))
        startObservers(monitorNetwork: !(wasReady && isInstalled) && !usesOnlineAI && !usesLocalServer)
    }

    deinit {
        pathMonitor?.cancel()
        if let activeObserver {
            NotificationCenter.default.removeObserver(activeObserver)
        }
        task?.cancel()
        readyFlashTask?.cancel()
    }

    private func stopPathMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
    }

    private func startObservers(monitorNetwork: Bool) {
        if monitorNetwork {
            // Warm up NetworkWatch so online/expensive state is populated before the first download click.
            _ = NetworkWatch.shared
            isExpensiveNetwork = NetworkWatch.shared.expensive

            let monitor = NWPathMonitor()
            monitor.pathUpdateHandler = { [weak self] path in
                let expensive = path.isExpensive || path.isConstrained
                Task { @MainActor in
                    guard let self, !self.isSnapshot else { return }
                    if self.isExpensiveNetwork != expensive {
                        self.isExpensiveNetwork = expensive
                    }
                }
            }
            monitor.start(queue: DispatchQueue(label: "pippa.setup.network"))
            pathMonitor = monitor
        }

        activeObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didBecomeActiveNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self, !self.isSnapshot, !self.usesOnlineAI, !self.usesLocalServer, self.task == nil else { return }
                if case .failed(let problem) = self.state, problem.isOutOfSpace {
                    self.begin()
                }
            }
        }
    }

    /// Everything without network; stops at the download question or an error.
    func begin() {
        guard let flow, task == nil else { return }
        let attempt = UUID()
        attemptID = attempt
        isWaitingForNetwork = false
        status.show(.preparing(adoptingFrom: nil))
        task = Task { [weak self] in
            let source = await Task.detached(priority: .userInitiated) { flow.adoptionSource() }.value
            if let source, self?.attemptID == attempt { self?.status.show(.preparing(adoptingFrom: source)) }
            let result = await Task.detached(priority: .userInitiated) { flow.prepare() }.value
            self?.finish(result, attempt: attempt)
        }
    }

    /// Recovers from a retryable failure: auto-resumes download only if the person already consented to download.
    func retry() {
        guard let flow, task == nil else { return }
        if hadDownloadConsent {
            resumeConsent = true
            if let roots { try? PippaSettings.saveDownloadConsent(flow.model.key, to: roots.support) }
        }
        begin()
    }

    /// No answer and no routine is being written by the AI on this Mac any more.
    private static func answersEnded() async {
        while !Task.isCancelled, ChatModel.shared.isAnswering || TaskEngine.shared.usesLocalServer {
            try? await Task.sleep(for: .seconds(1))
        }
    }

    /// "Not Now" on the start page. It also takes back an earlier "Load It" whose download failed: nothing loads by itself.
    func postponeUpgrade() {
        isUpgradePostponed = true
        hadDownloadConsent = false
        resumeConsent = false
        guard !isSnapshot, let flow, let roots else { return }
        try? PippaSettings.saveDownloadConsent(nil, to: roots.support)
        try? PippaSettings.savePostponedModel(flow.model.key, to: roots.support)
    }

    /// "Load": the one consent, kept so an interrupted download continues at the next start.
    func load() {
        guard let flow, task == nil else { return }
        hadDownloadConsent = true
        isUpgradePostponed = false
        if let roots {
            try? PippaSettings.saveDownloadConsent(flow.model.key, to: roots.support)
            try? PippaSettings.savePostponedModel(nil, to: roots.support)
        }
        if !isSnapshot { isExpensiveNetwork = NetworkWatch.shared.expensive }
        let attempt = UUID()
        attemptID = attempt
        isWaitingForNetwork = false
        status.show(.downloading(progress: 0, remaining: nil))
        task = Task { [weak self] in
            if !NetworkWatch.shared.online {
                self?.setWaitingForNetwork(true, attempt: attempt)
                await NetworkWatch.shared.waitUntilOnline()
                guard !Task.isCancelled, self?.attemptID == attempt else { return }
                self?.setWaitingForNetwork(false, attempt: attempt)
            }
            guard !Task.isCancelled, self?.attemptID == attempt else { return }
            let result = await flow.download(beforeSwitch: { await Self.answersEnded() }) { progress, remaining in
                Task { @MainActor in self?.progress(progress, remaining, attempt: attempt) }
            }
            self?.finish(result, attempt: attempt)
        }
    }

    /// "Pause": pauses the download (what came stays) and returns to the setup card. Also clears saved download consent
    /// so an in-flight `prepare()` won't auto-start a download after switching to an external local server.
    func stopDownload() {
        resumeConsent = false
        hadDownloadConsent = false
        if let roots { try? PippaSettings.saveDownloadConsent(nil, to: roots.support) }
        guard case .downloading = shown else { return }
        let stopped = task
        stopped?.cancel()
        isWaitingForNetwork = false
        // The cancelled download may still be writing its `.part` file: ask again only once it has ended, so a new
        // attempt never inspects or writes the same file alongside it. A fresh attempt ID drops its late progress.
        let attempt = UUID()
        attemptID = attempt
        status.show(.preparing(adoptingFrom: nil))
        task = Task { [weak self] in
            await stopped?.value
            guard let self, self.attemptID == attempt else { return }
            self.task = nil
            self.begin()
        }
    }

    private func setWaitingForNetwork(_ waiting: Bool, attempt: UUID) {
        guard attempt == attemptID else { return }
        if isWaitingForNetwork != waiting { isWaitingForNetwork = waiting }
    }

    private func progress(_ value: Double, _ remaining: TimeInterval?, attempt: UUID) {
        guard attempt == attemptID, case .downloading(let last, _) = shown else { return }
        guard value >= 1 || (abs(value - last) >= 0.002 && Date().timeIntervalSince(lastProgressAt) >= 0.5) else { return }
        lastProgressAt = Date()
        status.show(.downloading(progress: value, remaining: remaining))
    }

    private func finish(_ result: PiSetupState, attempt: UUID) {
        // A stopped download ends late with its own result; the newer attempt owns the state by then.
        guard attempt == attemptID else { return }
        let wasDownloading: Bool
        if case .downloading = shown { wasDownloading = true } else { wasDownloading = false }
        task = nil
        isCheckingInitialState = false
        isWaitingForNetwork = false
        let wasReady = isReady
        status.finish(result, earlierAnswers: flow?.earlierModel != nil)
        readLocalModel()
        if isReady, upgrade != nil, !wasReady { PiSession.shared.settingsChanged() }
        if case .askDownload = result, resumeConsent, SettingsModel.shared.inferenceSettings.configuredLocalServer == nil { resumeConsent = false; load() }
        if case .ready = result {
            hadDownloadConsent = false
            resumeConsent = false
            stopPathMonitor()
            PiSession.shared.settingsChanged()
            if wasDownloading { triggerReadyFlash() }
        }
    }

    private func triggerReadyFlash() {
        readyFlashTask?.cancel()
        justBecameReady = true
        readyFlashTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(6))
            guard !Task.isCancelled, let self else { return }
            self.justBecameReady = false
        }
    }
}

extension PiSetupProblem {
    var isOutOfSpace: Bool {
        if case .notEnoughSpace? = failure { return true }
        return false
    }
}
