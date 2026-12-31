import Foundation
import PiRPC

// The stand-in records protocol commands, proving failure does not send an unknown slash command to a model.
func handleReadinessFixture(_ request: [String: Any]) -> Bool {
    guard let mode = ProcessInfo.processInfo.environment["PIPPA_TEST_NATIVE_READINESS"] else { return false }
    if let path = ProcessInfo.processInfo.environment["PIPPA_TEST_NATIVE_LOG"],
       let handle = FileHandle(forWritingAtPath: path), let data = try? JSONSerialization.data(withJSONObject: request) {
        _ = try? handle.seekToEnd(); try? handle.write(contentsOf: data + Data([10])); try? handle.close()
    }
    let command = request["type"] as? String ?? ""
    let id = request["id"] as? String ?? ""
    func response(_ data: [String: Any]) {
        emit(["type": "response", "id": id, "command": command, "success": true, "data": data])
    }
    if command == "get_commands" {
        if mode == "hang-command" { return true }
        response(["commands": mode == "missing-command" ? [] : [["name": PiNativeReadiness.command,
                                                                 "source": mode == "wrong-source" ? "prompt" : "extension"]]])
        return true
    }
    if command == "abort", mode == "hang-abort" { return true }
    if command == "prompt", mode == "hang-abort" {
        emit(["type": "response", "id": id, "command": command, "success": true, "data": ["disposition": "started"]])
        emit(["type": "message_update", "assistantMessageEvent": ["type": "text_delta", "delta": "Hanging"]])
        return true
    }
    guard command == "prompt", let message = request["message"] as? String,
          String(message.split(separator: " ").first?.dropFirst() ?? "") == PiNativeReadiness.command else { return false }
    if mode == "hang-prompt" { return true }
    let nonce = String(message.split(separator: " ").last ?? "")
    var receipt: [String: Any] = ["v": 1, "nonce": nonce, "status": "ready",
                                  "tools": PiNativeReadiness.tools, "registeredTools": PiNativeReadiness.tools]
    if mode == "missing-registered" { receipt.removeValue(forKey: "registeredTools") }
    if mode == "wrong-nonce" { receipt["nonce"] = UUID().uuidString }
    if mode == "partial" { receipt["tools"] = Array(PiNativeReadiness.tools.dropFirst()) }
    if mode == "missing-file-preparation" {
        receipt["registeredTools"] = PiNativeReadiness.tools.filter { $0 != "mcp__pippa__prepare_files" }
    }
    if mode == "missing-browser" { receipt["registeredTools"] = PiNativeReadiness.tools.filter { $0 != "mcp__pippa__browse" } }
    if mode == "wrong-registration" { receipt["status"] = "registrationMismatch" }
    if mode == "malformed" { receipt["v"] = true }
    if mode != "missing-receipt" {
        emit(["type": "entry_appended", "entry": ["type": "custom", "customType": PiNativeReadiness.command, "data": receipt]])
    }
    response(["disposition": "handled"])
    return true
}

@MainActor func runNativeReadinessChecks(executable: URL, temporary: URL) async throws {
    let paths = PippaPiLaunch.Paths(extensionsDirectory: temporary, webExtension: nil, sessionDirectory: temporary)
    let launcher = PippaPiLaunch.Launcher(executable: executable)
    let noMCP = PippaPiLaunch.configuration(launcher: launcher, workingDirectory: temporary, paths: paths,
                                          sessionID: nil, language: "en")
    var withMCP = noMCP
    let endpoint = PippaPiLaunch.MCPEndpoint(url: URL(string: "http://127.0.0.1:1234/mcp")!, token: String(repeating: "a", count: 64))
    let extensionFile = temporary.appendingPathComponent("pippa-mcp.ts")
    PippaPiLaunch.addMCP(endpoint, extension: extensionFile, to: &withMCP)
    PippaPiLaunch.addMCP(endpoint, extension: extensionFile, to: &withMCP)
    check("MCP launches attach the scoped connector without enabling user extensions or global MCP configuration",
          noMCP.arguments.contains("--no-extensions") && !noMCP.arguments.contains("builtin:mcp")
          && withMCP.arguments == noMCP.arguments && !noMCP.extensions.contains(extensionFile)
          && withMCP.extensions.filter { $0 == extensionFile }.count == 1
          && withMCP.environment["PI_CODING_AGENT_DIR"] == nil)

    func make(_ mode: String) -> (PiRPCClient, URL) {
        let log = temporary.appendingPathComponent(UUID().uuidString + ".jsonl")
        FileManager.default.createFile(atPath: log.path, contents: nil)
        return (PiRPCClient(configuration: .init(executable: executable, workingDirectory: temporary,
            environment: ["PIPPA_TEST_NATIVE_READINESS": mode, "PIPPA_TEST_NATIVE_LOG": log.path])), log)
    }
    for (mode, expected) in [
        ("missing-command", PiNativeReadiness.Failure.commandMissing), ("wrong-source", .commandMissing),
        ("missing-registered", .invalidReceipt),
        ("missing-file-preparation", .invalidReceipt), ("missing-browser", .invalidReceipt),
        ("wrong-nonce", .invalidReceipt), ("partial", .invalidReceipt), ("missing-receipt", .invalidReceipt),
        ("malformed", .invalidReceipt), ("wrong-registration", .registrationMismatch),
        ("hang-command", .timedOut), ("hang-prompt", .timedOut)
    ] {
        let (client, log) = make(mode)
        try await client.start()
        var found: PiNativeReadiness.Failure?
        do { try await client.verifyNativeTools(timeout: .milliseconds(300)) }
        catch { found = error as? PiNativeReadiness.Failure }
        check("Native readiness rejects \(mode) without admitting user work", found == expected)
        if mode == "missing-command" || mode == "wrong-source" {
            check("Unknown or non-extension readiness command is never prompted (\(mode))",
                  !(try String(contentsOf: log, encoding: .utf8)).contains("\"type\":\"prompt\""))
        }
        await client.shutdown()
    }
    for cancelTask in [true, false] {
        let (client, _) = make("hang-prompt")
        try await client.start()
        let task = Task { try await client.verifyNativeTools(timeout: .seconds(5)) }
        try await Task.sleep(for: .milliseconds(80))
        if cancelTask { task.cancel() } else { await client.cancelNativeReadiness() }
        var stopped = false
        do { try await task.value }
        catch { stopped = error is CancellationError || error as? PiNativeReadiness.Failure == .cancelled }
        check("Native readiness releases pending commands on \(cancelTask ? "task cancellation" : "Stop")", stopped)
        await client.shutdown()
    }
    check("Native file preparation is required for registration and Pi may call every Pippa MCP tool",
          PiNativeReadiness.tools.contains("mcp__pippa__prepare_files") && PippaPiLaunch.tools.contains("mcp__pippa__*"))
    check("Pippa's browser tool is required for registration, exactly once, among twenty-one native tools",
          PiNativeReadiness.tools.filter { $0 == "mcp__pippa__browse" }.count == 1 && PiNativeReadiness.tools.count == 21)
    check("Pippa 1.1 tools (notes, contacts, compute, calendar/reminder updates) are registered and classified",
          ["notes_read", "contacts_search", "compute", "calendar_update", "reminder_update"].allSatisfy { PiNativeReadiness.tools.contains("mcp__pippa__" + $0) }
          && PiTurnReceipt.pippaWriters.contains("calendar_update") && PiTurnReceipt.pippaWriters.contains("reminder_update")
          && !PiTurnReceipt.pippaWriters.contains("notes_read") && !PiTurnReceipt.pippaWriters.contains("contacts_search") && !PiTurnReceipt.pippaWriters.contains("compute"))
    check("Sending a saved draft is required for registration and is a native change with a receipt",
          PiNativeReadiness.tools.filter { $0 == "mcp__pippa__mail_send" }.count == 1 && PiTurnReceipt.pippaWriters.contains("mail_send"))
    check("Mail folders and mail moves are required for registration, and a mail move is a native write with a receipt",
          PiNativeReadiness.tools.contains("mcp__pippa__mail_folders") && PiNativeReadiness.tools.contains("mcp__pippa__mail_move")
          && PiTurnReceipt.pippaWriters.contains("mail_move") && !PiTurnReceipt.pippaWriters.contains("mail_folders"))
    let on = PippaPiLaunch.Capabilities(apps: true)
    let appLaunch = PippaPiLaunch.configuration(launcher: launcher, workingDirectory: temporary, paths: paths, sessionID: nil, language: "en", capabilities: on)
    var inherited = launcher
    inherited.environment[PippaPiLaunch.appUseVariable] = "1"
    var running = on
    running.task = .changes
    let restricted: [PippaPiLaunch.Capabilities] = [.all, .init(online: .init(mcpTools: ["calendar_add"]), apps: true), running]
    check("app_use is required exactly while the person's switch is on, and never for a restricted online AI or a task",
          PippaPiLaunch.nativeTools(on) == PiNativeReadiness.tools + ["mcp__pippa__app_use"] && appLaunch.environment[PippaPiLaunch.appUseVariable] == "1"
          && on.key == "web=1,memory=1,apps=1" && !PiNativeReadiness.tools.contains(PiNativeReadiness.appTool)
          && restricted.allSatisfy { capabilities in
              !PippaPiLaunch.nativeTools(capabilities).contains(PiNativeReadiness.appTool) && !capabilities.key.contains("apps")
                  && PippaPiLaunch.configuration(launcher: inherited, workingDirectory: temporary, paths: paths, sessionID: nil, language: "en",
                                                 capabilities: capabilities).environment[PippaPiLaunch.appUseVariable] == nil
          })
    var browsing = running, chatting = on, barredOnline = PippaPiLaunch.Capabilities(online: .init(mcpTools: ["calendar_add"]))
    browsing.taskBrowses = true; chatting.taskBrowses = true; barredOnline.task = .changes; barredOnline.taskBrowses = true
    func browser(_ capabilities: PippaPiLaunch.Capabilities) -> Bool {
        PippaPiLaunch.configuration(launcher: launcher, workingDirectory: temporary, paths: paths, sessionID: nil, language: "en", capabilities: capabilities).environment[PippaPiLaunch.taskBrowserVariable] == "1"
    }
    check("A task's run has the browser only where the app says so, and never with a restricted online AI",
          PippaPiLaunch.nativeTools(browsing).contains(PiNativeReadiness.screenTool) && browser(browsing) && browsing.key != running.key
          && !PippaPiLaunch.nativeTools(running).contains(PiNativeReadiness.screenTool) && !browser(running) && !browser(chatting)
          && !PippaPiLaunch.nativeTools(barredOnline).contains(PiNativeReadiness.screenTool) && !browser(barredOnline))
    var chats = PippaPiLaunch.Capabilities()
    chats.whatsApp = true
    inherited.environment[PippaPiLaunch.whatsAppVariable] = "1"
    var barred: [PippaPiLaunch.Capabilities] = [.init(online: .init(mcpTools: ["calendar_add"]))]
    for i in barred.indices { barred[i].whatsApp = true }
    barred.append(.all)
    check("whatsapp_search is required exactly while WhatsApp is on for the AI on this Mac, and never for a restricted online AI",
          PippaPiLaunch.nativeTools(chats) == PiNativeReadiness.tools + ["mcp__pippa__whatsapp_search"]
          && PippaPiLaunch.configuration(launcher: launcher, workingDirectory: temporary, paths: paths, sessionID: nil, language: "en", capabilities: chats).environment[PippaPiLaunch.whatsAppVariable] == "1"
          && chats.key.contains("whatsapp=1") && barred.allSatisfy { capabilities in
              !PippaPiLaunch.nativeTools(capabilities).contains(PiNativeReadiness.whatsAppTool) && !capabilities.key.contains("whatsapp")
                  && PippaPiLaunch.configuration(launcher: inherited, workingDirectory: temporary, paths: paths, sessionID: nil, language: "en",
                                                 capabilities: capabilities).environment[PippaPiLaunch.whatsAppVariable] == nil
          })
    check("A step in another app is a native change: done, refused, paused by the person or unclear",
          PiTurnReceipt.pippaWriters.contains("app_use")
          && [("{\"done\":true,\"dispatched\":true,\"data\":{}}", PiActionRecord.Outcome.done), ("{\"done\":false,\"dispatched\":false,\"status\":\"paused\"}", .blocked),
              ("{\"done\":false,\"dispatched\":false,\"status\":\"stale_ref\"}", .blocked), ("{\"done\":false,\"dispatched\":true,\"status\":\"unclear\"}", .unclear)]
              .allSatisfy { text, outcome in
                  PiTurnReceipt.classify(tool: PiNativeReadiness.appTool, isError: false, result: ["content": [["type": "text", "text": text]]]) == outcome
              })
    let (fresh, _) = make("ready")
    try await fresh.start()
    try await fresh.verifyNativeTools(timeout: .seconds(1))
    var settled = false
    for try await event in try await fresh.prompt("First real user request") {
        if event == .settled(aborted: false) { settled = true }
    }
    check("A fresh process proves native readiness and accepts the user request after earlier failures", settled)
    await fresh.shutdown()
}
