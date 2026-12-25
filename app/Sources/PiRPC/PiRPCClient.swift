import Foundation
import Darwin
import CoreFoundation
import os

// Pippa drives the real Pi via `pi --mode rpc`. Protocol: JSONL on stdin/stdout,
// see the Pi docs rpc.md, rpc-commands.md, rpc-extension-ui.md.
// Deliberately no dependency on PippaCore, so the probe program builds fast.

/// A Stop request and the write of a prompt to Pi are ordered through the same lock.
public final class PiRPCPromptAdmission: Sendable {
    private let cancelled = OSAllocatedUnfairLock(initialState: false)

    public init() {}

    public func cancel() { cancelled.withLock { $0 = true } }

    public func check() throws {
        try dispatch {}
    }

    fileprivate func dispatch(_ write: @Sendable () throws -> Void) throws {
        try cancelled.withLock { value in
            try Task.checkCancellation()
            guard !value else { throw CancellationError() }
            try write()
        }
    }
}

/// Drives a `pi --mode rpc` process. One response at a time; deliver more via `steer`.
public actor PiRPCClient {
    /// Tested range: the pinned minor version (app/Packaging/pi-release, currently Pi 1.5.x). `start()` rejects other versions
    /// with `.versionMismatch`. scripts/bump-pi.sh aborts if that does not match the new pin.
    public static let supportedVersionPrefix = "1.6."
    public nonisolated let configuration: PiRPCConfiguration
    private var generation = UUID()
    private var process: Process?
    private var stdin: FileHandle?
    private var pending: [String: CheckedContinuation<Response, Error>] = [:]
    private var events: AsyncThrowingStream<PiRPCEvent, Error>.Continuation?
    private var uiHandler: PiUIHandler?
    private var stderrTail = Buffer(limit: 16 * 1024)
    /// The version `start()` found.
    public private(set) var version: String?
    private var nextID = 0
    /// How many user messages have arrived in the current run: the first is the prompt itself, each further one delivered later.
    private var userMessagesInRun = 0
    /// Pi compacts a long session between answers. Pi refuses a prompt meanwhile.
    private var compacting = false
    /// Pi took an answer out of the conversation; the next run is a new try at it.
    private var droppedAnswer = false
    /// Pi waits before it tries the provider again (`auto_retry_start` until `auto_retry_end`).
    private var retrying = false
    private var nativeReadinessAttempt: UUID?

    struct Response: Sendable { let success: Bool; let error: String?; let data: Data? }

    public init(configuration: PiRPCConfiguration) { self.configuration = configuration }

    public func setUIHandler(_ handler: PiUIHandler?) { uiHandler = handler }
    public var isRunning: Bool { process?.isRunning == true }
    public var isAnswering: Bool { events != nil }

    // MARK: Process

    /// Check the version and start Pi. Calling it repeatedly is harmless.
    public func start() async throws {
        if process?.isRunning == true { return }
        let waiting = pending.values; pending.removeAll()
        pendingTimers.values.forEach { $0.cancel() }; pendingTimers.removeAll()
        for continuation in waiting { continuation.resume(throwing: PiRPCError.notRunning) }
        finish(PiRPCError.notRunning)
        let generation = UUID(); self.generation = generation
        version = try Self.checkedVersion(configuration)
        let child = Process(), input = Pipe(), output = Pipe(), errors = Pipe()
        child.executableURL = configuration.executable
        child.arguments = configuration.launcherArguments + ["--mode", "rpc"] + configuration.extensions.flatMap { ["--extension", $0.path] } + configuration.arguments
        child.currentDirectoryURL = configuration.workingDirectory
        child.environment = Self.processEnvironment(configuration.environment)
        child.standardInput = input; child.standardOutput = output; child.standardError = errors

        // An ordered sequence of lines and process end; a single reader in the actor works through it.
        let (lines, sink) = AsyncStream<Incoming>.makeStream()
        let splitter = Buffer(limit: 0)
        output.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil; return }
            // Split on LF only (rpc.md "Framing"): U+2028 in JSON strings is not a line ending.
            for line in splitter.lines(appending: data) { sink.yield(.line(line)) }
        }
        let tail = Buffer(limit: 16 * 1024)
        stderrTail = tail
        errors.fileHandleForReading.readabilityHandler = { handle in
            let data = handle.availableData
            if data.isEmpty { handle.readabilityHandler = nil } else { tail.append(data) }
        }
        child.terminationHandler = { process in
            // Wait briefly so the last stdout lines arrive before the end.
            DispatchQueue.global().asyncAfter(deadline: .now() + 0.2) {
                sink.yield(.exited(process.terminationStatus)); sink.finish()
            }
        }
        try child.run()
        process = child; stdin = input.fileHandleForWriting
        Task { [weak self] in for await item in lines { await self?.handle(item, generation: generation) } }
    }

    /// Close stdin (orderly shutdown per rpc.md), kill hard after two seconds.
    public func shutdown() async {
        guard let child = process else { return }
        try? stdin?.close()
        for _ in 0..<20 where child.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        if child.isRunning { child.terminate() }
        for _ in 0..<5 where child.isRunning { try? await Task.sleep(for: .milliseconds(100)) }
        if child.isRunning, kill(child.processIdentifier, 0) == 0 { kill(child.processIdentifier, SIGKILL) }
    }

    // Startup admission has its own cancellation path: an unanswered command must not retain its continuation.
    func beginNativeReadiness() throws -> UUID {
        guard nativeReadinessAttempt == nil, events == nil else { throw PiRPCError.busy }
        let attempt = UUID()
        nativeReadinessAttempt = attempt
        return attempt
    }

    func finishNativeReadiness(_ attempt: UUID) {
        if nativeReadinessAttempt == attempt { nativeReadinessAttempt = nil }
    }

    func rejectNativeReadiness(_ attempt: UUID, error: PiNativeReadiness.Failure) {
        guard nativeReadinessAttempt == attempt else { return }
        nativeReadinessAttempt = nil
        let waiting = pending.values; pending.removeAll()
        pendingTimers.values.forEach { $0.cancel() }; pendingTimers.removeAll()
        for continuation in waiting { continuation.resume(throwing: error) }
        finish(error)
        try? stdin?.close(); stdin = nil
        if process?.isRunning == true { process?.terminate() }
    }

    /// Stop during startup must end discovery even before a user prompt has been submitted.
    public func cancelNativeReadiness() {
        if let attempt = nativeReadinessAttempt { rejectNativeReadiness(attempt, error: .cancelled) }
    }

    /// Process ID, for logs and targeted termination.
    public var pid: Int32? { process?.processIdentifier }

    // MARK: Commands

    /// Sends a question. The stream ends with `.settled` or throws (`.processExited`, …).
    public func prompt(_ text: String, admission: PiRPCPromptAdmission? = nil) async throws -> AsyncThrowingStream<PiRPCEvent, Error> {
        guard process?.isRunning == true else { throw PiRPCError.notRunning }
        try admission?.check()
        try Task.checkCancellation()
        guard events == nil else { throw PiRPCError.busy }
        // Listen first, then send (rpc.md "Run lifecycle").
        let (stream, continuation) = AsyncThrowingStream<PiRPCEvent, Error>.makeStream()
        continuation.onTermination = { [weak self] termination in
            if case .cancelled = termination {
                Task { await self?.finish(CancellationError()) }
            }
        }
        events = continuation
        userMessagesInRun = 0
        do {
            // The person comes first: stop a quiet summary (Pi keeps the conversation as it was) and ask right away.
            // Also when the summary started just before the prompt reached Pi (`Self.isCompactionBusy`).
            if compacting { try await abort() }
            var response: Response
            do {
                response = try await send(["type": "prompt", "message": text], admission: admission)
            } catch let error as PiRPCError where Self.isCompactionBusy(error) {
                try await abort()
                response = try await send(["type": "prompt", "message": text], admission: admission)
            }
            if Self.disposition(response) == "handled" { finish(nil) }
        } catch {
            finish(error)
            throw error
        }
        return stream
    }

    /// Steer: delivered after the running tool calls and before the next model call.
    /// `true`: Pi accepted the message (it then appears as `.userMessage`).
    @discardableResult public func steer(_ text: String) async throws -> Bool {
        Self.disposition(try await send(["type": "steer", "message": text])) == "queued"
    }

    /// Clears queued steering and follow-up messages in Pi and returns any undelivered texts in order.
    public func clearQueue(timeout: Duration = .seconds(2)) async throws -> [String] {
        guard let data = try await send(["type": "clear_queue"], timeout: timeout).data,
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [] }
        let steering = object["steering"] as? [String] ?? []
        let followUp = object["followUp"] as? [String] ?? []
        return steering + followUp
    }

    /// Abort; Pi replies only once the session is idle again. While Pi waits to try the provider again, the wait ends
    /// first (`abort_retry`). Both lines go in one write: Pi reads them together, so the ended wait cannot settle the
    /// answer as finished before `abort` marks it stopped.
    public func abort(timeout: Duration = .seconds(3)) async throws {
        _ = try await send(["type": "abort"], timeout: timeout, preceding: retrying ? ["type": "abort_retry"] : nil)
    }

    /// Arbitrary command, for trial runs (`get_state`, `get_session_stats`, …). Returns `data` as JSON.
    public func command(_ payload: [String: any Sendable], timeout: Duration? = nil) async throws -> Data? {
        try await send(payload, timeout: timeout).data
    }
    private func send(_ payload: [String: any Sendable], timeout: Duration? = nil, admission: PiRPCPromptAdmission? = nil,
                      preceding: [String: any Sendable]? = nil) async throws -> Response {
        guard let stdin, process?.isRunning == true else { throw PiRPCError.notRunning }
        nextID += 1
        let id = "pippa-\(nextID)"
        var command: [String: Any] = payload
        command["id"] = id
        var data = try JSONSerialization.data(withJSONObject: command)
        data.append(10)
        if let preceding { data = try JSONSerialization.data(withJSONObject: preceding) + Data([10]) + data }
        let response = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Response, Error>) in
                pending[id] = continuation
                pendingTimers[id] = Task { [weak self] in
                    do { try await Task.sleep(for: timeout ?? .seconds(300)) } catch { return }
                    await self?.cancelPending(id, error: PiRPCError.commandFailed(command: payload["type"] as? String ?? "?", message: "Command timed out"))
                }
                do {
                    if let admission { try admission.dispatch { [data] in try stdin.write(contentsOf: data) } }
                    else { try Task.checkCancellation(); try stdin.write(contentsOf: data) }
                } catch { cancelPending(id, error: error) }
            }
        } onCancel: { Task { await self.cancelPending(id, error: CancellationError()) } }
        guard response.success else {
            throw PiRPCError.commandFailed(command: payload["type"] as? String ?? "?", message: response.error ?? "")
        }
        return response
    }

    private var pendingTimers: [String: Task<Void, Never>] = [:]
    private func cancelPending(_ id: String, error: Error) {
        pendingTimers.removeValue(forKey: id)?.cancel()
        pending.removeValue(forKey: id)?.resume(throwing: error)
    }

    private func write(_ object: [String: Any]) {
        guard let stdin, var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(10)
        try? stdin.write(contentsOf: data)
    }

    // MARK: Input

    enum Incoming: Sendable { case line(Data), exited(Int32) }

    private func handle(_ item: Incoming, generation: UUID) {
        guard self.generation == generation else { return }
        switch item {
        case .exited(let status):
            let error = PiRPCError.processExited(status: status, diagnostics: stderrTail.text)
            let waiting = pending.values; pending.removeAll()
            pendingTimers.values.forEach { $0.cancel() }; pendingTimers.removeAll()
            for continuation in waiting { continuation.resume(throwing: error) }
            finish(error)
            process = nil; stdin = nil
        case .line(let line):
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            route(record)
        }
    }

    private func route(_ record: [String: Any]) {
        switch record["type"] as? String {
        case "response":
            guard let id = record["id"] as? String, let continuation = pending.removeValue(forKey: id) else { return }
            pendingTimers.removeValue(forKey: id)?.cancel()
            let data = record["data"].flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.fragmentsAllowed]) }
            continuation.resume(returning: Response(success: record["success"] as? Bool == true, error: record["error"] as? String, data: data))
        case "message_update":
            guard let update = record["assistantMessageEvent"] as? [String: Any], let delta = update["delta"] as? String else { return }
            switch update["type"] as? String {
            case "text_delta": events?.yield(.textDelta(delta))
            case "thinking_delta": events?.yield(.thinkingDelta(delta))
            default: break
            }
        case "message_start":
            guard let message = record["message"] as? [String: Any], message["role"] as? String == "user" else { return }
            userMessagesInRun += 1
            if userMessagesInRun > 1 { events?.yield(.userMessage(Self.text(of: message))) }
        case "message_end":
            guard let message = record["message"] as? [String: Any], message["role"] as? String == "assistant" else { return }
            events?.yield(.assistantEnded(text: Self.text(of: message), stopReason: message["stopReason"] as? String ?? "",
                                          error: message["errorMessage"] as? String))
        case "tool_execution_start":
            let name = record["toolName"] as? String ?? ""
            events?.yield(.toolStarted(id: record["toolCallId"] as? String ?? "", name: name,
                                       arguments: Self.json(record["args"], valueLimit: Self.argumentValueLimit),
                                       parent: Self.parent(record)))
        case "tool_execution_update":
            // Only Pippa's own progress (a long document read part by part); bash's partial output needs no display.
            guard let details = (record["partialResult"] as? [String: Any])?["details"] as? [String: Any],
                  let progress = details["pippaProgress"] as? [String: Any],
                  let part = progress["part"] as? Int, let of = progress["of"] as? Int, part >= 1, of >= part else { return }
            events?.yield(.toolProgress(id: record["toolCallId"] as? String ?? "", part: part, of: of,
                                        merging: progress["phase"] as? String == "merge"))
        case "tool_execution_end":
            let payload = record["result"] as? [String: Any]
            let flag = record["isError"] as? NSNumber
            let validFlag = flag.map { CFGetTypeID($0) == CFBooleanGetTypeID() } == true
            let validResult = payload?["content"] is [[String: Any]] && validFlag
            let isError = validResult ? flag?.boolValue == true : true
            let result = payload.map { Self.text(of: $0) } ?? ""
            let name = record["toolName"] as? String ?? ""
            // Pi's own `read` in full (up to 200,000 characters; Pi itself returns at most 50 KB per call): the
            // source check checks against exactly what Pi read (PiReadLedger). Everything else only the beginning.
            // Searches and listings: enough to count result lines for the everyday step summary ("3 matches").
            // Pippa's own readers and fetched pages likewise: the answer's dates are checked against them (DateEvidence).
            let whole = name == "read" || name == "fetch_content" || name.hasPrefix("mcp__pippa__")
            let limit = whole ? Self.readResultLimit : Self.listingTools.contains(name) ? Self.listingResultLimit : Self.resultLimit
            if !isError, let digest = (payload?["details"] as? [String: Any])?["pippaDigest"] as? [String: Any],
               let notes = digest["notes"] as? String, notes.hasPrefix("/") {
                events?.yield(.toolNotes(id: record["toolCallId"] as? String ?? "", path: notes))
            }
            events?.yield(.toolEnded(id: record["toolCallId"] as? String ?? "", name: name,
                                     isError: isError, result: String(result.prefix(limit)),
                                     outcome: PiTurnReceipt.classify(tool: name, isError: isError, result: validResult ? payload : nil),
                                     fileAccessFailure: PiFileAccessFailure.decode(tool: name, isError: isError, result: validResult ? payload : nil),
                                     parent: Self.parent(record)))
        case "entry_appended":
            if let entry = record["entry"] as? [String: Any], entry["type"] as? String == "context_edit" { droppedAnswer = entry["replacement"] is NSNull }
            if let entry = record["entry"] as? [String: Any], entry["type"] as? String == "custom",
               let kind = entry["customType"] as? String, ["pippa-loop-stop", "pippa-cut-off", "pippa-search-result", "pippa-listed-files", "pippa-change", "pippa-memory", PiNativeReadiness.command].contains(kind), let data = entry["data"],
               let json = try? JSONSerialization.data(withJSONObject: data) {
                events?.yield(.notice(String(decoding: json, as: UTF8.self), kind: kind))
            }
        case "auto_retry_start":
            retrying = true
            events?.yield(.retryScheduled(attempt: record["attempt"] as? Int ?? 0, maxAttempts: record["maxAttempts"] as? Int ?? 0,
                                          delayMs: record["delayMs"] as? Int ?? 0, error: record["errorMessage"] as? String ?? ""))
        case "auto_retry_end":
            retrying = false
            events?.yield(.retryEnded(success: record["success"] as? Bool == true, attempt: record["attempt"] as? Int ?? 0,
                                      finalError: record["finalError"] as? String))
        case "compaction_start":
            compacting = true
            if record["reason"] as? String == "overflow" { events?.yield(.makingRoom) }
        case "compaction_end":
            compacting = false
        case "agent_start":
            if droppedAnswer { events?.yield(.startsOver) }
            droppedAnswer = false
        // Within a run the AI goes on after what was dropped (written.ts `goOnAfterCut`): that is no new try.
        case "turn_start":
            droppedAnswer = false
        case "agent_settled":
            events?.yield(.settled(aborted: record["aborted"] as? Bool == true))
            finish(nil)
        case "extension_ui_request":
            uiRequest(record)
        default:
            break
        }
    }
    private func uiRequest(_ record: [String: Any]) {
        guard let id = record["id"] as? String, let method = record["method"] as? String else { return }
        switch method {
        case "confirm", "select", "input", "editor":
            // Only a permission can last. A `select` has the model's own words in its title.
            let whole = record["title"] as? String ?? "", read = method == "confirm" ? PiUIRequest.read(title: whole) : (title: whole, lasting: nil)
            let request = PiUIRequest(id: id, method: method, title: read.title, message: record["message"] as? String ?? "",
                                      options: record["options"] as? [String] ?? [], placeholder: record["placeholder"] as? String,
                                      prefill: record["prefill"] as? String, timeout: record["timeout"] as? Int, lasting: read.lasting)
            let handler = uiHandler
            // Don't wait in the reader: while the dialog is open, `abort` and further lines must get through.
            Task { [weak self] in
                let answer = await handler?(request) ?? .cancelled
                await self?.respond(id: id, answer)
            }
        case "notify":
            events?.yield(.notice(record["message"] as? String ?? "", kind: record["notifyType"] as? String ?? "info"))
        default:
            break   // setStatus, setWidget, setTitle, set_editor_text: no display needed
        }
    }

    private func respond(id: String, _ answer: PiUIResponse) {
        switch answer {
        case .confirmed(let yes): write(["type": "extension_ui_response", "id": id, "confirmed": yes])
        case .value(let value): write(["type": "extension_ui_response", "id": id, "value": value])
        case .cancelled, .secret: write(["type": "extension_ui_response", "id": id, "cancelled": true])
        }
    }

    private func finish(_ error: Error?) {
        retrying = false
        droppedAnswer = false
        if let error { events?.finish(throwing: error) } else { events?.finish() }
        events = nil
    }
}

extension PiRPCClient {
    /// The calling tool's id on a nested call (a `codemode` script's), only when it is a non-empty string.
    static func parent(_ record: [String: Any]) -> String? {
        guard let parent = record["parentToolCallId"] as? String, !parent.isEmpty else { return nil }
        return parent
    }
}
