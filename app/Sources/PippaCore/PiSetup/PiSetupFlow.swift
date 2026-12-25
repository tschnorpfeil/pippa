import Foundation

// Setup as the UI sees it, with no technical questions. Pi, Node, model folder, adopting existing models and models.json run silently;
// the only question is the download. Errors are one sentence plus "Nochmal versuchen", technical details only in `details`.
//
// Order: detect → Pi → model folder → model → models.json → ready. The model step only checks and adopts (no network).
// The download question covers the oMLX runtime and the model together.

/// What the UI shows.
public enum PiSetupState: Sendable, Equatable {
    /// Setting up silently (Thought Line). `adoptingFrom`: currently adopting the AI from another program.
    case preparing(adoptingFrom: String?)
    /// The only question: "May I load my AI now? 6.7 GB, about 10 minutes …" · "Load Pippa's AI" · "Later".
    case askDownload(bytes: Int64)
    /// After "Load". `progress` 0…1, `remaining` in seconds (once estimable).
    case downloading(progress: Double, remaining: TimeInterval?)
    case failed(PiSetupProblem)
    /// Done. `adoptedFrom`: the AI came without download from another program (for a calm sentence).
    case ready(adoptedFrom: String?)

}

/// Where setup stands for the whole app: whether Pippa can answer, and apart from that a stronger AI an update brought.
public struct PiSetupStatus: Sendable, Equatable {
    /// `.ready` also while the earlier AI answers and the stronger one is still missing.
    public private(set) var state: PiSetupState
    /// The stronger AI: the offer, its download or what went wrong. `nil`: nothing to offer.
    public private(set) var upgrade: PiSetupState?

    public init(state: PiSetupState = .preparing(adoptingFrom: nil), upgrade: PiSetupState? = nil) {
        self.state = state; self.upgrade = upgrade
    }

    public var isReady: Bool { if case .ready = state { true } else { false } }
    /// What the setup card draws.
    public var shown: PiSetupState { upgrade ?? state }

    /// A step on the way. While an earlier AI answers it concerns the stronger one only, and Pippa stays ready.
    public mutating func show(_ step: PiSetupState) {
        if upgrade != nil { upgrade = step } else { state = step }
    }

    /// How an attempt ended. `earlierAnswers`: an earlier AI is there and works (`PiSetupFlow.earlierModel`).
    public mutating func finish(_ result: PiSetupState, earlierAnswers: Bool) {
        if case .ready = result { self = .init(state: result) }
        else if earlierAnswers { self = .init(state: isReady ? state : .ready(adoptedFrom: nil), upgrade: result) }
        else { self = .init(state: result) }
    }
}

/// An error for the UI: one sentence, technical details behind "Details".
public struct PiSetupProblem: Sendable, Equatable {
    public var message: String
    public var details: String
    public var canRetry: Bool
    public var failure: PiInstallFailure?
    public init(message: String, details: String, canRetry: Bool = true, failure: PiInstallFailure? = nil) {
        self.message = message; self.details = details; self.canRetry = canRetry; self.failure = failure
    }
    public init(_ failure: PiInstallFailure) {
        self.init(message: PiInstaller.message(failure), details: PiInstaller.details(failure),
                  canRetry: PiInstaller.canRetry(failure), failure: failure)
    }
}

/// Runs the installer for the model and the runtime that serves it. Blocking (SHA-256, `pi --version`): never on the main thread.
public final class PiSetupFlow: @unchecked Sendable {
    public let installer: PiInstaller
    public let model: CatalogModel
    public let options: PiInstallOptions
    public let runtime: MLXRuntime?
    private let download: PiInstaller.Download
    private let freeSpace: @Sendable (URL) -> Int64?
    private let lock = NSLock()
    private var adopted: String?
    private var earlier: CatalogModel?

    /// The AI that keeps answering while this Mac's own one is still missing: an update brought a stronger one, and the
    /// earlier one is installed and ready to use. Known after `prepare`; `nil` when nothing else can answer.
    public var earlierModel: CatalogModel? { lock.withLock { earlier } }

    /// `searchRoots`: `nil` = all known places (oMLX, LM Studio, Hugging Face).
    /// `download`, `freeSpace`: stand-ins only for tests and recordings; otherwise the real ModelDownloader and the volume's free space.
    public init(roots: PiInstallRoots, model: CatalogModel, contextWindow: Int, searchRoots: [ModelLocation]? = nil,
                port: Int? = nil, runtime: MLXRuntime? = nil, download: @escaping PiInstaller.Download = PiInstaller.modelDownloader,
                freeSpace: @escaping @Sendable (URL) -> Int64? = ModelDownloader.availableSpace(at:)) {
        installer = PiInstaller(roots: roots)
        self.model = model
        self.runtime = runtime ?? MLXRuntime(support: roots.support)
        options = PiInstallOptions(model: model, modelSearchRoots: searchRoots,
                                   providerModels: [PiProviderModel(model: model, contextWindow: contextWindow)],
                                   port: port ?? PiInstaller.stablePort(support: roots.support))
        self.download = download
        self.freeSpace = freeSpace
    }

    /// The model for this Mac (`ModelSelector.choose`): Ornith on Apple silicon with 16 GB or more, else `nil`.
    public static func choice(physicalMemory: UInt64 = ProcessInfo.processInfo.physicalMemory,
                              catalog: ModelCatalog = .bundled()) -> ModelChoice? {
        try? ModelSelector.choose(physicalMemory: physicalMemory, catalog: catalog).get()
    }

    /// Fast, without reading or changing anything: is the model already with another program? Then the
    /// UI says "Taking over the AI from oMLX …" instead of asking. `nil`: already done or nothing found.
    public func adoptionSource() -> String? {
        if let folder = installer.modelDirectory(model), ModelDownloader(directory: folder).isInstalled(model) { return nil }
        let found = ExistingModels.find(model, roots: options.modelSearchRoots ?? ExistingModels.defaultRoots(home: installer.roots.home))
        return model.pinned?.files.lazy.compactMap { found[$0.sha256]?.source }.first
    }

    /// How much more free space `remaining` bytes need (2 GB to spare), checked before the question. `nil`: enough, or unknown.
    public func spaceShortfall(remaining: Int64) -> Int64? {
        let folder = installer.state.modelsFolder.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? installer.roots.support
        return ModelDownloader.spaceShortfall(available: freeSpace(folder), remaining: remaining)
    }

    /// All without network. Stops only at the download question or an error; not enough room for the download is an error,
    /// so the question is never asked for something that cannot fit.
    public func prepare() -> PiSetupState {
        // Keep the following model/provider records in the same transaction as the Pi install. A waiting launcher
        // otherwise reloads an earlier state and can overwrite these records after its reuse check finishes.
        do { return try installer.exclusive(prepareExclusively) }
        catch { return .failed(PiSetupProblem(installer.failure(error, path: installer.roots.support))) }
    }

    private func prepareExclusively() -> PiSetupState {
        lock.withLock { earlier = nil }
        for step in [PiInstallStep.detect, .pi, .modelsFolder] {
            if case .failed(let failure) = installer.perform(step, options).outcome { return .failed(PiSetupProblem(failure)) }
        }
        var missing = runtime?.remainingBytes ?? 0
        // The question names the download; the room needed is larger, because the runtime is unpacked next to its archive.
        var room = runtime?.installBytes ?? 0
        if runtime == nil { return .failed(PiSetupProblem(.missingStep(.model))) }
        // Also with 0 bytes left (a complete but unverified .part): the download step verifies it.
        var modelMissing = false
        switch installer.perform(.model, options).outcome {
        case .failed(let failure):
            _ = keepsEarlierModel()
            return .failed(PiSetupProblem(failure))
        case .needsDownload(let bytes): missing += bytes; room += bytes; modelMissing = true
        case .modelReady(_, .some, let source): lock.withLock { adopted = source }
        default: break
        }
        // While something is still to be downloaded, Pippa and `pi` in the terminal keep the model they have (a catalog update).
        let needsDownload = modelMissing || missing > 0 || runtime?.isInstalled != true
        if !(needsDownload && keepsEarlierModel()), case .failed(let failure) = installer.perform(.provider, options).outcome {
            return .failed(PiSetupProblem(failure))
        }
        if needsDownload {
            if let shortfall = spaceShortfall(remaining: room) { return .failed(PiSetupProblem(.notEnoughSpace(bytes: shortfall))) }
            return .askDownload(bytes: missing)
        }
        // `ready` removes the earlier model, so the terminal's launch file names this one first. A failure is not fatal:
        // the next start of Pippa and the next chat write it again.
        do {
            let plan = try PiLocalServer.plan(roots: installer.roots, modelID: model.key, runtime: runtime)
            try PiLocalServer.publishLaunchFile(plan, support: installer.roots.support)
        } catch { UserMessage.record(error, context: "launch-file") }
        if case .failed(let failure) = installer.perform(.ready, options).outcome { return .failed(PiSetupProblem(failure)) }
        return .ready(adoptedFrom: lock.withLock { adopted })
    }

    /// Another model of the catalog that models.json lists, that is still installed and that this Mac has the memory for:
    /// `model` is the largest that fits, so one that needs more came with the data of a bigger Mac. Fast, without changing anything.
    public var installedEarlierModel: CatalogModel? {
        let catalog = ModelCatalog.bundled()
        return PiInstaller.providerModelIDs(modelsJSON: installer.roots.modelsJSON).lazy.compactMap { [self] id -> CatalogModel? in
            guard id != model.key, let candidate = catalog.model(id), candidate.requiredMemoryGiB <= model.requiredMemoryGiB, let folder = installer.modelDirectory(candidate),
                  ModelDownloader(directory: folder).isInstalled(candidate) else { return nil }
            return candidate
        }.first
    }

    /// Whether models.json stays on the earlier model. It gets what this version knows about that model (answer length,
    /// thinking); a failure to write leaves the earlier entry, which works as before.
    private func keepsEarlierModel() -> Bool {
        guard let found = installedEarlierModel else { return false }
        // Without the runtime nothing can answer yet.
        guard runtime?.isInstalled == true else { return true }
        var kept = options
        kept.providerModels = [PiProviderModel(model: found, contextWindow: min(found.ctx, options.providerModels.first?.contextWindow ?? found.ctx))]
        _ = installer.perform(.provider, kept)
        lock.withLock { earlier = found }
        return true
    }

    /// After "Load": runtime, then the model (both resumable and verified), then the rest as in `prepare`.
    /// Progress runs over both by their sizes. `beforeSwitch` runs once everything is there: the earlier AI goes to the
    /// Trash after it, so an answer it is still writing can end first.
    public func download(beforeSwitch: @Sendable () async -> Void = {},
                         progress: @escaping @Sendable (Double, TimeInterval?) -> Void) async -> PiSetupState {
        let runtimeBytes = Double(runtime?.remainingBytes ?? 0)
        let modelBytes = Double(model.approxBytes ?? 1)
        let share = runtimeBytes / max(1, runtimeBytes + modelBytes)
        if let runtime, !runtime.isInstalled {
            do { try await runtime.install { progress($0 * share, nil) } }
            catch let error as PippaError {
                if case .notEnoughSpace(let bytes) = error { return .failed(PiSetupProblem(.notEnoughSpace(bytes: bytes))) }
                if case .checksumMismatch = error { return .failed(PiSetupProblem(.downloadDamaged)) }
                return .failed(PiSetupProblem(.downloadFailed(error.localizedDescription)))
            } catch {
                return .failed(PiSetupProblem(.downloadFailed(error.localizedDescription)))
            }
        }
        let result = await installer.downloadModel(model, using: download) { fraction, remaining in
            progress(share + fraction * (1 - share), remaining)
        }
        if case .failed(let failure) = result.outcome { return .failed(PiSetupProblem(failure)) }
        await beforeSwitch()
        return prepare()
    }
}
