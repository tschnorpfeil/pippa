import Foundation
import Network
import PippaCore

func runModelConnectionChecks() async {
    await checkAsync("Connection test sends its POST to the configured origin only") {
        let receiver = try ConnectionFixture(status: "200 OK")
        defer { receiver.stop() }
        let otherPort = try await receiver.start()
        let redirect = try ConnectionFixture(status: "307 Temporary Redirect", location: "http://127.0.0.1:\(otherPort)/other")
        defer { redirect.stop() }
        let port = try await redirect.start()
        let connection = ModelConnection(provider: .compatible, endpoint: URL(string: "http://127.0.0.1:\(port)"), modelID: "fixture")
        do { try await ModelConnectionTest.check(connection, apiKey: "fixture-key"); return false }
        catch let error as AnswerFailure {
            guard case .pi(.providerUnreachable, _) = error else { return false }
            guard redirect.requests == 1, redirect.sawFixturePOST, receiver.requests == 0 else { return false }
        }
        let direct = ModelConnection(provider: .compatible, endpoint: URL(string: "http://127.0.0.1:\(otherPort)"), modelID: "fixture")
        try await ModelConnectionTest.check(direct, apiKey: "fixture-key")
        return receiver.requests == 1 && receiver.sawFixturePOST
    }
    check("Connection test treats 429 rate-limit and 503 as busy, and 429 quota as rejected") {
        guard case .pi(.providerBusy, _) = ModelConnectionTest.failure(status: 429, body: "429 Too Many Requests: model is at capacity"),
              case .pi(.providerBusy, _) = ModelConnectionTest.failure(status: 503),
              case .pi(.providerRejected, _) = ModelConnectionTest.failure(status: 429, body: "insufficient_quota: billing limit reached"),
              case .pi(.authFailed, _) = ModelConnectionTest.failure(status: 401),
              ModelConnectionTest.failure(status: 200) == nil else { return false }
        return true
    }
    await runLocalServerClientChecks()
}

private func runLocalServerClientChecks() async {
    func endpoint(_ port: UInt16) -> URL { URL(string: "http://127.0.0.1:\(port)/v1")! }
    func outcome(_ body: () async throws -> Void) async -> String {
        do { try await body(); return "ok" }
        catch AnswerFailure.pi(let code, _) { return code.rawValue }
        catch { return "\(type(of: error))" }
    }
    await checkAsync("Own server: no redirect is followed, not even with a session of the caller's") {
        let target = try ConnectionFixture(status: "200 OK", body: #"{"data":[{"id":"elsewhere"}],"choices":[]}"#)
        defer { target.stop() }
        let targetPort = try await target.start()
        let plain = URLSession(configuration: .ephemeral)
        defer { plain.invalidateAndCancel() }
        for status in ["301 Moved Permanently", "302 Found", "307 Temporary Redirect", "308 Permanent Redirect"] {
            let redirect = try ConnectionFixture(status: status, location: "http://127.0.0.1:\(targetPort)/v1/models")
            defer { redirect.stop() }
            let url = endpoint(try await redirect.start())
            for session in [nil, plain] {
                let models = await outcome { _ = try await LocalServerClient.fetchModels(at: url, session: session) }
                let test = await outcome { try await LocalServerClient.testConnection(.init(endpoint: url, modelID: "m"), session: session) }
                guard models == "provider_unreachable", test == "provider_unreachable" else { print("  \(status): \(models), \(test)"); return false }
            }
            guard redirect.requests == 4, await LocalServerClient.detectRunning(presets: [(.custom, url)]).isEmpty else { return false }
        }
        return target.requests == 0
    }
    check("Own server: requests ignore the Mac's proxies and keep no cache or cookies") {
        let configuration = LocalServerClient.sessionConfiguration(timeout: 3)
        return configuration.connectionProxyDictionary?.isEmpty == true && configuration.urlCache == nil && configuration.httpCookieStorage == nil
            && configuration.requestCachePolicy == .reloadIgnoringLocalAndRemoteCacheData && configuration.timeoutIntervalForResource == 3
            && LocalServerClient.defaultPresets.map(\.1.absoluteString) == ["http://127.0.0.1:1234/v1", "http://127.0.0.1:11434/v1"]
    }
    await checkAsync("Own server: running servers are found at once and in order, also without a model; the rest is left out") {
        // Both answer only once both were asked: one after the other, neither would be found.
        let asked = LockedBox(0)
        let full = try ConnectionFixture(status: "200 OK", body: #"{"object":"list","data":[{"id":"b"}]}"#, meeting: (asked, 2))
        let empty = try ConnectionFixture(status: "200 OK", body: #"{"object":"list","data":[]}"#, meeting: (asked, 2))
        let broken = try ConnectionFixture(status: "500 Internal Server Error"), gone = try ConnectionFixture(status: "200 OK")
        defer { full.stop(); empty.stop(); broken.stop() }
        let fullURL = endpoint(try await full.start()), emptyURL = endpoint(try await empty.start())
        let brokenURL = endpoint(try await broken.start()), goneURL = endpoint(try await gone.start())
        gone.stop()
        let found = await LocalServerClient.detectRunning(presets: [(.custom, goneURL), (.lmStudio, emptyURL), (.custom, brokenURL), (.ollama, fullURL),
                                                                    (.custom, URL(string: "http://192.0.2.1:1234/v1")!)])
        return found == [.init(preset: .lmStudio, endpoint: emptyURL, models: []),
                         .init(preset: .ollama, endpoint: fullURL, models: [.init(id: "b", name: "b")])]
            && full.head.hasPrefix("get /v1/models http/1.1\r\n")
    }
    await checkAsync("Own server: the model list is sorted, each model once, with the context size the server names") {
        func models(_ body: String, status: String = "200 OK") async throws -> ([LocalServerClient.DiscoveredModel]?, String) {
            let server = try ConnectionFixture(status: status, body: body)
            defer { server.stop() }
            let url = endpoint(try await server.start())
            var list: [LocalServerClient.DiscoveredModel]?
            let result = await outcome { list = try await LocalServerClient.fetchModels(at: url) }
            return (list, result)
        }
        let list = try await models(#"""
            {"data":[{"id":"qwen-10b","max_context_length":8192},{"id":"qwen-2b","context_length":4096,"max_context_length":32768},{"id":"qwen-10b"},
            {"id":"z","name":"Alpha","context_length":99999999},{"id":""},{"id":"bad\u0007"},{"name":"no id"},{"id":"odd","context_length":"big"},
            {"id":"bool-ctx","context_length":true},{"id":"zero-fallback","context_length":0,"max_context_length":32768},{"id":"tiny-ctx","context_length":2048}]}
            """#).0
        guard list == [.init(id: "z", name: "Alpha", contextWindow: 1_048_576), .init(id: "bool-ctx", name: "bool-ctx"),
                       .init(id: "odd", name: "odd"), .init(id: "qwen-2b", name: "qwen-2b", contextWindow: 4096),
                       .init(id: "qwen-10b", name: "qwen-10b", contextWindow: 8192), .init(id: "tiny-ctx", name: "tiny-ctx", contextWindow: 4096),
                       .init(id: "zero-fallback", name: "zero-fallback", contextWindow: 32768)] else {
            print("  \(String(describing: list))"); return false
        }
        guard try await models(#"{"data":[]}"#).0 == [], try await models(#"{"object":"list","data":null}"#).0 == [] else { return false }
        for (body, status) in [("<html>", "200 OK"), ("[]", "200 OK"), (#"{"error":"Unexpected endpoint"}"#, "200 OK"),
                               (#"{"data":[]}"#, "500 Internal Server Error")] {
            guard try await models(body, status: status).1 == "provider_unreachable" else { return false }
        }
        return await outcome { _ = try await LocalServerClient.fetchModels(at: URL(string: "http://192.0.2.1:1234/v1")!) } == "InferenceError"
    }
    await checkAsync("Own server: the connection test passes only on a model's answer and tells the failures apart") {
        func test(_ status: String, _ body: String = "") async throws -> (String, ConnectionFixture) {
            let server = try ConnectionFixture(status: status, body: body)
            defer { server.stop() }
            let connection = LocalServerConnection(endpoint: endpoint(try await server.start()), modelID: "fixture")
            return (await outcome { try await LocalServerClient.testConnection(connection) }, server)
        }
        let (ok, server) = try await test("200 OK", #"{"choices":[{"message":{"content":"ok"}}]}"#)
        let sent = (try? JSONSerialization.jsonObject(with: Data(server.body.utf8))) as? [String: Any]
        guard ok == "ok", server.head.hasPrefix("post /v1/chat/completions http/1.1\r\n"), sent?["model"] as? String == "fixture" else { return false }
        for (status, body, expected) in [("404 Not Found", "", "provider_rejected"), ("400 Bad Request", "", "provider_rejected"),
                                         ("401 Unauthorized", "", "auth_failed"), ("503 Service Unavailable", "", "provider_busy"),
                                         ("500 Internal Server Error", "", "provider_unreachable"),
                                         ("200 OK", #"{"error":"Unexpected endpoint"}"#, "provider_unreachable")] {
            let result = try await test(status, body).0
            guard result == expected else { print("  \(status): \(result)"); return false }
        }
        let gone = try ConnectionFixture(status: "200 OK")
        let port = try await gone.start()
        gone.stop()
        let away = LocalServerConnection(endpoint: URL(string: "http://192.0.2.1:1234/v1")!, modelID: "m")
        let unreachable = await outcome { try await LocalServerClient.testConnection(.init(endpoint: endpoint(port), modelID: "m")) }
        let refused = await outcome { try await LocalServerClient.testConnection(away) }
        return unreachable == "provider_unreachable" && refused == "InferenceError"
    }
}

private final class ConnectionFixture: @unchecked Sendable {
    private let listener: NWListener
    private let reply: Data
    private let lock = NSLock()
    private var count = 0
    private var sawPOST = false
    private var received = ""
    /// Replies wait until this many requests arrived at all fixtures sharing the counter.
    private let meeting: (arrived: LockedBox<Int>, expected: Int)?
    /// The last request: its head in lowercase, and its body.
    var head: String { lock.withLock { received.components(separatedBy: "\r\n\r\n").first ?? "" }.lowercased() + "\r\n" }
    var body: String { lock.withLock { received.components(separatedBy: "\r\n\r\n").dropFirst().joined(separator: "\r\n\r\n") } }
    var sawFixturePOST: Bool { lock.withLock { sawPOST } }
    var requests: Int { lock.withLock { count } }

    init(status: String, location: String? = nil, body: String = "", meeting: (LockedBox<Int>, Int)? = nil) throws {
        self.meeting = meeting.map { ($0.0, $0.1) }
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: parameters)
        let redirect = location.map { "Location: \($0)\r\n" } ?? ""
        reply = Data("HTTP/1.1 \(status)\r\n\(redirect)Content-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n\(body)".utf8)
    }

    func start() async throws -> UInt16 {
        listener.newConnectionHandler = { [self] connection in
            connection.start(queue: .global())
            receive(connection, Data())
        }
        listener.start(queue: .global())
        for _ in 0..<200 {
            if case .ready = listener.state, let port = listener.port?.rawValue { return port }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw URLError(.cannotConnectToHost)
    }

    /// Reads the whole request (head and body may come in pieces) before it answers.
    private func receive(_ connection: NWConnection, _ earlier: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 16_384) { [self] data, _, _, _ in
            guard let data, !data.isEmpty else { connection.cancel(); return }
            let request = earlier + data
            let text = String(decoding: request, as: UTF8.self), head = text.components(separatedBy: "\r\n\r\n")[0].lowercased()
            let length = head.components(separatedBy: "\r\ncontent-length: ").dropFirst().first.flatMap { Int($0.prefix(while: \.isNumber)) } ?? 0
            guard let end = request.range(of: Data("\r\n\r\n".utf8)), request.count - end.upperBound >= length else {
                receive(connection, request); return
            }
            lock.withLock {
                count += 1; received = text
                sawPOST = head.hasPrefix("post ") && (head + "\r\n").contains("\r\nauthorization: bearer fixture-key\r\n")
            }
            meeting?.arrived.mutate { $0 += 1 }
            answer(connection)
        }
    }

    private func answer(_ connection: NWConnection) {
        if let meeting, meeting.arrived.value < meeting.expected {
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.01) { [self] in answer(connection) }
            return
        }
        connection.send(content: reply, completion: .contentProcessed { _ in connection.cancel() })
    }

    func stop() { listener.cancel() }
}
