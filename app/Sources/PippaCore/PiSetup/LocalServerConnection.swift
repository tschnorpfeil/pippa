import Foundation

/// The programs people already run models with on this Mac. Only a label and a usual address; never a permission.
public enum LocalServerPreset: String, Codable, Sendable, CaseIterable, Identifiable {
    case lmStudio, ollama, custom

    public var id: String { rawValue }
    public var displayName: String {
        switch self { case .lmStudio: "LM Studio"; case .ollama: "Ollama"; case .custom: L("Custom Server", table: "Core") }
    }
    public var defaultEndpoint: URL? {
        switch self {
        case .lmStudio: URL(string: "http://127.0.0.1:1234/v1")
        case .ollama: URL(string: "http://127.0.0.1:11434/v1")
        case .custom: nil
        }
    }
    public static func infer(from endpoint: URL) -> LocalServerPreset {
        switch endpoint.port { case 1234: .lmStudio; case 11434: .ollama; default: .custom }
    }
}

/// A model server the person runs on this Mac (LM Studio, Ollama, …), reached only over the loopback interface.
///
/// It counts as "on this Mac", so its address is held to a whitelist: whatever `parseEndpoint` does not recognize
/// completely is refused, never interpreted. The address used afterwards is rebuilt from the recognized parts, so no two
/// URL parsers (Foundation here, Node in Pi) can read it differently.
public struct LocalServerConnection: Codable, Sendable, Equatable {
    public static let contextRange = 4096...1_048_576

    public var endpoint: URL
    public var modelID: String
    public var modelName: String?
    public var serverName: String?
    public var contextWindow: Int
    /// Off keeps the address and model for later; Pippa's own AI answers.
    public var enabled: Bool

    public init(endpoint: URL, modelID: String, modelName: String? = nil, serverName: String? = nil,
                contextWindow: Int = 32768, enabled: Bool = true) {
        self.endpoint = endpoint; self.modelID = modelID; self.modelName = modelName; self.serverName = serverName
        self.contextWindow = contextWindow; self.enabled = enabled
    }
    public init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        endpoint = try values.decode(URL.self, forKey: .endpoint)
        modelID = try values.decode(String.self, forKey: .modelID)
        modelName = try values.decodeIfPresent(String.self, forKey: .modelName)
        serverName = try values.decodeIfPresent(String.self, forKey: .serverName)
        contextWindow = try values.decodeIfPresent(Int.self, forKey: .contextWindow) ?? 32768
        enabled = try values.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
    }

    /// Exactly the three spellings of this Mac. `::1` without brackets is how `URL.host` returns `[::1]`.
    public static func isLoopbackHost(_ host: String) -> Bool {
        ["localhost", "127.0.0.1", "[::1]", "::1"].contains(host.lowercased())
    }

    /// The whole address or nothing: no credentials, query, fragment, percent-encoding, backslash or `$` fits.
    private static let shape = try! NSRegularExpression(
        pattern: #"\Ahttp://(localhost|127\.0\.0\.1|\[::1\])(?::([0-9]{1,5}))?(/[A-Za-z0-9._~/-]*)?\z"#, options: [.caseInsensitive])

    /// Reads a typed address and returns it in its one canonical form: lowercase host, no default port 80 (as in a web
    /// origin), `/v1` when no path is given, no slash at the end.
    public static func parseEndpoint(_ raw: String) throws -> URL {
        // ASCII first: case-insensitive matching would otherwise accept letters such as U+017F for "s".
        guard raw.unicodeScalars.allSatisfy({ (0x21...0x7E).contains($0.value) }) else { throw invalidEndpoint }
        let text = raw as NSString
        guard let match = shape.firstMatch(in: raw, range: NSRange(location: 0, length: text.length)) else { throw invalidEndpoint }
        func part(_ index: Int) -> String? {
            let range = match.range(at: index)
            return range.location == NSNotFound ? nil : text.substring(with: range)
        }
        guard let host = part(1)?.lowercased(), isLoopbackHost(host) else { throw invalidEndpoint }
        var port = ""
        if let digits = part(2) {
            guard let number = Int(digits), (1...65535).contains(number) else { throw invalidEndpoint }
            if number != 80 { port = ":\(number)" }
        }
        var path = part(3) ?? ""
        guard !path.contains("//"), !path.split(separator: "/").contains(where: { $0 == "." || $0 == ".." }) else { throw invalidEndpoint }
        if path.hasSuffix("/") { path.removeLast() }
        guard let url = URL(string: "http://" + host + port + (path.isEmpty ? "/v1" : path)) else { throw invalidEndpoint }
        return url
    }

    public static func validatedEndpoint(_ url: URL) throws -> URL { try parseEndpoint(url.absoluteString) }

    private static var invalidEndpoint: InferenceError {
        .invalidConnection(L("Please enter an address on this Mac, such as http://127.0.0.1:1234/v1.", table: "Core"))
    }

    static func isValidModelID(_ id: String) -> Bool {
        !id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && id.utf8.count <= 256
            && !id.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains)
    }

    /// A copy with the canonical address, or an error naming what is wrong.
    @discardableResult public func validated() throws -> Self {
        var valid = self
        valid.endpoint = try Self.validatedEndpoint(endpoint)
        guard Self.isValidModelID(modelID) else {
            throw InferenceError.invalidConnection(L("Please enter a valid model ID.", table: "Core"))
        }
        guard Self.contextRange.contains(contextWindow) else {
            throw InferenceError.invalidConnection(L("The context size must be between 4,096 and 1,048,576.", table: "Core"))
        }
        return valid
    }

    /// The canonical address without a slash at the end; empty for an address that is not on this Mac.
    public var canonicalBaseURL: String { (try? Self.validatedEndpoint(endpoint))?.absoluteString ?? "" }

    /// Scheme, host and port of `canonicalBaseURL`, e.g. `http://127.0.0.1:11434`; empty for an invalid address.
    public var origin: String {
        let base = canonicalBaseURL
        guard let path = base.dropFirst("http://".count).firstIndex(of: "/") else { return "" }
        return String(base[..<path])
    }

    public var preset: LocalServerPreset { .infer(from: endpoint) }
    public var serverDisplayName: String { Self.trimmed(serverName) ?? preset.displayName }
    public var modelDisplayName: String { Self.trimmed(modelName) ?? modelID }
    public var displayName: String { "\(serverDisplayName) · \(modelDisplayName)" }
    /// Longest answer Pi asks for.
    public var maxTokens: Int { min(8192, max(1024, contextWindow / 4)) }

    private static func trimmed(_ name: String?) -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else { return nil }
        return name
    }
}

/// The person's model server as Pi provider `pippa-loopback`. The entry exists only in the private folder of Pippa's own
/// Pi (`PiRecipientSnapshot.create(localServer:)`), never in the shared `~/.pi/agent/models.json`.
public enum PiLoopbackProvider {
    public static let providerKey = "pippa-loopback"
    /// Pi wants a key for every provider; local servers ignore it. Not a secret.
    public static let dummyAPIKey = "pippa-loopback"

    public static func entry(_ connection: LocalServerConnection) throws -> [String: Any] {
        let valid = try connection.validated()
        return ["baseUrl": valid.canonicalBaseURL, "api": "openai-completions", "apiKey": dummyAPIKey,
                "models": [["id": valid.modelID, "name": valid.displayName,
                            "contextWindow": valid.contextWindow, "maxTokens": valid.maxTokens] as [String: Any]]]
    }

    public static func launchArguments(_ connection: LocalServerConnection) throws -> [String] {
        ["--provider", providerKey, "--model", try connection.validated().modelID]
    }

    /// Names this server, model and context size; labels and the on/off switch do not count.
    public static func fingerprint(_ connection: LocalServerConnection) throws -> String {
        let valid = try connection.validated()
        guard let digest = PiRecipient.digest(["kind": "loopback", "baseUrl": valid.canonicalBaseURL, "model": valid.modelID,
                                               "contextWindow": valid.contextWindow]) else { throw InferenceError.invalidResponse }
        return digest
    }
}
