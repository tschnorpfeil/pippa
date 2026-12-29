import Foundation
import PippaCore

func runInferenceChecks() async {
    check("Shortcuts: taken-check reads the macOS list in Carbon format") {
        // ⌃⌥ = 6144, ⌘ = 256; key 49 = space, 35 = P. Other bits (e.g. Fn) do not count.
        let ctrlOpt = UInt32(6144)
        return SystemHotkeys.matches(entryCode: 49, entryModifiers: 6144, code: 49, carbonModifiers: ctrlOpt)
            && SystemHotkeys.matches(entryCode: 49, entryModifiers: 6144 | 0x80_0000, code: 49, carbonModifiers: ctrlOpt)
            && !SystemHotkeys.matches(entryCode: 49, entryModifiers: 256, code: 49, carbonModifiers: ctrlOpt)
            && !SystemHotkeys.matches(entryCode: 49, entryModifiers: 6144, code: 35, carbonModifiers: ctrlOpt)
            && SystemHotkeys.matches(entryCode: 49, entryModifiers: 256, code: 49, carbonModifiers: 256)
    }
    check("'Busy' message without jargon") {
        let text = InferenceError.busy.localizedDescription
        let jargon = ["Modell", "Model", "model", "Pi "]
        return !jargon.contains { text.contains($0) }
            && text == L("I’m still busy with something else. Please try again in a moment.", table: "Core")
    }
    check("Custom models: only loopback counts as local") {
        let local = ["http://localhost:8080/v1", "http://127.0.0.1:8080/v1", "http://[::1]:8080/v1"]
        let remote = ["https://localhost.example/v1", "https://192.168.1.20/v1", "https://127.0.0.1.example/v1"]
        return local.allSatisfy { ModelConnection(provider: .compatible, endpoint: URL(string: $0)!, modelID: "fixture").isLocal }
            && remote.allSatisfy { !ModelConnection(provider: .compatible, endpoint: URL(string: $0)!, modelID: "fixture").isLocal }
    }
    check("Custom models: insecure endpoints are rejected") {
        let endpoints = ["http://api.example/v1", "https://key@api.example/v1", "https://api.example/v1?key=secret", "https://api.example/v1#fragment", "file:///tmp/model"]
        return endpoints.allSatisfy {
            (try? ModelConnection(provider: .compatible, endpoint: URL(string: $0)!, modelID: "fixture").validated()) == nil
        }
    }
    check("Custom models: model and actual context size are validated") {
        (try? ModelConnection(modelID: " ").validated()) == nil
            && (try? ModelConnection(modelID: "fixture", contextWindow: 1024).validated()) == nil
            && (try? ModelConnection(modelID: "fixture", contextWindow: 8192).validated()) != nil
    }
    check("Custom models: default stays local, metadata without key") {
        let directory = root.appendingPathComponent("inference-settings")
        let fresh = InferenceSettings.load(from: directory)
        guard fresh.policy == .localOnly, fresh.connection == nil else { return false }
        let connection = ModelConnection(modelID: "fixture")
        // Merely saving a connection must never opt a new user into external inference.
        try InferenceSettings(connection: connection).save(to: directory)
        guard InferenceSettings.load(from: directory).policy == .localOnly else { return false }
        let settings = InferenceSettings(policy: .ask, connection: connection)
        try settings.save(to: directory)
        let data = try Data(contentsOf: directory.appendingPathComponent("inference-settings.json"))
        let object = try JSONSerialization.jsonObject(with: data) as? [String: Any]
        return InferenceSettings.load(from: directory) == settings
            && object?["apiKey"] == nil && object?["credential"] == nil
    }
    check("Custom models: corrupted settings do not enable the cloud") {
        let directory = root.appendingPathComponent("invalid-inference-settings")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"policy\":\"customAlways\",\"connection\":\"broken\"}".utf8).write(to: directory.appendingPathComponent("inference-settings.json"))
        return InferenceSettings.load(from: directory).policy == .localOnly
    }
    check("Custom models: cloud routing without a connection is not loaded") {
        let directory = root.appendingPathComponent("missing-inference-connection")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("{\"policy\":\"customAlways\"}".utf8).write(to: directory.appendingPathComponent("inference-settings.json"))
        return InferenceSettings.load(from: directory).policy == .localOnly
    }
    check("Own server: only this Mac's three addresses pass, rebuilt in one canonical form") {
        let accepted = [
            "http://127.0.0.1:1234": "http://127.0.0.1:1234/v1", "http://127.0.0.1:1234/": "http://127.0.0.1:1234/v1",
            "http://127.0.0.1:8080/api/v1/": "http://127.0.0.1:8080/api/v1", "HTTP://LocalHost:11434/v1": "http://localhost:11434/v1",
            "http://[::1]:1234/v1": "http://[::1]:1234/v1", "http://127.0.0.1": "http://127.0.0.1/v1",
            "http://127.0.0.1:80/v1": "http://127.0.0.1/v1", "http://127.0.0.1:1/v1": "http://127.0.0.1:1/v1",
            "http://127.0.0.1:65535/v1": "http://127.0.0.1:65535/v1",
        ]
        let wrong = accepted.filter { raw, canonical in
            (try? LocalServerConnection.parseEndpoint(raw))?.absoluteString != canonical
                || URL(string: raw).flatMap { try? LocalServerConnection.validatedEndpoint($0) }?.absoluteString != canonical
        }
        if !wrong.isEmpty { print("  not accepted as expected: \(wrong.keys.sorted())") }
        return wrong.isEmpty && ["localhost", "LOCALHOST", "127.0.0.1", "[::1]"].allSatisfy(LocalServerConnection.isLoopbackHost)
            && ["localhost.", "127.0.0.2", "0.0.0.0", "::ffff:127.0.0.1", ""].allSatisfy { !LocalServerConnection.isLoopbackHost($0) }
    }
    // Every spelling that leaves this Mac, may leave it, or that two URL parsers could read differently.
    let refusedAddresses = [
        "https://127.0.0.1:1234/v1", "file:///tmp", "ftp://127.0.0.1:1234/v1", "http://192.168.1.20:11434/v1", "http://10.0.0.5:11434/v1",
        "http://100.64.0.1:11434/v1", "http://example.com/v1", "http://localhost.evil.com:11434/v1", "http://localhost.:11434/v1",
        "http://127.0.0.1.nip.io:11434/v1", "http://127.0.0.2:11434/v1", "http://127.1:11434/v1", "http://0.0.0.0:11434/v1",
        "http://2130706433:11434/v1", "http://0x7f000001:11434/v1", "http://[::ffff:127.0.0.1]:11434/v1",
        "http://[::ffff:192.168.1.1]:11434/v1", "http://[::1%25en0]:11434/v1", "http://%31%32%37.0.0.1:11434/v1",
        "http://127.0.0.1@evil.com/v1", "http://user:pass@127.0.0.1:11434/v1", "http://127.0.0.1:11434/v1?x=1",
        "http://127.0.0.1:11434/v1#frag", "http://127.0.0.1:0/v1", "http://127.0.0.1:99999/v1", "http://127.0.0.1:/v1",
        "", "127.0.0.1:1234", "http://", "http:///v1", "http://127.0.0.1:1234\\@evil.com/v1", "http://127.0.0.1\\v1", "http://127.0.0.1:1234/v 1",
        " http://127.0.0.1:1234/v1", "http://127.0.0.1:1234/v1\n", "http://127.0.0.1:1234/v1\u{0}", "http://127.0.0.1:1234/a/../v1",
        "http://127.0.0.1:1234/..", "http://127.0.0.1:1234/./v1", "http://127.0.0.1:1234/%2e%2e/v1", "http://127.0.0.1:1234//evil.com/v1",
        "http://127.0.0.1:1234/v1//", "http://127.0.0.1:1234/$HOME", "http://127.0.0.1:1234/v1?", "http://127.0.0.1:1234/v1#",
        "http://@127.0.0.1:1234/v1", "http://127.0.0.1:+80/v1", "http://localho\u{17F}t:1234/v1", "http://１27.0.0.1:1234/v1", "http://127。0。0。1:1234/v1",
    ]
    check("Own server: every other address is refused, typed or as a URL") {
        let passed = refusedAddresses.filter { (try? LocalServerConnection.parseEndpoint($0)) != nil }
        // Foundation repairs some spellings while it reads them; what it then holds must still be this Mac or be refused.
        let asURL = refusedAddresses.filter { raw in
            guard let url = URL(string: raw), let valid = try? LocalServerConnection.validatedEndpoint(url) else { return false }
            return !["127.0.0.1", "localhost"].contains(valid.host ?? "") || url.absoluteString == raw
        }
        if !passed.isEmpty || !asURL.isEmpty { print("  accepted: \(passed) as URL: \(asURL)") }
        return passed.isEmpty && asURL.isEmpty
    }
    let ownServer = LocalServerConnection(endpoint: URL(string: "http://127.0.0.1:11434/v1/")!, modelID: "fixture:8b", modelName: " Fixture 8B ")
    check("Own server: model and context size are checked; names, origin and answer length follow from the address") {
        func valid(_ model: String = "m", context: Int = 32768) -> Bool {
            (try? LocalServerConnection(endpoint: ownServer.endpoint, modelID: model, contextWindow: context).validated()) != nil
        }
        let v6 = LocalServerConnection(endpoint: URL(string: "http://[::1]:1234/api/v1")!, modelID: "m", serverName: "  ", contextWindow: 4096)
        let away = LocalServerConnection(endpoint: URL(string: "http://192.168.1.20:11434/v1")!, modelID: "m")
        return valid() && valid(String(repeating: "m", count: 256)) && !valid("") && !valid(" \n") && !valid("a\u{7}b") && !valid("a\nb")
            && !valid(String(repeating: "m", count: 257)) && valid(context: 4096) && valid(context: 1_048_576)
            && !valid(context: 4095) && !valid(context: 1_048_577)
            && ownServer.displayName == "Ollama · Fixture 8B" && ownServer.maxTokens == 8192 && ownServer.origin == "http://127.0.0.1:11434"
            && ownServer.canonicalBaseURL == "http://127.0.0.1:11434/v1"
            && v6.displayName == "LM Studio · m" && v6.origin == "http://[::1]:1234" && v6.maxTokens == 1024
            && away.origin.isEmpty && away.canonicalBaseURL.isEmpty
    }
    check("Own server: settings keep it, older ones have none, and an online AI in use goes before it") {
        let directory = root.appendingPathComponent("own-server-settings")
        let online = PiModelSelection(providerID: "openrouter", modelID: "fixture", providerName: "OpenRouter")
        let settings = try InferenceSettings(piModel: online).usingLocalServer(ownServer)
        try settings.save(to: directory)
        let loaded = InferenceSettings.load(from: directory)
        guard loaded == settings, loaded.usesLocalServer, !loaded.usesOnlineAI, loaded.handoffModel == online,
              loaded.activeLocalServer?.endpoint.absoluteString == "http://127.0.0.1:11434/v1" else { return false }
        let connection = ModelConnection(modelID: "fixture")
        guard try InferenceSettings(policy: .ask, connection: connection).usingLocalServer(ownServer).handoffConnection == connection.id else { return false }
        var onlineAgain = loaded
        onlineAgain.piModel = online
        let builtIn = onlineAgain.usingBuiltInLocalAI()
        let old = try JSONDecoder().decode(InferenceSettings.self, from: Data(#"{"policy":"localOnly"}"#.utf8))
        let sparse = try JSONDecoder().decode(LocalServerConnection.self, from: Data(#"{"endpoint":"http://127.0.0.1:1234/v1","modelID":"m"}"#.utf8))
        return !onlineAgain.usesLocalServer && onlineAgain.configuredLocalServer?.modelID == ownServer.modelID
            && !builtIn.usesLocalServer && builtIn.configuredLocalServer == nil && !builtIn.usesOnlineAI && builtIn.handoffModel == online
            && builtIn.localServer?.enabled == false && builtIn.localServer?.modelID == ownServer.modelID
            && old.localServer == nil && !old.usesLocalServer && sparse.enabled && sparse.contextWindow == 32768
    }
    check("Own server: an address elsewhere is never saved, and saved settings naming one fall back to the default, also when off") {
        let directory = root.appendingPathComponent("bad-own-server-settings")
        let file = directory.appendingPathComponent("inference-settings.json")
        for enabled in [true, false] {
            let away = LocalServerConnection(endpoint: URL(string: "http://192.168.1.20:11434/v1")!, modelID: "m", enabled: enabled)
            guard (try? InferenceSettings(localServer: away).save(to: directory)) == nil, !fm.fileExists(atPath: file.path),
                  (try? InferenceSettings().usingLocalServer(away)) == nil else { return false }
        }
        try fm.createDirectory(at: directory, withIntermediateDirectories: true)
        func load(_ server: String) throws -> InferenceSettings {
            try Data(#"{"policy":"localOnly","appUse":true,"localServer":\#(server)}"#.utf8).write(to: file)
            return InferenceSettings.load(from: directory)
        }
        let good = try load(#"{"endpoint":"http://127.0.0.1:1234/v1","modelID":"m","enabled":false}"#)
        guard good.appUse, good.localServer != nil else { return false }
        return try [
            #"{"endpoint":"http://192.168.1.20:11434/v1","modelID":"m","enabled":true}"#,
            #"{"endpoint":"http://192.168.1.20:11434/v1","modelID":"m","enabled":false}"#,
            #"{"endpoint":"https://127.0.0.1:1234/v1","modelID":"m","enabled":false}"#,
            #"{"endpoint":"http://127.0.0.1:1234/v1","modelID":"","enabled":false}"#,
            #"{"endpoint":"http://127.0.0.1:1234/v1","modelID":"m","contextWindow":1}"#,
            #"{"endpoint":7,"modelID":"m"}"#, #""broken""#,
        ].allSatisfy { try load($0) == InferenceSettings() }
    }
}
