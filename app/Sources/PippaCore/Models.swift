import Foundation

/// Entry from Resources/catalog.json: a model on Hugging Face, every file pinned by revision, size and SHA-256.
public struct CatalogModel: Sendable, Codable, Hashable {
    public struct File: Sendable, Codable, Hashable { public var path: String; public var size: Int64; public var sha256: String }
    public struct Pinned: Sendable, Codable, Hashable { public var revision: String; public var files: [File] }
    /// The same pinned files as assets of a GitHub release (`scripts/mirror-model.sh`), used when Hugging Face fails.
    /// Each file is named after its path with `/` replaced by `--`; one larger than `partSize` lies there in parts
    /// `<name>.part-0`, `.part-1`, … of `partSize` bytes (the last one shorter) that, joined, are the file.
    public struct Mirror: Sendable, Codable, Hashable {
        /// Release download folder, ending in `/`.
        public var url: String
        public var partSize: Int64
        public init(url: String, partSize: Int64) { self.url = url; self.partSize = partSize }
    }

    public struct Sampling: Sendable, Codable, Hashable {
        public var temperature: Double?
        public var topP: Double?
        public var topK: Int?
        public init(temperature: Double? = nil, topP: Double? = nil, topK: Int? = nil) {
            self.temperature = temperature; self.topP = topP; self.topK = topK
        }
    }

    /// Also the model's folder name, the id oMLX serves it under and the id in Pi's models.json.
    public var key: String
    public var label: String
    public var repo: String
    public var approxBytes: Int64?
    /// Minimum physical Mac memory (GiB) required for `ModelSelector` to pick this model; defaults to `ModelSelector.minimumMemoryGiB`.
    public var minMemoryGiB: Double?
    public var memGiB: Double?
    /// Largest context Pippa gives it; `ModelSelector` lowers it on 16 GB Macs.
    public var ctx: Int
    /// Maximum tokens per answer written to Pi's models.json; defaults to 4096.
    public var maxTokens: Int?
    /// Pippa's default thinking level for this model in Pi (`off`, `medium`); written to Pi's
    /// `modelThinkingLevels` (PiModelTuning). Pi clamps it to what the model supports.
    public var thinking: String?
    /// How Pi switches this model's thinking (`enableThinking` or `reasoningEffort`).
    public var reasoningStyle: PiReasoningStyle?
    /// Supported input modalities for Pi (`["text"]` or `["text", "image"]`).
    public var input: [String]?
    /// Default sampling parameters written to oMLX's settings for this model.
    public var sampling: Sampling?
    /// Explicit oMLX MTP toggle written to `model_settings.json` when set.
    public var mtpEnabled: Bool?
    /// Whether oMLX reads Qwen 4's n-gram table from the SSD instead of memory (`qwen4_ple_ssd_offload`).
    public var pleSSDOffload: Bool?
    /// oMLX memory guard tier (`safe`, `balanced`, `aggressive`); defaults to `balanced`.
    public var memoryGuardTier: String?
    /// Whether oMLX spreads long prefills across chunks to keep peak memory down.
    public var chunkedPrefill: Bool?
    public var pinned: Pinned?
    /// Optional: where the pinned files are mirrored. Downloads are checked against the same SHA-256 either way.
    public var mirror: Mirror?
    /// The model's license as stated by its publisher; required for a mirror (written into the mirror's release notes).
    public var license: String?

    /// Effective minimum memory in GiB for selection.
    public var requiredMemoryGiB: Double { minMemoryGiB ?? ModelSelector.minimumMemoryGiB }
}

public struct ModelCatalog: Sendable, Codable {
    public var models: [CatalogModel]
    public init(models: [CatalogModel]) { self.models = models }

    public static func bundled() -> ModelCatalog {
        guard let url = Bundle.module.url(forResource: "catalog", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let catalog = try? JSONDecoder().decode(ModelCatalog.self, from: data) else {
            return ModelCatalog(models: [])
        }
        return catalog
    }

    public func model(_ key: String) -> CatalogModel? { models.first { $0.key == key } }
}

/// The model for this Mac and the context it gets.
public struct ModelChoice: Sendable, Hashable {
    public var model: CatalogModel
    public var ctx: Int
}

/// Selects the best-fitting catalog model for this Mac: Apple silicon with 16 GB or more (Ornith on 16–24 GB,
/// Qwen 4 35B on 32 GB+). 32K context from 24 GB, 16K on 16 GB. Smaller Macs use an online AI.
public enum ModelSelector {
    public static var isAppleSilicon: Bool {
        #if arch(arm64)
        return true
        #else
        var value: Int32 = 0
        var size = MemoryLayout<Int32>.size
        // Under Rosetta, hw.optional.arm64 still reports 1.
        return sysctlbyname("hw.optional.arm64", &value, &size, nil, 0) == 0 && value == 1
        #endif
    }

    /// Below this the 9B model (5 GB weights, ~6.5 GB while answering) leaves the Mac no room.
    public static let minimumMemoryGiB = 15.0

    public static func contextWindow(for model: CatalogModel, physicalMemory: UInt64) -> Int {
        min(model.ctx, ByteCount.gibibytes(physicalMemory) >= 22 ? 32768 : 16384)
    }

    public static func choose(physicalMemory: UInt64, appleSilicon: Bool = isAppleSilicon,
                              catalog: ModelCatalog = .bundled()) -> Result<ModelChoice, PippaError> {
        guard appleSilicon else {
            return .failure(.unsupportedHardware(L("Pippa needs a Mac with Apple silicon (M1 or later).", table: "Core")))
        }
        let gib = ByteCount.gibibytes(physicalMemory)
        guard gib >= minimumMemoryGiB else {
            return .failure(.unsupportedHardware(L("Pippa’s AI on this Mac needs 16 GB of memory. Use an online AI in Settings instead.", table: "Core")))
        }
        // Pick the highest-tier model whose memory requirement this Mac meets; refuse if that entry is unpinned.
        let eligible = catalog.models.filter { $0.requiredMemoryGiB <= gib }
        guard let model = eligible.max(by: { $0.requiredMemoryGiB < $1.requiredMemoryGiB }), model.pinned != nil else {
            return .failure(.modelUnavailable)
        }
        return .success(ModelChoice(model: model, ctx: contextWindow(for: model, physicalMemory: physicalMemory)))
    }
}

/// Download size of the matching model, for the question before the first download.
public struct ModelDownloadSize: Sendable, Equatable {
    public var total: Int64
    /// What is still missing (an interrupted download counts with what was already fetched).
    public var remaining: Int64
    /// What already lies with another program on this Mac and is only adopted (no download).
    public var existing: Int64
    /// Where the existing one comes from, e.g. "LM Studio".
    public var existingSource: String?
    public init(total: Int64, remaining: Int64, existing: Int64 = 0, existingSource: String? = nil) {
        self.total = total; self.remaining = remaining; self.existing = existing; self.existingSource = existingSource
    }

    /// "16,8 GB" (decimal GB as in Finder).
    public static func gigabytes(_ bytes: Int64) -> String {
        L("%.1f GB", table: "Core", ByteCount.gigabytes(bytes))
    }

    /// Approximate duration with fast internet (100 Mbit/s), up to the next step a person would say: "etwa 10 Minuten
    /// bei schnellem Internet". Being done early is no surprise, being late is.
    public static func durationText(_ bytes: Int64, bitsPerSecond: Double = 100e6) -> String {
        let minutes = Double(max(bytes, 0)) * 8 / bitsPerSecond / 60
        if minutes < 5 { return L("a few minutes with fast internet", table: "Core") }
        if let step = [10, 15, 20, 30, 45].first(where: { minutes <= Double($0) }) { return L("about %lld minutes with fast internet", table: "Core", step) }
        let hours = Int((minutes / 60).rounded(.up))
        return hours == 1 ? L("about an hour with fast internet", table: "Core") : L("about %lld hours with fast internet", table: "Core", hours)
    }
}
