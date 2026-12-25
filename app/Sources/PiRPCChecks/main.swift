import Foundation
import PiRPC

// The check executable also serves as a deterministic Pi stand-in. This exercises the actual process, JSONL,
// command correlation, and event-stream path without loading a model or reading the person's Pi configuration.
if CommandLine.arguments.contains("--version") {
    print("1.6.0")
    exit(0)
}

func emit(_ record: [String: Any]) {
    var data = try! JSONSerialization.data(withJSONObject: record)
    data.append(10)
    try! FileHandle.standardOutput.write(contentsOf: data)
}

func assistant(_ text: String, stop: String) {
    emit(["type": "message_update", "assistantMessageEvent": ["type": "text_delta", "delta": text]])
    emit(["type": "message_end", "message": ["role": "assistant", "content": [["type": "text", "text": text]], "stopReason": stop]])
}

if CommandLine.arguments.contains("--mode") {
    var promptCount = 0
    var abortRetryCount = 0
    var queuedSteering: [String] = []
    var holdSteerUntilAbort = false
    while let line = readLine(), let data = line.data(using: .utf8),
          let request = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
        let id = request["id"] as? String ?? ""
        let command = request["type"] as? String ?? ""
        if handleReadinessFixture(request) { continue }
        func response(_ disposition: String? = nil) {
            var record: [String: Any] = ["type": "response", "id": id, "command": command, "success": true]
            if let disposition { record["data"] = ["disposition": disposition] }
            emit(record)
        }
        switch command {
        case "prompt":
            promptCount += 1
            switch request["message"] as? String {
            case "folder-permission-protocol":
                response("started")
                emit(["type": "tool_execution_start", "toolCallId": "denied-folder", "toolName": "list_folder", "args": ["path": "/Users/fixture/Documents/Private"]])
                emit(["type": "tool_execution_end", "toolCallId": "denied-folder", "toolName": "list_folder", "isError": true,
                      "result": ["content": [["type": "text", "text": String(repeating: "x", count: 30_000)]],
                                 "details": ["pippaFileAccess": ["schema": 1, "code": "EPERM", "path": "/Users/fixture/Documents/Private"]]]])
                emit(["type": "agent_settled", "aborted": false])
            case "digest-protocol":
                response("started")
                // `read` on a long document (runtime/pippa-tools/digest.ts): one update per part, notes in the details.
                let call = "long-read", path = "/Users/fixture/Documents/Thesis.docx"
                emit(["type": "tool_execution_start", "toolCallId": call, "toolName": "read", "args": ["path": path]])
                for (part, phase) in [(1, "notes"), (2, "notes"), (3, "notes"), (1, "merge")] {
                    emit(["type": "tool_execution_update", "toolCallId": call, "toolName": "read", "args": ["path": path],
                          "partialResult": ["content": [["type": "text", "text": "Part \(part) of 3"]],
                                            "details": ["pippaProgress": ["part": part, "of": phase == "merge" ? 1 : 3, "phase": phase]]]])
                }
                // Another tool's partial output is no progress.
                emit(["type": "tool_execution_update", "toolCallId": call, "toolName": "bash", "args": [:],
                      "partialResult": ["content": [["type": "text", "text": "partial output"]], "details": [:]]])
                emit(["type": "tool_execution_end", "toolCallId": call, "toolName": "read", "isError": false,
                      "result": ["content": [["type": "text", "text": "[Notes on Thesis.docx: lines 1-1931 …]"]],
                                 "details": ["pippaDocument": ["path": path, "via": "textutil"],
                                             "pippaDigest": ["notes": "/Users/fixture/Library/Application Support/Pippa/digests/Thesis.docx.0123456789.md",
                                                             "lines": 1931, "parts": 3, "gaps": [], "cached": false]]]])
                emit(["type": "agent_settled", "aborted": false])
            case "outcome-protocol":
                response("started")
                for (id, fields) in [
                    ("missing", ["isError": false]),
                    ("numeric", ["isError": 0, "result": ["content": [["type": "text", "text": "Done"]]]]),
                    ("empty", ["isError": false, "result": ["content": []]]),
                    ("native", ["isError": false, "result": ["content": [["type": "text", "text": "{\"padding\":\"" + String(repeating: "x", count: 800) + "\",\"done\":false,\"state\":\"unclear\"}"]]]])
                ] as [(String, [String: Any])] {
                    let tool = id == "native" ? "mcp__pippa__mail_draft" : "write"
                    emit(["type": "tool_execution_start", "toolCallId": id, "toolName": tool, "args": [:]])
                    emit(["type": "tool_execution_end", "toolCallId": id, "toolName": tool].merging(fields) { _, new in new })
                }
                emit(["type": "agent_settled", "aborted": false])
            case "move-protocol":
                response("started")
                // move_files with `to: "trash"` (files.ts) is a trash line; any other destination is a move.
                let calls: [(id: String, args: [String: Any], text: String, details: [String: Any])] = [
                    ("trash", ["from": "/Users/fixture/Downloads/alt.pdf", "to": "trash"], "Moved alt.pdf to the Trash.",
                     ["from": "/Users/fixture/Downloads/alt.pdf", "trash": true, "to": "/Users/fixture/.Trash/alt.pdf"]),
                    ("move", ["from": "/Users/fixture/Downloads/neu.pdf", "to": "/Users/fixture/Documents/Steuer"], "Moved.",
                     ["from": "/Users/fixture/Downloads/neu.pdf", "to": "/Users/fixture/Documents/Steuer/neu.pdf"]),
                ]
                for call in calls {
                    emit(["type": "tool_execution_start", "toolCallId": call.id, "toolName": "move_files", "args": call.args])
                    emit(["type": "tool_execution_end", "toolCallId": call.id, "toolName": "move_files", "isError": false,
                          "result": ["content": [["type": "text", "text": call.text]], "details": call.details]])
                }
                emit(["type": "agent_settled", "aborted": false])
            case "script-protocol":
                response("started")
                // A codemode script (Pi 1.5.2): its calls carry `parentToolCallId` and the id `<parent>/<n>`; the
                // script then fails after them. Calls already made stay made.
                emit(["type": "tool_execution_start", "toolCallId": "script", "toolName": "codemode", "args": ["code": "…"]])
                for (n, tool, text) in [(1, "mcp__pippa__mail_search", "{\"mails\":[]}"), (2, "mcp__pippa__reminder_add", "{\"done\":true}")] {
                    emit(["type": "tool_execution_start", "toolCallId": "script/\(n)", "toolName": tool, "args": [:], "parentToolCallId": "script"])
                    emit(["type": "tool_execution_end", "toolCallId": "script/\(n)", "toolName": tool, "isError": false,
                          "result": ["content": [["type": "text", "text": text]]], "parentToolCallId": "script"])
                }
                // An empty or non-string parent is no parent.
                emit(["type": "tool_execution_start", "toolCallId": "odd", "toolName": "read", "args": [:], "parentToolCallId": ""])
                emit(["type": "tool_execution_end", "toolCallId": "odd", "toolName": "read", "isError": false,
                      "result": ["content": [["type": "text", "text": "x"]]], "parentToolCallId": 7])
                emit(["type": "tool_execution_end", "toolCallId": "script", "toolName": "codemode", "isError": true,
                      "result": ["content": [["type": "text", "text": "Script failed\nScript error: Error: fixture"]]]])
                emit(["type": "agent_settled", "aborted": false])
            case "permissions":
                response("started")
                // As runtime/pippa-tools and pippa-web ask, and what only looks like it.
                for (id, method, title) in [("a", "confirm", "pippa:answer\nMay Pippa change your files?"), ("b", "confirm", "pippa:conversation\nMay Pippa search the web?"),
                                            ("c", "confirm", "May Pippa go online?"), ("d", "confirm", "pippa:always\nMay Pippa go online?"), ("e", "select", "pippa:answer\nWhich one?")] {
                    emit(["type": "extension_ui_request", "id": id, "method": method, "title": title, "message": "pippa:conversation\nText"])
                }
                emit(["type": "agent_settled", "aborted": false])
            case "retry-recovered", "retry-exhausted", "retry-cut-off", "retry-over", "retry-over-without-room", "retry-wait":
                response("started")
                emitRetryFixture(request["message"] as? String ?? "")
            case "handled":
                response("handled")
            case "immediate":
                // Completion can beat command acknowledgement; clients must subscribe before writing.
                assistant("Already done", stop: "stop")
                emit(["type": "agent_settled", "aborted": false])
                response("started")
            case "continuation":
                response("started")
                assistant("First pass", stop: "toolUse")
                emit(["type": "agent_end", "messages": [], "willRetry": false])
                assistant("Queued follow-up", stop: "stop")
                emit(["type": "agent_end", "messages": [], "willRetry": false])
                emit(["type": "agent_settled", "aborted": false])
            case "steer-protocol":
                holdSteerUntilAbort = false
                response("started")
                // Pi's own user message of the run comes first; only a later one is the person's follow-up.
                emit(["type": "message_start", "message": ["role": "user", "content": [["type": "text", "text": "steer-protocol"]]]])
                assistant("Working", stop: "toolUse")
                emit(["type": "tool_execution_start", "toolCallId": "steer-tool", "toolName": "fixture", "args": [:]])
                // The run waits in its tool until the follow-up arrives (`steer` below).
            case "steer-stop-protocol":
                holdSteerUntilAbort = true
                response("started")
                emit(["type": "message_start", "message": ["role": "user", "content": [["type": "text", "text": "steer-stop-protocol"]]]])
                assistant("Working", stop: "toolUse")
                emit(["type": "tool_execution_start", "toolCallId": "steer-stop-tool", "toolName": "fixture", "args": [:]])
            case "after-steer-stop":
                response("started")
                // Mimic pinned Pi 1.6.0: if queued steering was not cleared on Stop, it would surface on the next prompt.
                for stale in queuedSteering {
                    emit(["type": "message_start", "message": ["role": "user", "content": [["type": "text", "text": stale]]]])
                }
                queuedSteering.removeAll()
                assistant("Fresh answer", stop: "stop")
                emit(["type": "agent_settled", "aborted": false])
            case "abort-during-tool":
                response("started")
                assistant("Working", stop: "toolUse")
                emit(["type": "tool_execution_start", "toolCallId": "pending-tool", "toolName": "fixture", "args": [:]])
            case "abort-between-turns":
                response("started")
                assistant("First answer", stop: "stop")
                emit(["type": "agent_end", "messages": [], "willRetry": false])
                // An extension or queued-work cancellation need not emit another assistant message.
                emit(["type": "agent_settled", "aborted": true])
            default:
                response("started")
                assistant("Done", stop: "stop")
                emit(["type": "agent_settled", "aborted": false])
            }
        case "fixture_prompt_count":
            emit(["type": "response", "id": id, "command": command, "success": true, "data": ["count": promptCount]])
        case "fixture_abort_retry_count":
            emit(["type": "response", "id": id, "command": command, "success": true, "data": ["count": abortRetryCount]])
        case "steer":
            let text = request["message"] as? String ?? ""
            response("queued")
            if holdSteerUntilAbort {
                queuedSteering.append(text)
            } else {
                // Pi queues the follow-up, ends the running tool and reads it before its next model call.
                emit(["type": "tool_execution_end", "toolCallId": "steer-tool", "toolName": "fixture", "isError": false,
                      "result": ["content": [["type": "text", "text": "Done"]]]])
                emit(["type": "message_start", "message": ["role": "user", "content": [["type": "text", "text": text]]]])
                assistant("Continuing: " + text, stop: "stop")
                emit(["type": "agent_settled", "aborted": false])
            }
        case "clear_queue":
            let steering = queuedSteering
            queuedSteering.removeAll()
            emit(["type": "response", "id": id, "command": command, "success": true,
                  "data": ["steering": steering, "followUp": [] as [String]]])
        case "abort_retry":
            // Pi ends the wait (agent-session.js `_finishCancelledRetry`).
            abortRetryCount += 1
            emit(["type": "auto_retry_end", "success": false, "attempt": 1, "finalError": "Retry cancelled"])
            response()
        case "abort":
            emit(["type": "tool_execution_end", "toolCallId": "pending-tool", "toolName": "fixture", "isError": true,
                  "result": ["content": [["type": "text", "text": "Cancelled"]]]])
            emit(["type": "agent_end", "messages": [], "willRetry": false])
            emit(["type": "agent_settled", "aborted": true])
            response()
        default:
            response()
        }
    }
    exit(0)
}

// A broken protocol must fail CI instead of waiting forever for a missing settled event.
let watchdog = Task.detached {
    try await Task.sleep(for: .seconds(20))
    FileHandle.standardError.write(Data("Pi RPC checks timed out.\n".utf8))
    exit(1)
}
defer { watchdog.cancel() }

var failures = 0
@MainActor func check(_ name: String, _ passed: Bool) {
    print("\(passed ? "✓" : "✗") \(name)")
    if !passed { failures += 1 }
}

nonisolated(unsafe) let temporary = FileManager.default.temporaryDirectory.appendingPathComponent("pippa-rpc-checks-\(UUID().uuidString)", isDirectory: true)
try FileManager.default.createDirectory(at: temporary, withIntermediateDirectories: true)
nonisolated func removeTemporary() { try? FileManager.default.removeItem(at: temporary) } // `exit` below runs no `defer`
atexit(removeTemporary)
let executable = URL(fileURLWithPath: CommandLine.arguments[0]).standardizedFileURL
let client = PiRPCClient(configuration: PiRPCConfiguration(executable: executable, workingDirectory: temporary))
try await client.start()
try await runCommandLifetimeChecks(executable: executable, temporary: temporary)

func collect(_ prompt: String) async throws -> [PiRPCEvent] {
    var events: [PiRPCEvent] = []
    for try await event in try await client.prompt(prompt) { events.append(event) }
    return events
}

let stoppedPrompt = PiRPCPromptAdmission()
stoppedPrompt.cancel()
do {
    _ = try await client.prompt("must not reach Pi", admission: stoppedPrompt)
    check("A stopped prompt is cancelled at the RPC client", false)
} catch is CancellationError {
    let count = try await client.command(["type": "fixture_prompt_count"])
    let result = try count.flatMap { try JSONSerialization.jsonObject(with: $0) as? [String: Int] }
    check("A stopped prompt never reaches Pi's stdin", result?["count"] == 0)
}

let immediate = try await collect("immediate")
check("Completion before acknowledgement preserves text and settlement", immediate == [
    .textDelta("Already done"), .assistantEnded(text: "Already done", stopReason: "stop", error: nil), .settled(aborted: false)
])
check("Settled client is idle", await client.isAnswering == false)

let handled = try await collect("handled")
let idleAfterHandled = await client.isAnswering == false
check("Handled prompts finish without waiting for a run", handled.isEmpty && idleAfterHandled)

let continuation = try await collect("continuation")
check("agent_end leaves queued continuation in the same stream", continuation == [
    .textDelta("First pass"), .assistantEnded(text: "First pass", stopReason: "toolUse", error: nil),
    .textDelta("Queued follow-up"), .assistantEnded(text: "Queued follow-up", stopReason: "stop", error: nil), .settled(aborted: false)
])

var cancelled: [PiRPCEvent] = []
for try await event in try await client.prompt("abort-during-tool") {
    cancelled.append(event)
    if case .toolStarted = event { try await client.abort() }
}
check("Abort during tool execution preserves cancellation without an aborted assistant", cancelled.last == .settled(aborted: true)
      && cancelled.contains(.assistantEnded(text: "Working", stopReason: "toolUse", error: nil))
      && cancelled.contains(.toolEnded(id: "pending-tool", name: "fixture", isError: true, result: "Cancelled", outcome: .failed)))

var steered: [PiRPCEvent] = []
var steerAccepted = false
for try await event in try await client.prompt("steer-protocol") {
    steered.append(event)
    if case .toolStarted = event { steerAccepted = try await client.steer("Only this week, please") }
}
let followUpAt = steered.firstIndex(of: .userMessage("Only this week, please"))
let continuedAt = steered.firstIndex(of: .textDelta("Continuing: Only this week, please"))
check("A follow-up sent with steer during a run is queued, comes back as the person's message, and the run goes on to settle",
      steerAccepted && followUpAt != nil && continuedAt != nil && followUpAt! < continuedAt!
      && steered.filter { if case .userMessage = $0 { return true }; return false }.count == 1
      && steered.last == .settled(aborted: false))
check("A steered run releases the client for the next prompt", await client.isAnswering == false)

var stoppedSteer: [PiRPCEvent] = []
var clearedOnStop: [String] = []
for try await event in try await client.prompt("steer-stop-protocol") {
    stoppedSteer.append(event)
    if case .toolStarted = event {
        let queued = try await client.steer("Undelivered correction")
        clearedOnStop = try await client.clearQueue()
        try await client.abort()
        check("Clearing the queue on Stop returns the undelivered steering message", queued && clearedOnStop == ["Undelivered correction"])
    }
}
let afterStop = try await collect("after-steer-stop")
check("After Stop clears queued steering, the next prompt runs cleanly without executing the stopped correction",
      stoppedSteer.last == .settled(aborted: true)
      && !afterStop.contains(.userMessage("Undelivered correction"))
      && afterStop.contains(.textDelta("Fresh answer"))
      && afterStop.last == .settled(aborted: false))

let between = try await collect("abort-between-turns")
check("Cancellation after a completed assistant is not reported as successful settlement", between.last == .settled(aborted: true)
      && between.contains(.assistantEnded(text: "First answer", stopReason: "stop", error: nil)))
let recovered = try await collect("next-prompt")
check("A cancelled run releases the client for the next prompt", recovered.last == .settled(aborted: false))

let outcomes = try await collect("outcome-protocol")
var outcomeReceipt = PiTurnReceipt()
for event in outcomes { outcomeReceipt.observe(event) }
check("RPC keeps absent and malformed results uncertain, permits valid empty success, and classifies full native JSON",
      outcomeReceipt.records.map(\.outcome) == [.unclear, .unclear, .done, .unclear])
runOutcomeChecks()
runLaunchChecks()
runOnlineLaunchChecks()
var moveReceipt = PiTurnReceipt()
for event in try await collect("move-protocol") { moveReceipt.observe(event) }
check("move_files to the Trash is a trash line; to a folder it is a move with the folder's name",
      moveReceipt.records.map(\.action) == ["trash", "move"] && moveReceipt.records.map(\.name) == ["alt.pdf", "neu.pdf"]
      && moveReceipt.records.map(\.toName) == [nil, "Steuer"] && moveReceipt.records.map(\.outcome) == [.done, .done])
var folderReceipt = PiTurnReceipt()
for event in try await collect("folder-permission-protocol") { folderReceipt.observe(event) }
check("Real RPC decoding retains structured folder denial even when display output is truncated",
      folderReceipt.records.first?.fileAccessFailure?.code == "EPERM"
      && folderReceipt.records.first?.fileAccessFailure?.path == "/Users/fixture/Documents/Private")
let digest = try await collect("digest-protocol")
let digestProgress = digest.compactMap { event -> [Int]? in
    if case .toolProgress(let id, let part, let of, let merging) = event, id == "long-read" { return [part, of, merging ? 1 : 0] }
    return nil
}
let notesAt = digest.firstIndex(of: .toolNotes(id: "long-read", path: "/Users/fixture/Library/Application Support/Pippa/digests/Thesis.docx.0123456789.md"))
let endedAt = digest.firstIndex { if case .toolEnded(let id, _, let isError, _, _, _, _) = $0 { return id == "long-read" && !isError }; return false }
check("A long document's read reports each part and the merge round; other tools' partial output is no progress",
      digestProgress == [[1, 3, 0], [2, 3, 0], [3, 3, 0], [1, 1, 1]])
check("The notes file of a long document reaches the app right before the read ends",
      notesAt != nil && endedAt != nil && notesAt! + 1 == endedAt!)
let script = try await collect("script-protocol")
let parents = script.compactMap { event -> String? in
    switch event {
    case .toolStarted(let id, _, _, let parent): return id + "<" + (parent ?? "-")
    case .toolEnded(let id, _, _, _, _, _, let parent): return id + ">" + (parent ?? "-")
    default: return nil
    }
}
check("Tool events carry the script that made them; the model's own calls and malformed parents carry none",
      parents == ["script<-", "script/1<script", "script/1>script", "script/2<script", "script/2>script", "odd<-", "odd>-", "script>-"])
var scriptReceipt = PiTurnReceipt()
for event in script { scriptReceipt.observe(event) }
check("A failed script leaves no line of its own; the calls it made before failing are reported as done",
      scriptReceipt.records.map(\.tool) == ["mcp__pippa__mail_search", "mcp__pippa__reminder_add"]
      && scriptReceipt.records.map(\.outcome) == [.done, .done])
let questions = Questions()
await client.setUIHandler { request in await questions.add(request); return .cancelled }
_ = try await collect("permissions")
for _ in 0..<100 { if await questions.asked.count == 5 { break }; try await Task.sleep(for: .milliseconds(10)) }
let asked = await questions.asked.sorted { $0.id < $1.id }
await client.setUIHandler(nil)
check("A permission says how long it lasts in front of its title, and only there: neither a text, a choice nor an unknown word does",
      asked.map(\.title) == ["May Pippa change your files?", "May Pippa search the web?", "May Pippa go online?", "pippa:always\nMay Pippa go online?", "pippa:answer\nWhich one?"]
      && asked.map(\.lasting) == [.answer, .conversation, nil, nil, nil] && asked.allSatisfy { $0.message == "pippa:conversation\nText" })
try await runRetryChecks(client)
try await runNativeReadinessChecks(executable: executable, temporary: temporary)
await client.shutdown()
print(failures == 0 ? "Pi RPC checks passed." : "\(failures) Pi RPC check(s) failed.")
exit(failures == 0 ? 0 : 1)
