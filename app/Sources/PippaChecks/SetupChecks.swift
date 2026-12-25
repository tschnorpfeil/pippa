import CryptoKit
import Foundation
import PippaCore

// Installer (PiSetup): everything runs against a fake HOME under <repo>/.build/fake-home-*, never the real one.
// Fast and offline with an invented payload (a shell "node" that reports the version). With PIPPA_PI_PAYLOAD
// (folder from `scripts/bundle-pi-payload.sh <folder> --with-node`) it also runs against the real pinned Pi and real Node.
//
//   PIPPA_SETUP_CHECKS=1 PIPPA_PI_PAYLOAD=$PWD/.build/pi-payload swift run --package-path app PippaChecks

private let repoRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()

/// A fresh, fake HOME. Removed after the check (unless PIPPA_KEEP_FAKE_HOME=1).
private func fakeHome(_ name: String) -> URL {
    let url = repoRoot.appendingPathComponent(".build/fake-home-\(name)-\(UUID().uuidString.prefix(8))", isDirectory: true)
    try? fm.createDirectory(at: url, withIntermediateDirectories: true)
    return url
}
private func discard(_ url: URL) {
    if ProcessInfo.processInfo.environment["PIPPA_KEEP_FAKE_HOME"] != "1" { try? fm.removeItem(at: url) } // only our fake HOME
}

/// Invented payload in the releases-v1 layout. "node" is a shell script: `node --version` → v22.23.3,
/// `node <cli.js> --version` → contents of dist/bundle/fake-version next to the CLI (this is how a release gets "broken").
private func fakePayload(in base: URL, version: String = "1.0.4") throws -> PiPayload {
    let dir = base.appendingPathComponent("payload", isDirectory: true)
    let release = dir.appendingPathComponent("release", isDirectory: true)
    let bundle = release.appendingPathComponent("node_modules/@earendil-works/pi-coding-agent/dist/bundle", isDirectory: true)
    try fm.createDirectory(at: bundle, withIntermediateDirectories: true)
    try fm.createDirectory(at: release.appendingPathComponent("node_modules/.bin", isDirectory: true), withIntermediateDirectories: true)
    write("{\n\t\"schemaVersion\": 1,\n\t\"version\": \"\(version)\",\n\t\"packages\": []\n}\n", release.appendingPathComponent("metadata.json"))
    write("{\"name\": \"@earendil-works/pi-coding-agent-install\", \"version\": \"\(version)\"}\n", release.appendingPathComponent("package.json"))
    write("{\"lockfileVersion\": 3}\n", release.appendingPathComponent("package-lock.json"))
    write("#!/usr/bin/env node\n", bundle.appendingPathComponent("cli.js"))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bundle.appendingPathComponent("cli.js").path)
    write(version + "\n", bundle.appendingPathComponent("fake-version"))
    try fm.createSymbolicLink(atPath: release.appendingPathComponent("node_modules/.bin/pi").path,
                              withDestinationPath: "../@earendil-works/pi-coding-agent/dist/bundle/cli.js")
    let bin = dir.appendingPathComponent("bin", isDirectory: true)
    try fm.createDirectory(at: bin, withIntermediateDirectories: true)
    write("""
    #!/bin/sh
    if [ "$1" = --version ]; then echo v22.23.3; exit 0; fi
    if [ "$2" = --version ]; then cat "$(dirname "$(readlink -f "$1")")/fake-version"; exit 0; fi
    exit 3

    """, bin.appendingPathComponent("node"))
    try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: bin.appendingPathComponent("node").path)
    let npm = dir.appendingPathComponent("lib/node_modules/npm/bin", isDirectory: true)
    try fm.createDirectory(at: npm, withIntermediateDirectories: true)
    write("// npm\n", npm.appendingPathComponent("npm-cli.js"))
    return try PiPayload.inDirectory(dir)
}

private func roots(_ home: URL, _ payload: PiPayload) -> PiInstallRoots {
    // Only locations inside the fake HOME: a `pi` in /opt/homebrew/bin on this machine must not influence the check.
    PiInstallRoots(home: home, payload: payload, searchPath: [home.appendingPathComponent(".npm-global/bin"), home.appendingPathComponent(".local/bin")])
}

/// Small model from random bytes plus a catalog entry with its SHA-256 (never the real model files).
private func dummyModel(name: String = "model.safetensors", bytes: Int = 1_048_576, key: String = "dummy-1b") -> (CatalogModel, Data) {
    let data = Data((0..<bytes).map { _ in UInt8.random(in: 0...255) })
    let hash = SHA256.hash(data: data).hexString
    let json: [String: Any] = ["key": key, "label": "Dummy 1B", "repo": "fixture/dummy", "quant": "MLX 4-bit", "memGiB": 1, "ctx": 4096,
                               "pinned": ["revision": "test", "files": [["path": name, "size": bytes, "sha256": hash]]]]
    let model = try! JSONDecoder().decode(CatalogModel.self, from: JSONSerialization.data(withJSONObject: json))
    return (model, data)
}

/// `<Support>/omlx/models`, the installer's models folder, and a model's own folder in it.
private func modelsFolder(_ r: PiInstallRoots) -> URL {
    PiLocalServer.baseDirectory(support: r.support).appendingPathComponent("models", isDirectory: true)
}
private func modelFolder(_ r: PiInstallRoots, _ model: CatalogModel) -> URL {
    modelsFolder(r).appendingPathComponent(model.key, isDirectory: true)
}

private func shell(_ executable: String, _ arguments: [String], environment: [String: String]) -> String? {
    let process = Process(), out = Pipe()
    process.executableURL = URL(fileURLWithPath: executable)
    process.arguments = arguments
    process.environment = environment
    process.standardOutput = out; process.standardError = out
    guard (try? process.run()) != nil else { return nil }
    let data = out.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) : nil
}

private func options(_ model: CatalogModel?, roots search: [ModelLocation]? = nil, port: Int = 18_471) -> PiInstallOptions {
    PiInstallOptions(model: model, modelSearchRoots: search,
                     providerModels: [PiProviderModel(id: model?.key ?? "dummy-1b", name: "Dummy 1B", contextWindow: 4096)], port: port)
}

private func inode(_ url: URL) -> Int? { (try? fm.attributesOfItem(atPath: url.path)[.systemFileNumber] as? NSNumber)?.intValue }
private func linkCount(_ url: URL) -> Int? { (try? fm.attributesOfItem(atPath: url.path)[.referenceCount] as? NSNumber)?.intValue }

/// The app's setup and `PiSession.launcher` (no launch spec yet, so installPi) are two PiInstaller instances
/// on one installation. The second starts while the first is copying the payload. True if both end well and the one
/// release is complete (every file of the payload), Pippa's own in the state, with one layout decision.
private func prepareConcurrently(_ r: PiInstallRoots) -> Bool {
    let staging = r.managedRoot.appendingPathComponent("staging", isDirectory: true)
    let group = DispatchGroup()
    nonisolated(unsafe) var setup: PiSetupState?
    nonisolated(unsafe) var launch: (spec: PiLaunchSpec?, result: PiStepResult?)?
    group.enter()
    Thread.detachNewThread {
        let (model, _) = dummyModel(bytes: 16)
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], freeSpace: { _ in Int64.max })
        setup = flow.prepare()
        group.leave()
    }
    // Only once the first copy exists, like a first message sent while setup is still running.
    let deadline = Date().addingTimeInterval(30)
    while Date() < deadline,
          !((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).contains(where: { $0.hasPrefix("pippa-") }),
          !fm.fileExists(atPath: r.release(.official).path) { usleep(500) }
    group.enter()
    Thread.detachNewThread {
        let installer = PiInstaller(roots: r)
        var result: PiStepResult?
        if installer.launchSpec(modelID: "dummy-1b") == nil { result = installer.installPi() }
        launch = (installer.launchSpec(modelID: "dummy-1b"), result)
        group.leave()
    }
    group.wait()
    func tree(_ root: URL) -> Set<String> { Set((fm.enumerator(atPath: root.path)?.allObjects as? [String]) ?? []) }
    let release = r.release(.official)
    let missing = tree(r.payload.release).subtracting(tree(release))
    let leftovers = ((try? fm.contentsOfDirectory(atPath: staging.path)) ?? []).filter { $0.hasPrefix("pippa-") }
    let saved = PiInstaller(roots: r) // what the next start reads
    let setupOK: Bool
    switch setup { case .ready?, .askDownload?: setupOK = true; default: setupOK = false }
    let ok = setupOK && (launch?.result?.isDone ?? true) && launch?.spec != nil
        && missing.isEmpty && leftovers.isEmpty
        && saved.state.layout == .official && saved.state.didCreate(release)
        && saved.state.modelsFolder == modelsFolder(r).path && saved.state.didCreate(modelsFolder(r))
        && saved.checkReady(modelIDs: [], model: nil).isDone
    if !ok { print("   ", setup as Any, launch?.result?.outcome as Any, "missing:", missing.count, "leftovers:", leftovers, saved.state.layout as Any, "model folder recorded:", saved.state.modelsFolder != nil) }
    return ok
}

func runSetupChecks() async {
    check("Upgrade: old GGUF folders, Pippa's ~/models files, and superseded catalog models go; foreign folders stay") {
        let home = fakeHome("old-models"); defer { discard(home) }
        let support = home.appendingPathComponent("Library/Application Support/Pippa", isDirectory: true)
        let shared = home.appendingPathComponent("models", isDirectory: true)
        for folder in ["models", "llama-slots", "omlx/models/ornith-1.5-9b-mlx-4bit", "omlx/models/inkling-2-mini-oQ3e", "omlx/models/custom-user"] {
            try fm.createDirectory(at: support.appendingPathComponent(folder), withIntermediateDirectories: true)
        }
        try fm.createDirectory(at: shared, withIntermediateDirectories: true)
        let mine = shared.appendingPathComponent("Qwen3.5-9B-Q4_K_M.gguf"), theirs = shared.appendingPathComponent("their.gguf")
        for file in [mine, theirs] { try Data("x".utf8).write(to: file) }
        let oldCatalog = support.appendingPathComponent("omlx/models/ornith-1.5-9b-mlx-4bit")
        var state = PiInstallState()
        state.created = [mine.standardizedFileURL.path, oldCatalog.standardizedFileURL.path]
        let found = Set(PiInstaller.oldModelFiles(support: support, home: home, state: state, keeping: "inkling-2-mini-oQ3e").map(\.lastPathComponent))
        return found == ["models", "llama-slots", "Qwen3.5-9B-Q4_K_M.gguf", "ornith-1.5-9b-mlx-4bit"]
    }
    check("Installer: fresh HOME gets the official layout (marker, current-version, launcher, ~/.local/bin/pi, Node)") {
        let home = fakeHome("fresh"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let (model, data) = dummyModel()
        let lmstudio = home.appendingPathComponent(".lmstudio/models/fixture/dummy", isDirectory: true)
        try fm.createDirectory(at: lmstudio, withIntermediateDirectories: true)
        try data.write(to: lmstudio.appendingPathComponent("model.safetensors"))
        let r = roots(home, payload)
        let installer = PiInstaller(roots: r)
        let results = installer.run(options(model, roots: ExistingModels.defaultRoots(home: home)))
        let install = r.managedRoot
        let marker = try JSONSerialization.jsonObject(with: Data(contentsOf: install.appendingPathComponent("managed-install.json"))) as? [String: Any]
        let entry = marker?["entrypoint"] as? [String: Any]
        let launcher = try String(contentsOf: r.launcher, encoding: .utf8)
        let version = shell(r.entrypoint.path, ["--version"], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
        // Against this machine's real launcher, if present (read only): same content.
        let person = getpwuid(getuid()).flatMap { $0.pointee.pw_dir }.map { String(cString: $0) } ?? ""
        let realLauncher = try? String(contentsOfFile: person + "/.pi/agent/bin/pi", encoding: .utf8)
        let ok = results.map(\.step) == PiInstallStep.allCases && results.allSatisfy(\.isDone)
            && marker?["kind"] as? String == "pi-managed-install" && marker?["layout"] as? String == "releases-v1"
            && entry?["path"] as? String == r.entrypoint.path
            && (try? String(contentsOf: install.appendingPathComponent("current-version"), encoding: .utf8)) == "1.0.4\n"
            && launcher == PiInstaller.launcherScript && fm.isExecutableFile(atPath: r.launcher.path)
            && (realLauncher == nil || realLauncher == launcher)
            && (try? fm.destinationOfSymbolicLink(atPath: r.entrypoint.path)) == "../../.pi/agent/bin/pi"
            && (try? fm.destinationOfSymbolicLink(atPath: r.piNode.appendingPathComponent("current").path)) == "v22.23.3"
            && fm.fileExists(atPath: r.piNode.appendingPathComponent("v22.23.3/lib/node_modules/npm/bin/npm-cli.js").path)
            && version == "1.0.4"
            && installer.state.layout == .official && installer.state.didCreate(r.release(.official))
            && fm.fileExists(atPath: r.stateFile.path)
        if !ok { print("   ", results.map { "\($0.step): \($0.outcome)" }, version ?? "-") }
        return ok
    }

    check("Installer: managed Pi of another version only gets releases/<pin>; current-version and launcher stay") {
        let home = fakeHome("managed"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let old = r.managedRoot.appendingPathComponent("releases/1.0.3", isDirectory: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        try fm.createDirectory(at: r.launcher.deletingLastPathComponent(), withIntermediateDirectories: true)
        write("{\"kind\": \"pi-managed-install\", \"schemaVersion\": 1, \"layout\": \"releases-v1\"}", r.managedRoot.appendingPathComponent("managed-install.json"))
        write("1.0.3\n", r.managedRoot.appendingPathComponent("current-version"))
        write("#!/bin/sh\n# launcher des Nutzers\n", r.launcher)
        let installer = PiInstaller(roots: r)
        let detected = installer.detect()
        let pi = installer.installPi()
        let spec = installer.launchSpec(modelID: "dummy-1b")
        // Her shell takes its `node` from here (runtime/pippa-tools/shell.ts).
        guard spec?.environment["PATH"]?.hasPrefix(r.payload.node.deletingLastPathComponent().path + ":") == true else { return false }
        return detected.outcome == .detected(.managed(currentVersion: "1.0.3"))
            && pi.outcome == .piInstalled(layout: .addedRelease, release: r.release(.addedRelease), reused: false)
            && (try? String(contentsOf: r.managedRoot.appendingPathComponent("current-version"), encoding: .utf8)) == "1.0.3\n"
            && (try? String(contentsOf: r.launcher, encoding: .utf8)) == "#!/bin/sh\n# launcher des Nutzers\n"
            && fm.fileExists(atPath: old.path) && !fm.fileExists(atPath: r.entrypoint.path)
            && !fm.fileExists(atPath: r.piNode.path)
            && spec?.environment["PI_MANAGED_INSTALL_ROOT"] == r.managedRoot.path
            && spec?.launcherArguments == [PiPayload.cliEntry(release: r.release(.addedRelease)).path]
            && spec?.piArguments == ["--provider", "pippa-local", "--model", "dummy-1b"]
            && spec?.environment["PI_OFFLINE"] == "1" && spec?.environment["PI_TELEMETRY"] == "0"
            && spec?.environment["PI_SKIP_VERSION_CHECK"] == "1" && spec?.environment["PIPPA_LLAMA_KEY"] == nil
    }

    check("Installer: the user's existing releases/<pin> is verified and reused; if broken it is left untouched") {
        let home = fakeHome("managed-pin"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        try fm.createDirectory(at: r.managedRoot.appendingPathComponent("releases"), withIntermediateDirectories: true)
        write("{\"kind\": \"pi-managed-install\", \"schemaVersion\": 1, \"layout\": \"releases-v1\"}", r.managedRoot.appendingPathComponent("managed-install.json"))
        write("1.0.4\n", r.managedRoot.appendingPathComponent("current-version"))
        try fm.copyItem(at: payload.release, to: r.release(.addedRelease))
        // A foreign, working release need not contain Pippa's packaging metadata.
        try fm.removeItem(at: r.release(.addedRelease).appendingPathComponent("package-lock.json"))
        let installer = PiInstaller(roots: r)
        let reused = installer.installPi()
        let fakeVersion = PiPayload.cliEntry(release: r.release(.addedRelease)).deletingLastPathComponent().appendingPathComponent("fake-version")
        write("kaputt\n", fakeVersion)
        let broken = installer.installPi()
        return reused.outcome == .piInstalled(layout: .addedRelease, release: r.release(.addedRelease), reused: true)
            && !installer.state.didCreate(r.release(.addedRelease))
            && !fm.fileExists(atPath: r.release(.addedRelease).appendingPathComponent("package-lock.json").path)
            && broken.outcome == .failed(.releaseBroken(r.release(.addedRelease).path))
            && (try? String(contentsOf: fakeVersion, encoding: .utf8)) == "kaputt\n"
    }

    check("Installer: a previously incomplete own release is not launchable and is repaired even when its version still matches") {
        let home = fakeHome("incomplete-owned"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let relative = "node_modules/extension-loader/index.js"
        let dependency = payload.release.appendingPathComponent(relative)
        try fm.createDirectory(at: dependency.deletingLastPathComponent(), withIntermediateDirectories: true)
        write("module.exports = {}\n", dependency)
        let r = roots(home, payload), installer = PiInstaller(roots: roots(home, payload))
        guard installer.installPi().isDone else { return false }
        // The old race could also lose the state record; the marker still identifies Pippa's copy.
        var state = PiInstallState.load(from: r.stateFile)
        state.created.removeAll { $0 == r.release(.official).standardizedFileURL.path }
        try state.save(to: r.stateFile)
        let missing = r.release(.official).appendingPathComponent(relative)
        try fm.removeItem(at: missing)
        guard shell(payload.node.path, [PiPayload.cliEntry(release: r.release(.official)).path, "--version"], environment: [:]) == r.pin,
              PiInstaller(roots: r).launchSpec(modelID: "dummy-1b") == nil else { return false }
        let repaired = PiInstaller(roots: r).installPi()
        return repaired.outcome == .piInstalled(layout: .official, release: r.release(.official), reused: false)
            && (try? Data(contentsOf: missing)) == Data("module.exports = {}\n".utf8)
            && PiInstaller(roots: r).launchSpec(modelID: "dummy-1b") != nil
    }

    check("Installer: foreign pi (npm global) → own root folder; ~/.pi/agent/install and ~/.local/bin/pi stay untouched") {
        let home = fakeHome("unmanaged"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let foreign = home.appendingPathComponent(".npm-global/bin/pi")
        try fm.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        write("#!/bin/sh\necho 0.9.0\n", foreign)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: foreign.path)
        let installer = PiInstaller(roots: r)
        let detected = installer.detect()
        let pi = installer.installPi()
        let spec = installer.launchSpec(modelID: "dummy-1b")
        return detected.outcome == .detected(.unmanaged(path: foreign.path))
            && pi.outcome == .piInstalled(layout: .pippaRoot, release: r.release(.pippaRoot), reused: false)
            && !fm.fileExists(atPath: r.managedRoot.path) && !fm.fileExists(atPath: r.entrypoint.path)
            && !fm.fileExists(atPath: r.pippaRoot.appendingPathComponent("managed-install.json").path)
            && spec?.environment["PI_MANAGED_INSTALL_ROOT"] == nil
            && spec?.launcherArguments.first?.hasPrefix(r.pippaRoot.path) == true
    }

    check("Installer: models.json merge keeps foreign providers, backs up once, leaves unreadable files alone") {
        let home = fakeHome("models-json"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        try fm.createDirectory(at: r.agentDirectory, withIntermediateDirectories: true)
        let original = """
        {"providers": {"ollama": {"baseUrl": "http://localhost:11434/v1", "api": "openai-completions", "apiKey": "ollama", "models": [{"id": "qwen2.5-coder:7b"}]},
                       "pippa-local": {"baseUrl": "http://127.0.0.1:1/v1", "models": []}},
         "custom": {"keep": true}}
        """
        write(original, r.modelsJSON)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: r.modelsJSON.path)
        let installer = PiInstaller(roots: r)
        let models = [PiProviderModel(id: "qwen3.5-9b-q4", name: "Qwen3.5 9B", contextWindow: 16384)]
        let first = installer.writeProvider(models: models, port: 18_471)
        let again = installer.writeProvider(models: models, port: 18_471)
        let moved = installer.writeProvider(models: models, port: 18_472)
        let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: r.modelsJSON)) as? [String: Any]
        let providers = doc?["providers"] as? [String: Any]
        let ours = providers?["pippa-local"] as? [String: Any]
        let ollama = providers?["ollama"] as? [String: Any]
        let backups = try fm.contentsOfDirectory(atPath: r.agentDirectory.path).filter { $0.hasSuffix(".bak") }
        let backupText = try backups.first.map { try String(contentsOf: r.agentDirectory.appendingPathComponent($0), encoding: .utf8) }
        let mode = (try? fm.attributesOfItem(atPath: r.modelsJSON.path)[.posixPermissions] as? NSNumber)?.intValue
        let leftovers = try fm.contentsOfDirectory(atPath: r.agentDirectory.path).filter { $0.contains("pippa-") && !$0.hasSuffix(".bak") }

        // Unreadable (comment, as Pi allows): change nothing, no backup.
        let other = fakeHome("models-json-bad"); defer { discard(other) }
        let r2 = roots(other, payload)
        try fm.createDirectory(at: r2.agentDirectory, withIntermediateDirectories: true)
        let commented = "{\n  // eigener Kommentar\n  \"providers\": {}\n}\n"
        write(commented, r2.modelsJSON)
        let refused = PiInstaller(roots: r2).writeProvider(models: models, port: 18_471)
        return first.outcome == .providerWritten(port: 18_471, backup: installer.state.modelsJSONBackup.map(URL.init(fileURLWithPath:)), changed: true)
            && again.outcome == .providerWritten(port: 18_471, backup: installer.state.modelsJSONBackup.map(URL.init(fileURLWithPath:)), changed: false)
            && moved.isDone && ours?["baseUrl"] as? String == "http://127.0.0.1:18472/v1"
            && ours?["apiKey"] as? String == "!/bin/cat '\(PiInstaller.keyFile(support: r.support).path)'" && ours?["api"] as? String == "openai-completions"
            && ((ours?["models"] as? [[String: Any]])?.first?["id"] as? String) == "qwen3.5-9b-q4"
            && ollama?["apiKey"] as? String == "ollama" && (doc?["custom"] as? [String: Any])?["keep"] as? Bool == true
            && backups.count == 1 && backupText == original && mode == 0o600 && leftovers.isEmpty
            && refused.outcome == .failed(.modelsJSONUnreadable(r2.modelsJSON.path))
            && (try? String(contentsOf: r2.modelsJSON, encoding: .utf8)) == commented
            && (try? fm.contentsOfDirectory(atPath: r2.agentDirectory.path)) == ["models.json"]
    }

    check("Installer: Pi settings get compaction and thinking per pippa-local model (Ornith + Inkling); the person's own values stay") {
        let home = fakeHome("pi-settings"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let ornith = "ornith-1.5-9b-mlx-4bit"
        let inkling = "inkling-2-mini-oQ3e"
        try fm.createDirectory(at: r.agentDirectory, withIntermediateDirectories: true)
        write(#"{"theme": "dark", "modelThinkingLevels": {"pippa-local/other-model": "high"}}"#, r.piSettingsJSON)
        let models = [PiProviderModel(id: ornith, name: "Ornith", contextWindow: 16384),
                      PiProviderModel(id: inkling, name: "Inkling 2 Mini", contextWindow: 32768, maxTokens: 16384, input: ["text", "image"]),
                      PiProviderModel(id: "other-model", name: "Other", contextWindow: 32768)]
        let qwen = "qwen4-35b-a3b-oQ3h"
        let qwenLevels = PiModelTuning.merge(into: [:], models: [PiProviderModel(id: qwen, name: "Qwen", contextWindow: 32768)])["modelThinkingLevels"] as? [String: String]
        let wrote = PiInstaller(roots: r).writeModelTuning(models: models)
        let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: r.piSettingsJSON)) as? [String: Any]
        let overrides = (doc?["compaction"] as? [String: Any])?["modelOverrides"] as? [String: [String: Int]]
        let levels = doc?["modelThinkingLevels"] as? [String: String]
        let small = overrides?["pippa-local/\(ornith)"], ink = overrides?["pippa-local/\(inkling)"], large = overrides?["pippa-local/other-model"]
        // A level the person chose stays; Pippa's default (the catalog's "medium") only goes where none is set.
        let kept = PiModelTuning.merge(into: ["modelThinkingLevels": ["pippa-local/\(ornith)": "off"]],
                                       models: [models[0]])["modelThinkingLevels"] as? [String: String]
        // Pi 1.6.0 keeps 4096 tokens off max_tokens; at the compaction threshold the answer must still get >= 3072,
        // and reserve + kept tail must fit the window so compaction can cut somewhere.
        let safety = PiModelTuning.piContextSafetyTokens
        let tuned = safety == 4096
            && PiModelTuning.reserveTokens(contextWindow: 4096, maxTokens: 4096) == 1792
            && PiModelTuning.keepRecentTokens(contextWindow: 4096) == 512
            && PiModelTuning.reserveTokens(contextWindow: 16384, maxTokens: 4096) == 7168
            && PiModelTuning.keepRecentTokens(contextWindow: 16384) == 2048
            && PiModelTuning.reserveTokens(contextWindow: 32768, maxTokens: 4096) == 8192
            && PiModelTuning.reserveTokens(contextWindow: 32768, maxTokens: 16384) == 12288
            && PiModelTuning.keepRecentTokens(contextWindow: 32768) == 4096
            && [(16384, 4096), (32768, 4096), (32768, 16384)].allSatisfy { ctx, maxTokens in
                let reserve = PiModelTuning.reserveTokens(contextWindow: ctx, maxTokens: maxTokens)
                return min(maxTokens, reserve - safety) >= 3072 && reserve + PiModelTuning.keepRecentTokens(contextWindow: ctx) < ctx
            }
        // A whole page fits into one answer, on a Mac with 16 GB as well; the larger model keeps its own limit.
        func longest(_ key: String, _ window: Int) -> Int? { ModelCatalog.bundled().model(key).map { PiProviderModel(model: $0, contextWindow: window).maxTokens } }
        let answers = longest(ornith, 16384) == 6144 && longest(ornith, 32768) == 8192 && longest(qwen, 32768) == 16384
        // Provider entry: Ornith thinks via enable_thinking; Inkling via reasoning_effort + vision input.
        let entry = PiInstaller.providerEntry(models: models, port: 1, keyFile: PiInstaller.keyFile(support: r.support))
        let listed = entry["models"] as? [[String: Any]] ?? []
        let map = listed.first?["thinkingLevelMap"] as? [String: Any]
        let compat = listed.first?["compat"] as? [String: Any]
        let inkEntry = listed.count > 1 ? listed[1] : nil
        let inkMap = inkEntry?["thinkingLevelMap"] as? [String: Any]
        let inkCompat = inkEntry?["compat"] as? [String: Any]
        return wrote && doc?["theme"] as? String == "dark"
            && small?["reserveTokens"] == 7168 && small?["keepRecentTokens"] == 2048
            && ink?["reserveTokens"] == 12288 && ink?["keepRecentTokens"] == 4096
            && large?["reserveTokens"] == 8192 && large?["keepRecentTokens"] == 4096
            && tuned
            && levels?["pippa-local/\(ornith)"] == "medium" && levels?["pippa-local/\(inkling)"] == "medium"
            && levels?["pippa-local/other-model"] == "high"
            && kept?["pippa-local/\(ornith)"] == "off"
            && qwenLevels?["pippa-local/\(qwen)"] == "high"
            && PiReasoningStyle.of(modelKey: ornith) == .enableThinking
            && PiReasoningStyle.of(modelKey: inkling) == .reasoningEffort
            && PiReasoningStyle.of(modelKey: "other-model") == nil
            && listed.first?["reasoning"] as? Bool == true
            && map?["off"] as? String == "off" && map?["medium"] as? String == "medium" && map?["high"] is NSNull && map?["low"] is NSNull
            && compat?["thinkingFormat"] as? String == "qwen-chat-template"
            && inkEntry?["reasoning"] as? Bool == true
            && answers
            && inkEntry?["maxTokens"] as? Int == 16384
            && inkEntry?["input"] as? [String] == ["text", "image"]
            && inkMap?["off"] as? String == "none" && inkMap?["medium"] as? String == "medium" && inkMap?["high"] as? String == "high"
            && inkCompat?["supportsReasoningEffort"] as? Bool == true
            && inkCompat?["maxTokensField"] as? String == "max_tokens"
            && listed.last?["reasoning"] == nil && listed.last?["thinkingLevelMap"] == nil
    }

    check("Online model effort: picks medium when supported, falls back cleanly, never overwrites user overrides, and keeps unreadable files untouched") {
        guard PiModelTuning.defaultOnlineEffort(supportedEfforts: nil) == nil,
              PiModelTuning.defaultOnlineEffort(supportedEfforts: []) == nil,
              PiModelTuning.defaultOnlineEffort(supportedEfforts: ["off"]) == "off",
              PiModelTuning.defaultOnlineEffort(supportedEfforts: ["off", "low", "medium", "high"]) == "medium",
              PiModelTuning.defaultOnlineEffort(supportedEfforts: ["off", "high", "low"]) == "low",
              PiModelTuning.defaultOnlineEffort(supportedEfforts: ["off", "high", "xhigh"]) == "high",
              PiModelTuning.defaultOnlineEffort(supportedEfforts: ["off", "minimal"]) == "minimal",
              PiModelTuning.defaultOnlineEffort(supportedEfforts: ["xhigh", "max"]) == "xhigh" else { return false }

        let home = fakeHome("online-effort"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        try fm.createDirectory(at: r.agentDirectory, withIntermediateDirectories: true)
        write(#"{"theme": "dark", "modelThinkingLevels": {"openai/existing": "high"}}"#, r.piSettingsJSON)
        let installer = PiInstaller(roots: r)
        let wroteMedium = installer.writeOnlineModelEffort(providerID: "openai", modelID: "gpt-5.5",
                                                           supportedEfforts: ["off", "low", "medium", "high"])
        let keptOverride = installer.writeOnlineModelEffort(providerID: "openai", modelID: "existing",
                                                            supportedEfforts: ["off", "low", "medium", "high"])
        let wroteNonReasoning = installer.writeOnlineModelEffort(providerID: "anthropic", modelID: "fast",
                                                                 supportedEfforts: ["off"])
        let skippedNil = installer.writeOnlineModelEffort(providerID: "google", modelID: "unknown", supportedEfforts: nil)
        let doc = try JSONSerialization.jsonObject(with: Data(contentsOf: r.piSettingsJSON)) as? [String: Any]
        let levels = doc?["modelThinkingLevels"] as? [String: String]

        // A global defaultThinkingLevel set by the person stays untouched (no per-model entry overrides it).
        let globalHome = fakeHome("online-effort-global"); defer { discard(globalHome) }
        let globalRoots = roots(globalHome, payload)
        let customAgent = globalHome.appendingPathComponent("custom-agent", isDirectory: true)
        try fm.createDirectory(at: customAgent, withIntermediateDirectories: true)
        write(#"{"defaultThinkingLevel": "high"}"#, customAgent.appendingPathComponent("settings.json"))
        let keptGlobal = PiInstaller(roots: globalRoots).writeOnlineModelEffort(providerID: "openai", modelID: "gpt-5.5",
                                                                                supportedEfforts: ["off", "low", "medium", "high"],
                                                                                agentDirectory: customAgent)
        let globalDoc = try JSONSerialization.jsonObject(with: Data(contentsOf: customAgent.appendingPathComponent("settings.json"))) as? [String: Any]
        // Custom agentDirectory without global override writes into that directory, not roots.piSettingsJSON.
        let customAgent2 = globalHome.appendingPathComponent("custom-agent-2", isDirectory: true)
        let wroteCustom = PiInstaller(roots: globalRoots).writeOnlineModelEffort(providerID: "openai", modelID: "gpt-5.5",
                                                                                 supportedEfforts: ["off", "low", "medium", "high"],
                                                                                 agentDirectory: customAgent2)
        let customDoc = try JSONSerialization.jsonObject(with: Data(contentsOf: customAgent2.appendingPathComponent("settings.json"))) as? [String: Any]

        // Missing metadata on a fresh home creates no settings.json.
        let freshHome = fakeHome("online-effort-fresh"); defer { discard(freshHome) }
        let freshRoots = roots(freshHome, payload)
        let freshSkipped = PiInstaller(roots: freshRoots).writeOnlineModelEffort(providerID: "openai", modelID: "m", supportedEfforts: nil)

        // Unreadable settings.json stays untouched and returns false.
        let badHome = fakeHome("online-effort-bad"); defer { discard(badHome) }
        let badRoots = roots(badHome, payload)
        try fm.createDirectory(at: badRoots.agentDirectory, withIntermediateDirectories: true)
        let brokenJSON = "{ // comment\n }\n"
        write(brokenJSON, badRoots.piSettingsJSON)
        let refused = PiInstaller(roots: badRoots).writeOnlineModelEffort(providerID: "openai", modelID: "gpt-5.5",
                                                                          supportedEfforts: ["off", "medium"])

        return wroteMedium && keptOverride && wroteNonReasoning && skippedNil
            && doc?["theme"] as? String == "dark"
            && levels?["openai/gpt-5.5"] == "medium"
            && levels?["openai/existing"] == "high"
            && levels?["anthropic/fast"] == "off"
            && levels?["google/unknown"] == nil
            && keptGlobal && globalDoc?["defaultThinkingLevel"] as? String == "high" && globalDoc?["modelThinkingLevels"] == nil
            && wroteCustom && (customDoc?["modelThinkingLevels"] as? [String: String])?["openai/gpt-5.5"] == "medium"
            && !fm.fileExists(atPath: globalRoots.piSettingsJSON.path)
            && freshSkipped && !fm.fileExists(atPath: freshRoots.piSettingsJSON.path)
            && !refused && (try? String(contentsOf: badRoots.piSettingsJSON, encoding: .utf8)) == brokenJSON
    }

    check("Installer: model adopted without asking via clone, hardlink or copy into <models>/<key>/; originals stay") {
        let home = fakeHome("adopt"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let file = "model.safetensors"
        let lmstudio = home.appendingPathComponent(".lmstudio/models/fixture/dummy/\(file)")
        try fm.createDirectory(at: lmstudio.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: lmstudio)

        // Clone (APFS): separate file, same content, original unchanged.
        let clone = PiInstaller(roots: r)
        _ = clone.prepareModelsFolder()
        let cloned = clone.provideModel(model, searchRoots: ExistingModels.defaultRoots(home: home))
        let dest = modelFolder(r, model).appendingPathComponent(file)
        let cloneOK = cloned.outcome == .modelReady(file: dest, method: .clone, source: "LM Studio")
            && (try? Data(contentsOf: dest)) == data && (try? Data(contentsOf: lmstudio)) == data && inode(dest) != inode(lmstudio)

        // Hardlink (when cloning is impossible), from the Hugging Face cache: the snapshot's symlink leads to the blob.
        let homeB = fakeHome("adopt-link"); defer { discard(homeB) }
        let rB = roots(homeB, payload)
        let hub = homeB.appendingPathComponent(".cache/huggingface/hub/models--fixture--dummy")
        let blob = hub.appendingPathComponent("blobs/\(model.pinned!.files[0].sha256)")
        try fm.createDirectory(at: blob.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createDirectory(at: hub.appendingPathComponent("snapshots/rev1"), withIntermediateDirectories: true)
        try data.write(to: blob)
        try fm.createSymbolicLink(atPath: hub.appendingPathComponent("snapshots/rev1/\(file)").path,
                                  withDestinationPath: "../../blobs/\(model.pinned!.files[0].sha256)")
        let link = PiInstaller(roots: rB)
        link.adoptionMethods = [.hardlink, .copy]
        _ = link.prepareModelsFolder()
        let linked = link.provideModel(model, searchRoots: ExistingModels.defaultRoots(home: homeB))
        let destB = modelFolder(rB, model).appendingPathComponent(file)
        let linkOK = linked.outcome == .modelReady(file: destB, method: .hardlink, source: "Hugging Face")
            && fm.fileExists(atPath: blob.path) && linkCount(blob) == 2 && inode(destB) == inode(blob)
            && link.state.adopted.first?.method == .hardlink

        // Only copy possible: copied without asking (enough space), from oMLX's own folder.
        let homeC = fakeHome("adopt-copy"); defer { discard(homeC) }
        let rC = roots(homeC, payload)
        let omlx = homeC.appendingPathComponent(".omlx/models/dummy/\(file)")
        try fm.createDirectory(at: omlx.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: omlx)
        let copy = PiInstaller(roots: rC)
        copy.adoptionMethods = [.copy]
        _ = copy.prepareModelsFolder()
        let copied = copy.provideModel(model, searchRoots: ExistingModels.defaultRoots(home: homeC))
        let destC = modelFolder(rC, model).appendingPathComponent(file)
        let copyOK = !fm.fileExists(atPath: destC.path + ".import")
            && copied.outcome == .modelReady(file: destC, method: .copy, source: "oMLX")
            && (try? Data(contentsOf: omlx)) == data && (try? Data(contentsOf: destC)) == data

        // Wrong content (same size): nothing adopted, source untouched, the right one is downloaded instead.
        let homeD = fakeHome("adopt-bad"); defer { discard(homeD) }
        let rD = roots(homeD, payload)
        var wrong = data; wrong[0] ^= 0xFF
        let bad = homeD.appendingPathComponent(".lmstudio/models/fixture/dummy/\(file)")
        try fm.createDirectory(at: bad.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wrong.write(to: bad)
        let mismatch = PiInstaller(roots: rD)
        _ = mismatch.prepareModelsFolder()
        let skipped = mismatch.provideModel(model, searchRoots: ExistingModels.defaultRoots(home: homeD))
        let badOK = skipped.outcome == .needsDownload(bytes: Int64(data.count))
            && !fm.fileExists(atPath: modelFolder(rD, model).appendingPathComponent(file).path)
            && (try? Data(contentsOf: bad)) == wrong
        if !(cloneOK && linkOK && copyOK && badOK) { print("   ", cloneOK, linkOK, copyOK, badOK, cloned.outcome, linked.outcome, copied.outcome, skipped.outcome) }
        return cloneOK && linkOK && copyOK && badOK
    }

    check("Installer: a wrong model file in Pippa's own folder (older download) is removed and loaded again") {
        let home = fakeHome("model-wrong"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let (model, data) = dummyModel()
        var wrong = data; wrong[0] ^= 0xFF
        let r = roots(home, payload)
        let own = PiInstaller(roots: r)
        _ = own.prepareModelsFolder()
        let stale = modelFolder(r, model).appendingPathComponent("model.safetensors")
        try fm.createDirectory(at: stale.deletingLastPathComponent(), withIntermediateDirectories: true)
        try wrong.write(to: stale)
        try "0000".write(to: stale.appendingPathExtension("ok"), atomically: true, encoding: .utf8)
        let reloaded = own.provideModel(model, searchRoots: [])
        let ok = reloaded.outcome == .needsDownload(bytes: Int64(data.count))
            && !fm.fileExists(atPath: stale.path) && !fm.fileExists(atPath: stale.appendingPathExtension("ok").path)
        if !ok { print("   ", reloaded.outcome) }
        return ok
    }

    check("Installer: second run changes nothing (idempotent); repair only replaces Pippa's own release") {
        let home = fakeHome("rerun"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let source = home.appendingPathComponent(".lmstudio/models/fixture/dummy/model.safetensors")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: source)
        let search = ExistingModels.defaultRoots(home: home)
        let first = PiInstaller(roots: r).run(options(model, roots: search))
        let models = try Data(contentsOf: r.modelsJSON)
        let createdBefore = PiInstallState.load(from: r.stateFile).created
        let second = PiInstaller(roots: r)
        let rerun = second.run(options(model, roots: search)) // models folder is remembered
        let unchanged = first.allSatisfy(\.isDone) && rerun.allSatisfy(\.isDone) && rerun.count == PiInstallStep.allCases.count
            && rerun[1].outcome == .piInstalled(layout: .official, release: r.release(.official), reused: true)
            && rerun[3].outcome == .modelReady(file: modelFolder(r, model).appendingPathComponent("model.safetensors"), method: nil, source: nil)
            && rerun[4].outcome == .providerWritten(port: 18_471, backup: nil, changed: false)
            && second.state.created == createdBefore && (try? Data(contentsOf: r.modelsJSON)) == models
        // Own release damaged: the ready check reports it, repair replaces it.
        write("kaputt\n", PiPayload.cliEntry(release: r.release(.official)).deletingLastPathComponent().appendingPathComponent("fake-version"))
        let broken = second.checkReady(modelIDs: ["dummy-1b"], model: model)
        let repaired = second.repair(.pi, options(model, roots: search))
        let ready = second.checkReady(modelIDs: ["dummy-1b"], model: model)
        if !unchanged { print("   ", first.map(\.outcome), rerun.map(\.outcome)) }
        return unchanged && broken.outcome == .failed(.versionMismatch(found: "kaputt", expected: "1.0.4"))
            && repaired.outcome == .piInstalled(layout: .official, release: r.release(.official), reused: false)
            && ready.outcome == .ready(version: "1.0.4")
    }

    check("Installer: interrupted run is resumed (layout from install-state.json, leftovers cleaned up)") {
        let home = fakeHome("resume"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        // Aborted after the release: marker, current-version, launcher are missing, a half-finished staging folder is lying around.
        let first = PiInstaller(roots: r)
        _ = first.detect()
        _ = first.installPi()
        for name in ["managed-install.json", "current-version"] { try fm.removeItem(at: r.managedRoot.appendingPathComponent(name)) }
        try fm.removeItem(at: r.launcher)
        try fm.removeItem(at: r.entrypoint)
        let junk = r.managedRoot.appendingPathComponent("staging/pippa-1.0.4-abgebrochen/node_modules", isDirectory: true)
        try fm.createDirectory(at: junk, withIntermediateDirectories: true)
        // Without the marker a fresh detection would see "foreign"; the remembered state applies.
        let fresh = PiInstaller.detect(r)
        // A half-finished model adoption sits as .import in the model's folder.
        let source = home.appendingPathComponent(".lmstudio/models/fixture/dummy/model.safetensors")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: source)
        let folder = modelFolder(r, model)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.prefix(1000).write(to: folder.appendingPathComponent("model.safetensors.import"))
        let resumed = PiInstaller(roots: r)
        let results = resumed.run(options(model, roots: ExistingModels.defaultRoots(home: home)))
        return fresh == .unmanaged(path: r.managedRoot.path)
            && results.allSatisfy(\.isDone) && resumed.state.layout == .official
            && PiInstaller.detect(r) == .managed(currentVersion: "1.0.4")
            && fm.isExecutableFile(atPath: r.launcher.path)
            && !fm.fileExists(atPath: junk.deletingLastPathComponent().path)
            && !fm.fileExists(atPath: folder.appendingPathComponent("model.safetensors.import").path)
            && (try? Data(contentsOf: folder.appendingPathComponent("model.safetensors"))) == data
    }

    check("Installer: setup and the first start prepare one fresh HOME at the same time; neither deletes the other's copy, the release is complete") {
        let home = fakeHome("concurrent"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        // Hold the waiting launcher's reuse check long enough for setup's following state writes to finish.
        let node = try String(contentsOf: payload.node, encoding: .utf8)
        write(node.replacingOccurrences(of: "if [ \"$2\" = --version ];", with: "case \"$1\" in */install/releases/*) sleep 0.3;; esac\nif [ \"$2\" = --version ];"), payload.node)
        for index in 0..<120 { // a payload big enough that the copy is still running when the second one starts
            let package = payload.release.appendingPathComponent("node_modules/dep-\(index)/lib", isDirectory: true)
            try fm.createDirectory(at: package, withIntermediateDirectories: true)
            for file in 0..<30 { write("module.exports = \(file)\n", package.appendingPathComponent("file-\(file).js")) }
        }
        return prepareConcurrently(roots(home, payload))
    }

    check("Installer: models folder <Support>/omlx/models without asking (excluded from Time Machine); port stays stable") {
        let home = fakeHome("folder"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let results = PiInstaller(roots: r).run(options(nil))
        let port = PiInstaller.stablePort(support: r.support)
        let folder = modelsFolder(r)
        let excluded = (try? folder.resourceValues(forKeys: [.isExcludedFromBackupKey]))?.isExcludedFromBackup == true
        return results.allSatisfy(\.isDone) && results.contains { $0.outcome == .modelsFolder(folder, shared: false) }
            && folder.path == r.support.appendingPathComponent("omlx/models").path && excluded
            && port > 0 && PiInstaller.stablePort(support: r.support) == port
            && PippaSettings.load(from: r.support).serverPort == port
    }

    await runSetupFlowChecks()
    await runTerminalAutostartChecks()
    runPiUpgradeChecks()

    // With the real payload: the pinned Pi (version from the payload, scripts/bump-pi.sh) with Pippa's Node, launcher via the terminal path.
    guard let path = ProcessInfo.processInfo.environment["PIPPA_PI_PAYLOAD"], let real = try? PiPayload.inDirectory(URL(fileURLWithPath: path)) else {
        print("– Installer mit echter Ladung übersprungen (PIPPA_PI_PAYLOAD fehlt)")
        return
    }
    check("Installer (real payload): fresh HOME, launcher `pi --version` = \(real.version) with copied Node, start via PiLaunchSpec") {
        let home = fakeHome("real"); defer { discard(home) }
        let r = roots(home, real)
        let installer = PiInstaller(roots: r)
        let started = Date()
        let pi = installer.installPi()
        let seconds = Date().timeIntervalSince(started)
        let viaLauncher = shell(r.entrypoint.path, ["--version"], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
        let spec = installer.launchSpec(modelID: "dummy-1b")
        let viaSpec = spec.flatMap { shell($0.executable.path, $0.launcherArguments + ["--version"], environment: $0.environment) }
        let npm = shell(r.piNode.appendingPathComponent("current/bin/npm").path, ["--version"],
                        environment: ["HOME": home.path, "PATH": r.piNode.appendingPathComponent("current/bin").path + ":/usr/bin:/bin"])
        print(String(format: "    Pi step %.1f s, launcher: %@, spec: %@, npm: %@", seconds, viaLauncher ?? "-", viaSpec ?? "-", npm ?? "-"))
        return pi.isDone && viaLauncher == real.version && viaSpec == real.version && npm != nil
    }
    check("Installer (real payload): setup and the first start at the same time leave a release that loads Pippa's TypeScript extension") {
        let home = fakeHome("real-concurrent"); defer { discard(home) }
        let r = roots(home, real)
        guard prepareConcurrently(r), let extensionFolder = real.terminalExtension else { return false }
        // `--version` passes even without jiti; loading a TypeScript extension (as every Pippa session does) does not.
        let spec = PiInstaller(roots: r).launchSpec(modelID: "dummy-1b")
        let process = Process(), out = Pipe()
        process.executableURL = spec?.executable
        process.arguments = (spec?.launcherArguments ?? []) + ["-e", extensionFolder.appendingPathComponent("index.ts").path, "--list-models"]
        process.environment = (spec?.environment ?? [:]).merging(["PI_CODING_AGENT_DIR": home.appendingPathComponent("agent").path]) { $1 }
        process.standardOutput = out; process.standardError = out
        guard (try? process.run()) != nil else { return false }
        let output = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        if output.contains("Failed to load extension") { print("   ", output.prefix(300)) }
        return process.terminationStatus == 0 && !output.contains("Failed to load extension")
    }
    check("Installer (real payload): own root folder starts without PI_MANAGED_INSTALL_ROOT") {
        let home = fakeHome("real-own"); defer { discard(home) }
        let r = roots(home, real)
        let foreign = home.appendingPathComponent(".npm-global/bin/pi")
        try fm.createDirectory(at: foreign.deletingLastPathComponent(), withIntermediateDirectories: true)
        write("#!/bin/sh\necho 0.9.0\n", foreign)
        try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: foreign.path)
        let installer = PiInstaller(roots: r)
        let pi = installer.installPi()
        let spec = installer.launchSpec(modelID: "dummy-1b")
        let viaSpec = spec.flatMap { shell($0.executable.path, $0.launcherArguments + ["--version"], environment: $0.environment) }
        return pi.isDone && installer.state.layout == .pippaRoot && viaSpec == real.version && spec?.environment["PI_MANAGED_INSTALL_ROOT"] == nil
    }
    // Pi switch with real payloads (scripts/bump-pi.sh sets PIPPA_PI_PAYLOAD_PREVIOUS to the payload of the old pin).
    if let previousPath = ProcessInfo.processInfo.environment["PIPPA_PI_PAYLOAD_PREVIOUS"],
       let previous = try? PiPayload.inDirectory(URL(fileURLWithPath: previousPath)), previous.version != real.version {
        check("Pi-Wechsel (echte Ladungen): \(previous.version) → \(real.version), terminal launcher follows, old release stays") {
            let home = fakeHome("real-upgrade"); defer { discard(home) }
            let old = roots(home, previous)
            guard PiInstaller(roots: old).installPi().isDone else { return false }
            let new = roots(home, real)
            let installer = PiInstaller(roots: new)
            let pi = installer.installPi()
            let viaLauncher = shell(new.entrypoint.path, ["--version"], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
            let viaSpec = installer.launchSpec(modelID: "dummy-1b").flatMap { shell($0.executable.path, $0.launcherArguments + ["--version"], environment: $0.environment) }
            print("    launcher: \(viaLauncher ?? "-"), spec: \(viaSpec ?? "-")")
            return pi.isDone && viaLauncher == real.version && viaSpec == real.version && fm.fileExists(atPath: old.release(.official).path)
        }
    }
}

// Installer without technical questions (PiSetupFlow): the only question is the download (runtime and model together);
// adoption, models folder, Pi and models.json run silently. Download is a stub only (writes the test file), never
// touches the network; the runtime is a stand-in (an unpacked folder or a local archive).
private final class Recorder<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [Value] = []
    func add(_ value: Value) { lock.withLock { values.append(value) } }
    var all: [Value] { lock.withLock { values } }
}

private func stubDownload(_ data: Data, fail: (any Error & Sendable)? = nil, calls: Recorder<String>? = nil) -> PiInstaller.Download {
    { model, folder, progress in
        calls?.add(model.key)
        if let fail { progress(0.3, 60); throw fail }
        for step in 1...4 { progress(Double(step) / 4, Double(4 - step) * 10) }
        let name = ((model.pinned?.files.first?.path ?? "") as NSString).lastPathComponent
        try data.write(to: folder.appendingPathComponent(name))
        try (model.pinned?.files.first?.sha256 ?? "").write(to: folder.appendingPathComponent(name + ".ok"), atomically: true, encoding: .utf8)
    }
}

/// A runtime that counts as installed: `PIPPA_MLX_RUNTIME_DIR` with an executable `bin/python3`.
private func installedRuntime(_ r: PiInstallRoots, size: Int64 = 123_456) -> MLXRuntime {
    MLXRuntime(support: r.support, environment: ["PIPPA_MLX_RUNTIME_DIR": fakeRuntimeDirectory(in: r.home).path],
               manifest: fakeRuntimeManifest(size: size, sha256: String(repeating: "0", count: 64)))!
}

func runSetupFlowChecks() async {
    check("Setup: existing model adopted without asking, no download, models folder in the support folder") {
        let home = fakeHome("flow-adopt"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let source = home.appendingPathComponent(".lmstudio/models/fixture/dummy/model.safetensors")
        try fm.createDirectory(at: source.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: source)
        let calls = Recorder<String>()
        let search = ExistingModels.defaultRoots(home: home)
        let runtime = installedRuntime(r)
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: search, port: 18_471, runtime: runtime,
                               download: stubDownload(data, calls: calls))
        let before = flow.adoptionSource()
        let state = flow.prepare()
        let again = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: search, port: 18_471, runtime: runtime).prepare()
        let ok = before == "LM Studio" && state == .ready(adoptedFrom: "LM Studio") && calls.all.isEmpty
            && flow.installer.state.modelsFolder == modelsFolder(r).path
            && ModelDownloader(directory: modelFolder(r, model)).isInstalled(model)
            && PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON) == ["dummy-1b"]
            && (try? Data(contentsOf: source)) == data && again == .ready(adoptedFrom: nil) && flow.adoptionSource() == nil
        if !ok { print("   ", before ?? "-", state, again) }
        return ok
    }

    await checkAsync("Setup: the only question is the download (size), everything else is done beforehand; download → ready") {
        let home = fakeHome("flow-download"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: installedRuntime(r),
                               download: stubDownload(data))
        let question = flow.prepare()
        let configuredBefore = PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON) == ["dummy-1b"] && fm.fileExists(atPath: r.release(.official).path)
        let seen = Recorder<Double>()
        let done = await flow.download { value, _ in seen.add(value) }
        let text = PiInstaller.downloadQuestion(bytes: 6_716_356_800)
        let ok = question == .askDownload(bytes: Int64(data.count)) && configuredBefore
            && seen.all == [0.25, 0.5, 0.75, 1] && done == .ready(adoptedFrom: nil)
            && ModelDownloader(directory: modelFolder(r, model)).isInstalled(model)
            && text.contains("10") && text.contains("GB") && !text.contains("Pi ")
        if !ok { print("   ", question, done, seen.all, text) }
        return ok
    }

    await checkAsync("Setup: a new catalog model leaves the installed one in models.json until it is downloaded") {
        let home = fakeHome("flow-switch"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let runtime = installedRuntime(r)
        let ornith = "ornith-1.5-9b-mlx-4bit"
        _ = try installFakeBundledModel(support: r.support, key: ornith)
        let earlier = PiSetupFlow(roots: r, model: ModelCatalog.bundled().model(ornith)!, contextWindow: 16384, searchRoots: [], runtime: runtime)
        let first = earlier.prepare()
        func launchModel() -> String? { ((try? JSONSerialization.jsonObject(with: Data(contentsOf: PiLocalServer.launchFile(support: r.support)))) as? [String: Any])?["modelID"] as? String }
        let launch = launchModel()
        // The model is there (another program had it), the runtime is not yet: also no switch before the question.
        let qwen = "qwen4-35b-a3b-oQ3h"
        _ = try installFakeBundledModel(support: r.support, key: qwen)
        let noRuntime = MLXRuntime(support: r.support, environment: [:], manifest: fakeRuntimeManifest(size: 123_456, sha256: String(repeating: "0", count: 64)))!
        let bigger = ModelCatalog.bundled().model(qwen)!
        let early = PiSetupFlow(roots: r, model: bigger, contextWindow: 32768, searchRoots: [], runtime: noRuntime, freeSpace: { _ in .max }).prepare()
        let untouched = PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON) == [ornith] && launchModel() == ornith
        let (model, data) = dummyModel()
        func flow(_ free: Int64) -> PiSetupFlow {
            PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], runtime: runtime, download: stubDownload(data), freeSpace: { _ in free })
        }
        let full = flow(0).prepare()
        let next = flow(.max)
        let question = next.prepare()
        let waiting = PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON)
        let done = await next.download { _, _ in }
        let after = PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON)
        // Both there: models.json and the launch file name the new one.
        let switched = PiSetupFlow(roots: r, model: bigger, contextWindow: 32768, searchRoots: [], runtime: runtime).prepare()
        let named = PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON) == [qwen] && launchModel() == qwen
        var refused = false
        if case .failed(let problem) = full, case .notEnoughSpace? = problem.failure { refused = true }
        let ok = first == .ready(adoptedFrom: nil) && launch == ornith && early == .askDownload(bytes: 123_456) && untouched
            && switched == .ready(adoptedFrom: nil) && named && refused && question == .askDownload(bytes: Int64(data.count))
            && waiting == [ornith] && done == .ready(adoptedFrom: nil) && after == [model.key]
        if !ok { print("   ", first, launch ?? "-", early, untouched, switched, named, full, question, waiting, done, after) }
        return ok
    }

    await checkAsync("Setup: after an update that brings a stronger AI, Pippa keeps answering with the earlier one: while asked, without room, during and after a failed download") {
        let home = fakeHome("flow-earlier"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let runtime = installedRuntime(r), catalog = ModelCatalog.bundled()
        // What Pippa 1.3.0 left on a Mac with 32 GB: her AI installed and listed, with the entry that version wrote.
        let inkling = "inkling-2-mini-oQ3e"
        _ = try installFakeBundledModel(support: r.support, key: inkling)
        let before = PiSetupFlow(roots: r, model: catalog.model(inkling)!, contextWindow: 32768, searchRoots: [], runtime: runtime)
        guard before.prepare() == .ready(adoptedFrom: nil), before.earlierModel == nil else { return false }
        var old = catalog.model(inkling)!
        old.maxTokens = 1024
        var kept = before.options
        kept.providerModels = [PiProviderModel(model: old, contextWindow: 32768)]
        guard before.installer.perform(.provider, kept).isDone else { return false }
        func answerLimit() -> Int? {
            let root = (try? JSONSerialization.jsonObject(with: Data(contentsOf: r.modelsJSON))) as? [String: Any]
            let provider = (root?["providers"] as? [String: Any])?[PiInstaller.providerKey] as? [String: Any]
            return (provider?["models"] as? [[String: Any]])?.first?["maxTokens"] as? Int
        }
        let limitBefore = answerLimit()

        let (dummy, data) = dummyModel()
        // Moved to a smaller Mac with everything on it: the earlier AI needs more memory than there is, so it does not count.
        let smaller = PiSetupFlow(roots: r, model: catalog.model("ornith-1.5-9b-mlx-4bit")!, contextWindow: 16384, searchRoots: [], runtime: runtime)
        let tooBig = smaller.installedEarlierModel == nil
        let model = { var model = dummy; model.minMemoryGiB = 31; return model }()
        func flow(_ free: Int64 = .max, fails: Bool = false) -> PiSetupFlow {
            PiSetupFlow(roots: r, model: model, contextWindow: 32768, searchRoots: [], runtime: runtime,
                        download: stubDownload(data, fail: fails ? URLError(.networkConnectionLost) : nil), freeSpace: { _ in free })
        }
        @Sendable func usesInkling() -> Bool {
            PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON) == [inkling]
                && (try? PiLocalServer.plan(roots: r, modelID: inkling, runtime: runtime)) != nil
        }
        var status = PiSetupStatus()
        // Asked: she is ready, and the question is only an offer.
        let next = flow(), question = next.prepare()
        status.finish(question, earlierAnswers: next.earlierModel != nil)
        let asked = status == PiSetupStatus(state: .ready(adoptedFrom: nil), upgrade: .askDownload(bytes: Int64(data.count))) && usesInkling()
            && limitBefore == 1024 && answerLimit() == PiProviderModel(model: catalog.model(inkling)!, contextWindow: 32768).maxTokens
        status.show(.downloading(progress: 0.4, remaining: 60))
        let during = status.isReady && status.shown == .downloading(progress: 0.4, remaining: 60)
        // No room for it, and a download that breaks off.
        let crowded = flow(0), full = crowded.prepare()
        status.finish(full, earlierAnswers: crowded.earlierModel != nil)
        var refused = false
        if case .failed(let problem)? = status.upgrade, case .notEnoughSpace? = problem.failure { refused = status.isReady && usesInkling() }
        let broken = flow(fails: true)
        _ = broken.prepare()
        status.finish(await broken.download { _, _ in }, earlierAnswers: broken.earlierModel != nil)
        var brokeOff = false
        if case .failed? = status.upgrade { brokeOff = status.isReady && usesInkling() }
        // There: the stronger one answers, nothing is offered any more.
        // The earlier one is still in its place while an answer may be running.
        let whileAnswering = Recorder<Bool>()
        status.finish(await next.download(beforeSwitch: { whileAnswering.add(usesInkling()) }) { _, _ in }, earlierAnswers: next.earlierModel != nil)
        let done = whileAnswering.all == [true] && status == PiSetupStatus(state: .ready(adoptedFrom: nil)) && next.earlierModel == nil
            && PiInstaller.providerModelIDs(modelsJSON: r.modelsJSON) == [model.key]
        // A first setup has nothing to fall back on: asking still means not ready.
        let fresh = fakeHome("flow-earlier-none"); defer { discard(fresh) }
        let rFresh = roots(fresh, payload)
        let first = PiSetupFlow(roots: rFresh, model: model, contextWindow: 4096, searchRoots: [], runtime: installedRuntime(rFresh), freeSpace: { _ in .max })
        var firstStatus = PiSetupStatus()
        firstStatus.finish(first.prepare(), earlierAnswers: first.earlierModel != nil)
        let ok = tooBig && asked && during && refused && brokeOff && done && !firstStatus.isReady && firstStatus.upgrade == nil
        if !ok { print("   ", tooBig, asked, limitBefore ?? 0, answerLimit() ?? 0, during, refused, brokeOff, done, status, firstStatus) }
        return ok
    }

    await checkAsync("Setup: the download question includes the runtime; it installs from its archive (hash checked), older versions go") {
        let home = fakeHome("flow-runtime"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        // Not installed, to be downloaded: the question names runtime and model together.
        let missing = MLXRuntime(support: r.support, environment: [:], manifest: fakeRuntimeManifest(size: 123_456, sha256: String(repeating: "0", count: 64)))!
        let asked = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: missing,
                                download: stubDownload(data)).prepare()
        // From a local archive (PIPPA_MLX_RUNTIME_ARCHIVE): nothing to download for the runtime, but still installed on "Load".
        let archive = try fakeRuntimeArchive(in: home)
        let hash = try FileDigest.sha256(of: archive)
        let manifest = fakeRuntimeManifest(size: ModelDownloader.fileSize(archive), sha256: hash)
        let local = MLXRuntime(support: r.support, environment: ["PIPPA_MLX_RUNTIME_ARCHIVE": archive.path], manifest: manifest)!
        let old = r.support.appendingPathComponent("mlx-runtime/0.0.1-old", isDirectory: true)
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: local, download: stubDownload(data))
        let question = flow.prepare()
        let done = await flow.download { _, _ in }
        // A damaged archive: the hash decides, nothing is installed.
        let homeB = fakeHome("flow-runtime-bad"); defer { discard(homeB) }
        let rB = roots(homeB, payload)
        let damaged = MLXRuntime(support: rB.support, environment: ["PIPPA_MLX_RUNTIME_ARCHIVE": archive.path],
                                 manifest: fakeRuntimeManifest(size: manifest.size, sha256: String(repeating: "1", count: 64)))!
        let badFlow = PiSetupFlow(roots: rB, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: damaged, download: stubDownload(data))
        _ = badFlow.prepare()
        let refused = await badFlow.download { _, _ in }
        let ok = asked == .askDownload(bytes: Int64(data.count) + 123_456)
            && question == .askDownload(bytes: Int64(data.count)) && done == .ready(adoptedFrom: nil)
            && local.isInstalled && local.python.path == r.support.appendingPathComponent("mlx-runtime/\(manifest.version)/bin/python3").path
            && fm.isExecutableFile(atPath: local.python.path) && !fm.fileExists(atPath: old.path) && fm.fileExists(atPath: archive.path)
            && refused == .failed(PiSetupProblem(.downloadDamaged)) && !damaged.isInstalled
        if !ok { print("   ", asked, question, done, local.isInstalled, refused) }
        return ok
    }

    await checkAsync("Setup: error as one sentence without a path, technical part in details; \"Try again\" resumes") {
        let home = fakeHome("flow-error"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let runtime = installedRuntime(r)
        // models.json with a comment (Pi allows that; Pippa does not modify such a file).
        try fm.createDirectory(at: r.agentDirectory, withIntermediateDirectories: true)
        write("// meine Notiz\n{}\n", r.modelsJSON)
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: runtime,
                               download: stubDownload(data, fail: URLError(.networkConnectionLost)))
        let failed = flow.prepare()
        write("{}\n", r.modelsJSON)   // the person cleans up, then "Try again"
        let question = flow.prepare()
        let dropped = await flow.download { _, _ in }
        let retry = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: runtime, download: stubDownload(data))
        let done = await retry.download { _, _ in }
        guard case .failed(let problem) = failed, case .failed(let offline) = dropped else { print("   ", failed, dropped); return false }
        let offlineKind = { if case .downloadFailed = offline.failure { return true }; return false }()
        let ok = !problem.message.contains("/") && problem.message.range(of: #"\bPi\b"#, options: .regularExpression) == nil
            && problem.details.contains(r.modelsJSON.path) && offline.details.contains("NSURLErrorDomain")
            && problem.canRetry && question == .askDownload(bytes: Int64(data.count))
            && offlineKind && offline.canRetry && !offline.message.contains("NSURL") && done == .ready(adoptedFrom: nil)
        if !ok { print("   ", problem, question, offline, done) }
        return ok
    }

    check("Setup: the download never takes longer with fast internet than the question says, for both models") {
        // The big model has 31 GB: 41 minutes at 100 Mbit/s.
        let models = ModelCatalog.bundled().models.compactMap { $0.pinned?.files.reduce(0) { $0 + $1.size } }.map { ModelDownloadSize.durationText($0) }
        let minutes = { (minutes: Double) in ModelDownloadSize.durationText(Int64(minutes * 60 * 100e6 / 8)) }
        return minutes(7.2) == L("about %lld minutes with fast internet", table: "Core", 10) && minutes(10) == minutes(7.2)
            && minutes(41.7) == L("about %lld minutes with fast internet", table: "Core", 45) && minutes(46) == L("about an hour with fast internet", table: "Core")
            && minutes(61) == L("about %lld hours with fast internet", table: "Core", 2) && minutes(3) == L("a few minutes with fast internet", table: "Core")
            && models.contains(minutes(10)) && models.contains(minutes(45))
    }

    check("Setup: \"Picked to fit your Mac\" names chip and memory in plain words") {
        let named = MacHardware.summary(chip: "Apple M2 Pro", physicalMemory: 17_179_869_184)
        let unnamed = MacHardware.summary(chip: nil, physicalMemory: 8_589_934_592)
        let live = MacHardware.chipName()
        // Separate parts keep the type checker fast (a closure inside one long chain can time out).
        let memoryOK = MacHardware.memoryGB(physicalMemory: 17_179_869_184) == 16 && MacHardware.memoryGB(physicalMemory: 25_769_803_776) == 24
        let brandOK = MacHardware.chipName(brand: " Apple M1 (Virtual)\u{0}\n") == "Apple M1 (Virtual)" && MacHardware.chipName(brand: " ") == nil
        let textOK = named.contains("Apple M2 Pro") && named.contains("16") && unnamed.contains("8") && !unnamed.contains("·")
        let liveOK: Bool = live.map { !$0.isEmpty } ?? true
        let ok = memoryOK && brandOK && textOK && liveOK
        if !ok { print("   ", named, unnamed, live ?? "-") }
        return ok
    }

    check("Setup: free space is checked before the download, by the downloader's rule") {
        let home = fakeHome("flow-space"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: installedRuntime(r),
                               download: stubDownload(data))
        _ = flow.prepare()
        guard let available = ModelDownloader.availableSpace(at: modelsFolder(r)), available > 0 else { print("    no free-space value"); return false }
        // Everything that is free can never fit (2 GB to spare); nothing to load never asks; a small download fits
        // wherever more than the buffer is free (not asserted on an almost full disk).
        let short = flow.spaceShortfall(remaining: available)
        let ok = short != nil && flow.spaceShortfall(remaining: 0) == nil
            && (available < ModelDownloader.spaceBuffer + 1_000_000_000 || flow.spaceShortfall(remaining: 1_000_000) == nil)
        if !ok { print("   ", available, short ?? -1) }
        return ok
    }

    check("Setup: too little room ends in an error with the shortfall instead of the question; Try Again checks anew") {
        let home = fakeHome("flow-room"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let size = Int64(data.count)
        let free = Recorder<Int64>()   // the last value added is the free space "now"
        free.add(size + ModelDownloader.spaceBuffer - 1_234)
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: installedRuntime(r),
                               download: stubDownload(data), freeSpace: { _ in free.all.last })
        let tight = flow.prepare()
        free.add(size + ModelDownloader.spaceBuffer)
        let enough = flow.prepare()
        // A started download counts only with its rest: 400 000 bytes are there, so 400 000 less room is needed.
        let part = modelFolder(r, model).appendingPathComponent("model.safetensors.part")
        try data.prefix(400_000).write(to: part)
        free.add(size - 400_000 + ModelDownloader.spaceBuffer - 1)
        let resumed = flow.prepare()
        free.add(size - 400_000 + ModelDownloader.spaceBuffer)
        let resumedFits = flow.prepare()
        let ok: Bool
        if case .failed(let problem) = tight, case .notEnoughSpace(let bytes)? = problem.failure {
            ok = bytes == 1_234 && problem.message == PiInstaller.message(.notEnoughSpace(bytes: 1_234))
                && enough == .askDownload(bytes: size)
                && { if case .failed(let p) = resumed, case .notEnoughSpace(let b)? = p.failure { return b == 1 } else { return false } }()
                && resumedFits == .askDownload(bytes: size - 400_000)
        } else { ok = false }
        if !ok { print("   ", tight, enough, resumed, resumedFits) }
        return ok
    }

    check("Setup: a missing runtime needs room to unpack, not only for its archive; the question still names the download") {
        let home = fakeHome("flow-room-runtime"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        // The model is in place (size and verified mark); only the runtime is missing.
        guard let file = model.pinned?.files.first else { return false }
        let folder = modelFolder(r, model)
        try fm.createDirectory(at: folder, withIntermediateDirectories: true)
        try data.write(to: folder.appendingPathComponent(file.path))
        try file.sha256.write(to: folder.appendingPathComponent(file.path + ".ok"), atomically: true, encoding: .utf8)
        let size: Int64 = 123_456
        let runtime = MLXRuntime(support: r.support, environment: [:], manifest: fakeRuntimeManifest(size: size, sha256: String(repeating: "0", count: 64)))!
        let free = Recorder<Int64>()
        free.add(size + ModelDownloader.spaceBuffer)   // room for the archive alone
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: runtime,
                               download: stubDownload(data), freeSpace: { _ in free.all.last })
        let tight = flow.prepare()
        free.add(runtime.installBytes + ModelDownloader.spaceBuffer)
        let enough = flow.prepare()
        let ok: Bool
        if case .failed(let problem) = tight, case .notEnoughSpace(let bytes)? = problem.failure {
            ok = bytes == runtime.installBytes - size && enough == .askDownload(bytes: size)
        } else { ok = false }
        if !ok { print("   ", tight, enough) }
        return ok
    }

    check("Setup: an interrupted download asks only for what is still missing; a complete .part is not \"ready\"") {
        let home = fakeHome("flow-partial"); defer { discard(home) }
        let payload = try fakePayload(in: home.appendingPathComponent("src"))
        let r = roots(home, payload)
        let (model, data) = dummyModel()
        let flow = PiSetupFlow(roots: r, model: model, contextWindow: 4096, searchRoots: [], port: 18_471, runtime: installedRuntime(r),
                               download: stubDownload(data))
        let full = flow.prepare()
        let part = modelFolder(r, model).appendingPathComponent("model.safetensors.part")
        try data.prefix(400_000).write(to: part)
        let partial = flow.prepare()
        try data.write(to: part)
        let complete = flow.prepare()
        let ok = full == .askDownload(bytes: Int64(data.count)) && partial == .askDownload(bytes: Int64(data.count - 400_000))
            && complete == .askDownload(bytes: 0)
        if !ok { print("   ", full, partial, complete) }
        return ok
    }

    check("Setup: download consent is kept across restarts, leaves other settings alone, and can be cleared") {
        let base = dir("download-consent")
        try PippaSettings(serverPort: 18_471, piInlineShortText: false).save(to: base)
        try PippaSettings.saveDownloadConsent("ornith-1.5-9b-mlx-4bit", to: base)
        let kept = PippaSettings.load(from: base)
        try PippaSettings.saveDownloadConsent(nil, to: base)
        let cleared = PippaSettings.load(from: base)
        // An older settings.json (llama.cpp days) keeps its port; keys that are gone are ignored.
        write(#"{"llamaPort":18471,"modelPreference":"thorough"}"#, base.appendingPathComponent("settings.json"))
        let older = PippaSettings.load(from: base)
        let ok = kept.downloadConsent == "ornith-1.5-9b-mlx-4bit" && kept.serverPort == 18_471 && kept.piInlineShortText == false
            && cleared.downloadConsent == nil && cleared.serverPort == 18_471 && cleared.piInlineShortText == false
            && older.serverPort == 18_471 && older.downloadConsent == nil
        if !ok { print("   ", kept, cleared, older) }
        return ok
    }
}

// Pi switch with a Pippa update (docs/updating-pi.md "Existing installs"): new pin next to the old one, the
// terminal Pi only follows in the layout Pippa created, self-test with rollback, cleanup only of Pippa's
// own releases, a newer version chosen by the person stays.
private func upgradePayload(_ home: URL, _ version: String, node: String? = nil) throws -> PiPayload {
    let payload = try fakePayload(in: home.appendingPathComponent("src-\(version)"), version: version)
    if let node {
        write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo \(node); exit 0; fi\n"
              + "if [ \"$2\" = --version ]; then cat \"$(dirname \"$(readlink -f \"$1\")\")/fake-version\"; exit 0; fi\nexit 3\n", payload.node)
    }
    return payload
}

private func currentVersion(_ r: PiInstallRoots) -> String? {
    (try? String(contentsOf: r.managedRoot.appendingPathComponent("current-version"), encoding: .utf8))?.trimmingCharacters(in: .whitespacesAndNewlines)
}

func runPiUpgradeChecks() {
    check("Pi switch: new Pippa (pin 1.1.0) brings the terminal Pi along, old release stays, Node alongside; then 1.2.0 removes 1.0.4") {
        let home = fakeHome("upgrade"); defer { discard(home) }
        let first = roots(home, try upgradePayload(home, "1.0.4"))
        guard PiInstaller(roots: first).installPi().isDone else { return false }
        let second = roots(home, try upgradePayload(home, "1.1.0", node: "v22.99.0"))
        let installer = PiInstaller(roots: second)
        let pi = installer.installPi()
        let viaTerminal = shell(second.entrypoint.path, ["--version"], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
        let spec = installer.launchSpec(modelID: "dummy-1b")
        let nodeLink = try? fm.destinationOfSymbolicLink(atPath: second.piNode.appendingPathComponent("current").path)
        let ok1 = pi.outcome == .piInstalled(layout: .official, release: second.release(.official), reused: false)
            && currentVersion(second) == "1.1.0" && viaTerminal == "1.1.0"
            && fm.fileExists(atPath: first.release(.official).path) && installer.state.previousPin == "1.0.4"
            && spec?.launcherArguments == [PiPayload.cliEntry(release: second.release(.official)).path]
            && nodeLink == "v22.99.0" && fm.fileExists(atPath: second.piNode.appendingPathComponent("v22.23.3/bin/node").path)
        let third = roots(home, try upgradePayload(home, "1.2.0"))
        let next = PiInstaller(roots: third)
        let pi3 = next.installPi()
        let ok2 = pi3.isDone && currentVersion(third) == "1.2.0"
            && !fm.fileExists(atPath: first.release(.official).path) && !next.state.didCreate(first.release(.official))
            && fm.fileExists(atPath: second.release(.official).path) && fm.fileExists(atPath: third.release(.official).path)
        if !(ok1 && ok2) { print("   ", pi.outcome, currentVersion(second) ?? "-", viaTerminal ?? "-", nodeLink ?? "-", pi3.outcome) }
        return ok1 && ok2
    }

    check("Pi switch: a release Pippa installed stays Pippa's after the state loses it, so cleanup still removes it (#139)") {
        let home = fakeHome("upgrade-lost-record"); defer { discard(home) }
        let first = roots(home, try upgradePayload(home, "1.0.4"))
        guard PiInstaller(roots: first).installPi().isDone else { return false }
        let marker = first.release(.official).appendingPathComponent(PiInstaller.managedReleaseMarker)
        let marked = fm.fileExists(atPath: marker.path)
        let second = roots(home, try upgradePayload(home, "1.1.0"))
        guard PiInstaller(roots: second).installPi().isDone else { return false }
        // The person's own `pi update` release: no marker, no record -- it must survive every cleanup.
        let foreign = second.managedRoot.appendingPathComponent("releases/1.3.0", isDirectory: true)
        try fm.copyItem(at: try upgradePayload(home, "1.3.0").release, to: foreign)
        // What the report describes: the state no longer lists the release Pippa installed, everything else valid.
        var lost = PiInstallState.load(from: second.stateFile)
        lost.created.removeAll { $0 == first.release(.official).standardizedFileURL.path }
        try lost.save(to: second.stateFile)
        guard !PiInstaller(roots: second).state.didCreate(first.release(.official)) else { return false }
        let third = roots(home, try upgradePayload(home, "1.2.0"))
        let pi3 = PiInstaller(roots: third).installPi()
        let ok = marked && pi3.isDone
            && !fm.fileExists(atPath: first.release(.official).path)   // pruned by its marker, not by the lost record
            && fm.fileExists(atPath: second.release(.official).path)   // previous pin, kept as before
            && fm.fileExists(atPath: third.release(.official).path)    // the pin
            && fm.fileExists(atPath: foreign.path)                     // the person's release, untouched
        if !ok { print("   ", marked, pi3.outcome, fm.fileExists(atPath: first.release(.official).path),
                       fm.fileExists(atPath: foreign.path)) }
        return ok
    }

    check("Pi switch: a release Pippa recorded before the marker existed gains it while kept as the previous pin (#139)") {
        let home = fakeHome("upgrade-backfill-marker"); defer { discard(home) }
        let first = roots(home, try upgradePayload(home, "1.0.4"))
        guard PiInstaller(roots: first).installPi().isDone else { return false }
        // An install from before the marker: recorded in the state, nothing inside the release.
        let marker = first.release(.official).appendingPathComponent(PiInstaller.managedReleaseMarker)
        try fm.removeItem(at: marker)
        let second = roots(home, try upgradePayload(home, "1.1.0"))
        guard PiInstaller(roots: second).installPi().isDone else { return false }
        let ok = fm.fileExists(atPath: first.release(.official).path) && fm.fileExists(atPath: marker.path)
            && fm.fileExists(atPath: second.release(.official).appendingPathComponent(PiInstaller.managedReleaseMarker).path)
        if !ok { print("   ", fm.fileExists(atPath: first.release(.official).path), fm.fileExists(atPath: marker.path)) }
        return ok
    }

    check("Pi switch: if the person moved to a newer version themselves (pi update), it stays; Pippa uses its pin alongside") {
        let home = fakeHome("upgrade-newer"); defer { discard(home) }
        let first = roots(home, try upgradePayload(home, "1.0.4"))
        guard PiInstaller(roots: first).installPi().isDone else { return false }
        let theirs = first.managedRoot.appendingPathComponent("releases/1.3.0", isDirectory: true)
        try fm.copyItem(at: try upgradePayload(home, "1.3.0").release, to: theirs)
        write("1.3.0\n", first.managedRoot.appendingPathComponent("current-version"))   // like Pi's activateManagedRelease
        let second = roots(home, try upgradePayload(home, "1.1.0"))
        let installer = PiInstaller(roots: second)
        let pi = installer.installPi()
        let viaTerminal = shell(second.entrypoint.path, ["--version"], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
        let viaSpec = installer.launchSpec(modelID: "dummy-1b").flatMap { shell($0.executable.path, $0.launcherArguments + ["--version"], environment: $0.environment) }
        return pi.isDone && currentVersion(second) == "1.3.0" && viaTerminal == "1.3.0" && viaSpec == "1.1.0"
            && fm.fileExists(atPath: theirs.path) && !installer.state.didCreate(theirs)
    }

    check("Pi switch: if the self-test via the launcher fails, the old version applies again; Pippa's own start still works") {
        let home = fakeHome("upgrade-rollback"); defer { discard(home) }
        let first = roots(home, try upgradePayload(home, "1.0.4"))
        guard PiInstaller(roots: first).installPi().isDone else { return false }
        // The terminal's Node cannot start the new version (e.g. too old): `node <cli> --version` fails.
        let terminalNode = first.piNode.appendingPathComponent("v22.23.3/bin/node")
        write("#!/bin/sh\nif [ \"$1\" = --version ]; then echo v22.23.3; exit 0; fi\n"
              + "case \"$1\" in *1.1.0*) exit 1;; esac\ncat \"$(dirname \"$(readlink -f \"$1\")\")/fake-version\"\n", terminalNode)
        let second = roots(home, try upgradePayload(home, "1.1.0"))
        let installer = PiInstaller(roots: second)
        let pi = installer.installPi()
        let viaTerminal = shell(second.entrypoint.path, ["--version"], environment: ["HOME": home.path, "PATH": "/usr/bin:/bin"])
        let viaSpec = installer.launchSpec(modelID: "dummy-1b").flatMap { shell($0.executable.path, $0.launcherArguments + ["--version"], environment: $0.environment) }
        let leftovers = (try? fm.contentsOfDirectory(atPath: second.managedRoot.path))?.filter { $0.hasPrefix("current-version.") } ?? []
        return pi.isDone && currentVersion(second) == "1.0.4" && viaTerminal == "1.0.4" && viaSpec == "1.1.0" && leftovers.isEmpty
    }

    check("Pi switch: the person's managed Pi (not Pippa's): current-version stays, only Pippa's old release is cleaned up") {
        let home = fakeHome("upgrade-theirs"); defer { discard(home) }
        let payload104 = try upgradePayload(home, "1.0.4")
        let first = roots(home, payload104)
        try fm.createDirectory(at: first.managedRoot.appendingPathComponent("releases"), withIntermediateDirectories: true)
        write("{\"kind\": \"pi-managed-install\", \"schemaVersion\": 1, \"layout\": \"releases-v1\"}", first.managedRoot.appendingPathComponent("managed-install.json"))
        write("1.0.3\n", first.managedRoot.appendingPathComponent("current-version"))
        let userRelease = first.managedRoot.appendingPathComponent("releases/1.0.3", isDirectory: true)
        try fm.copyItem(at: try upgradePayload(home, "1.0.3").release, to: userRelease)
        guard PiInstaller(roots: first).installPi().isDone else { return false }
        let second = roots(home, try upgradePayload(home, "1.1.0"))
        let installer = PiInstaller(roots: second)
        let pi = installer.installPi()
        let third = roots(home, try upgradePayload(home, "1.2.0"))
        let pi3 = PiInstaller(roots: third).installPi()
        return pi.outcome == .piInstalled(layout: .addedRelease, release: second.release(.addedRelease), reused: false) && pi3.isDone
            && currentVersion(third) == "1.0.3" && fm.fileExists(atPath: userRelease.path)
            && !fm.fileExists(atPath: first.release(.addedRelease).path)      // Pippa's 1.0.4: neither pin nor previous pin
            && fm.fileExists(atPath: second.release(.addedRelease).path) && fm.fileExists(atPath: third.release(.addedRelease).path)
            && !fm.fileExists(atPath: third.launcher.path)
    }

    check("Pi switch: if `pi update` removed Pippa's release (Pi ≥ 1.1.0 keeps only two), the next start recreates it") {
        let home = fakeHome("upgrade-pruned"); defer { discard(home) }
        let r = roots(home, try upgradePayload(home, "1.1.0"))
        guard PiInstaller(roots: r).installPi().isDone else { return false }
        try fm.removeItem(at: r.release(.official))
        let installer = PiInstaller(roots: r)
        let before = installer.launchSpec(modelID: "dummy-1b")
        let pi = installer.installPi()
        return before == nil && pi.outcome == .piInstalled(layout: .official, release: r.release(.official), reused: false)
            && installer.launchSpec(modelID: "dummy-1b") != nil
    }
}
