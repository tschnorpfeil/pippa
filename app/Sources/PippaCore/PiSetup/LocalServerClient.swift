import Foundation

/// Finds and tests the model servers the person runs on this Mac. Every address passes `LocalServerConnection`'s
/// validation first; requests use no proxy, cache or cookies, and no redirect is followed.
public enum LocalServerClient {
    public struct DiscoveredModel: Sendable, Equatable, Identifiable {
        public var id: String
        public var name: String
        /// What the server reports, if anything; at most what Pippa supports.
        public var contextWindow: Int?
        public init(id: String, name: String, contextWindow: Int? = nil) {
            self.id = id; self.name = name; self.contextWindow = contextWindow
        }
    }

    public struct DetectedServer: Sendable, Equatable, Identifiable {
        public var id: String { endpoint.absoluteString }
        public var preset: LocalServerPreset
        public var endpoint: URL
        /// Empty: the server runs, but offers no model yet.
        public var models: [DiscoveredModel]
        public init(preset: LocalServerPreset, endpoint: URL, models: [DiscoveredModel]) {
            self.preset = preset; self.endpoint = endpoint; self.models = models
        }
    }

    public static let defaultPresets: [(LocalServerPreset, URL)] =
        LocalServerPreset.allCases.compactMap { preset in preset.defaultEndpoint.map { (preset, $0) } }

    /// The servers that answer with a model list right now, in the order of `presets`. Asks all of them at once.
    public static func detectRunning(presets: [(LocalServerPreset, URL)] = defaultPresets, timeout: TimeInterval = 1.5,
                                     session: URLSession? = nil) async -> [DetectedServer] {
        await withTaskGroup(of: (Int, DetectedServer)?.self) { group in
            for (index, (preset, url)) in presets.enumerated() {
                group.addTask {
                    guard let endpoint = try? LocalServerConnection.validatedEndpoint(url),
                          let models = try? await fetchModels(at: endpoint, timeout: timeout, session: session) else { return nil }
                    return (index, DetectedServer(preset: preset, endpoint: endpoint, models: models))
                }
            }
            var found: [(Int, DetectedServer)] = []
            for await server in group { if let server { found.append(server) } }
            return found.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    /// `GET <address>/models`, sorted by name, each ID once.
    public static func fetchModels(at endpoint: URL, timeout: TimeInterval = 4, session: URLSession? = nil) async throws -> [DiscoveredModel] {
        let base = try LocalServerConnection.validatedEndpoint(endpoint)
        let request = URLRequest(url: base.appendingPathComponent("models"), timeoutInterval: timeout)
        let answer = try await send(request, timeout: timeout, session: session)
        // Ollama answers `"data": null` while no model is installed.
        if answer["data"] is NSNull { return [] }
        guard let entries = answer["data"] as? [[String: Any]] else { throw unusable }
        var seen = Set<String>()
        return entries.compactMap { entry -> DiscoveredModel? in
            guard let id = entry["id"] as? String, LocalServerConnection.isValidModelID(id), seen.insert(id).inserted else { return nil }
            let name = (entry["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return DiscoveredModel(id: id, name: name.isEmpty ? id : name, contextWindow: Self.contextWindow(from: entry))
        }.sorted {
            let order = $0.name.localizedStandardCompare($1.name)
            return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
        }
    }

    /// Reads `context_length` or `max_context_length` as a positive JSON integer (ignoring booleans and zero)
    /// and clamps it into `LocalServerConnection.contextRange` so discovered models never fail validation.
    private static func contextWindow(from entry: [String: Any]) -> Int? {
        func positiveInt(_ value: Any?) -> Int? {
            guard let number = value as? NSNumber, CFGetTypeID(number) != CFBooleanGetTypeID() else { return nil }
            let count = number.intValue
            return count > 0 && Double(count) == number.doubleValue ? count : nil
        }
        guard let raw = positiveInt(entry["context_length"]) ?? positiveInt(entry["max_context_length"]) else { return nil }
        return min(max(raw, LocalServerConnection.contextRange.lowerBound), LocalServerConnection.contextRange.upperBound)
    }

    /// "Test connection": one fixed sentence to the chosen model, in the shape Pi uses. Returns when the model answered.
    public static func testConnection(_ connection: LocalServerConnection, timeout: TimeInterval = 30, session: URLSession? = nil) async throws {
        let valid = try connection.validated()
        var request = URLRequest(url: valid.endpoint.appendingPathComponent("chat/completions"), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer " + PiLoopbackProvider.dummyAPIKey, forHTTPHeaderField: "Authorization")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": valid.modelID, "max_tokens": 16, "stream": false,
            "messages": [["role": "user", "content": ModelConnectionTest.prompt]],
        ] as [String: Any])
        // LM Studio answers 200 with an error object on a path it does not know, so the status alone proves nothing.
        guard try await send(request, timeout: timeout, session: session)["choices"] is [Any] else { throw unusable }
    }

    /// The transport of every request here (visible for checks): straight to this Mac, nothing kept.
    public static func sessionConfiguration(timeout: TimeInterval) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.connectionProxyDictionary = [:] // `nil` would mean the proxies from System Settings
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        return configuration
    }

    private static func send(_ request: URLRequest, timeout: TimeInterval, session: URLSession?) async throws -> [String: Any] {
        let transport = session ?? URLSession(configuration: sessionConfiguration(timeout: timeout))
        defer { if session == nil { transport.finishTasksAndInvalidate() } }
        let data: Data
        let response: URLResponse
        // The delegate belongs to the task, so an injected session follows no redirect either.
        do { (data, response) = try await transport.data(for: request, delegate: NoRedirects()) } catch {
            if Task.isCancelled { throw CancellationError() }
            throw AnswerFailure.pi(.providerUnreachable, L("The server on this Mac isn’t answering. Check that it’s running, then try again.", table: "Core"))
        }
        switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
        case 200..<300: break
        case 401, 403: throw AnswerFailure.pi(.authFailed, L("The server on this Mac asks for an access key. Turn that off there, then try again.", table: "Core"))
        case 429, 503: throw AnswerFailure.pi(.providerBusy, L("The server on this Mac is busy right now. Please try again in a moment.", table: "Core"))
        case 400, 404, 405, 422: throw AnswerFailure.pi(.providerRejected, L("The server on this Mac turned the request down. Check the address and the model there.", table: "Core"))
        default: throw unusable
        }
        guard let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw unusable }
        return answer
    }

    /// A server error, a redirect or an answer in another format.
    private static var unusable: AnswerFailure {
        .pi(.providerUnreachable, L("The server on this Mac sent an answer Pippa can’t use.", table: "Core"))
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }
}
