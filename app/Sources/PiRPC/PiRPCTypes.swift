import Foundation

/// Errors the app must distinguish. User-facing texts come from the app, not this client.
public enum PiRPCError: Error, LocalizedError, Equatable, Sendable {
    /// No executable `pi` at the path.
    case notInstalled(path: String)
    /// `pi --version` reports a version outside the tested range.
    case versionMismatch(found: String, supported: String)
    /// `pi --version` returned nothing readable (or did not run).
    case versionUnreadable(output: String)
    case notRunning
    /// A response is already running; use `steer` or `abort` first.
    case busy
    /// Pi rejected a command (`success: false`).
    case commandFailed(command: String, message: String)
    /// The Pi process ended. `diagnostics`: end of stderr, for debugging only.
    case processExited(status: Int32, diagnostics: String)

    public var errorDescription: String? {
        switch self {
        case .notInstalled(let path): "Pi is not installed at \(path)."
        case .versionMismatch(let found, let supported): "Pi \(found) is not a tested version (tested: \(supported))."
        case .versionUnreadable(let output): "Could not read the Pi version: \(output.prefix(200))"
        case .notRunning: "Pi is not running."
        case .busy: "Pi is still answering."
        case .commandFailed(let command, let message): "Pi rejected \(command): \(message)"
        case .processExited(let status, _): "Pi stopped unexpectedly (exit status \(status))."
        }
    }
}

public struct PiRPCConfiguration: Sendable {
    /// The `pi` executable (e.g. ~/.local/bin/pi).
    public var executable: URL
    /// Pi's working directory: write/edit/bash create relative paths there.
    public var workingDirectory: URL
    /// Additional environment (e.g. PI_CODING_AGENT_DIR, PIPPA_WEB_DIR). PATH gets Homebrew added because `pi` is a
    /// Node script and an app launched from Finder only knows /usr/bin:/bin.
    public var environment: [String: String]
    /// Loaded with `--extension` (Pippa's tools, helps and web access).
    public var extensions: [URL]
    /// Further Pi options, e.g. `--no-session`, `--tools read,write`, `--append-system-prompt …`.
    public var arguments: [String]
    /// Installer (`PiLaunchSpec`): arguments directly after `executable`, before all Pi options, e.g. the path to the
    /// CLI of the pinned release when `executable` is Pippa's Node. Also applies to `--version`.
    public var launcherArguments: [String] = []
    public init(executable: URL, workingDirectory: URL, environment: [String: String] = [:], extensions: [URL] = [], arguments: [String] = ["--no-session"]) {
        self.executable = executable; self.workingDirectory = workingDirectory; self.environment = environment
        self.extensions = extensions; self.arguments = arguments
    }
}

/// What happens during a response, in order.
public enum PiRPCEvent: Sendable, Equatable {
    /// A piece of response text.
    case textDelta(String)
    /// A piece of the model's reasoning before or between answers (only when thinking is on).
    case thinkingDelta(String)
    /// Pi calls a tool. `arguments`: JSON with long string values shortened, never cut mid-structure.
    /// `parent`: the call of the tool that made this one (`parentToolCallId`), e.g. a `codemode` script; `nil` for the
    /// model's own calls.
    case toolStarted(id: String, name: String, arguments: String, parent: String? = nil)
    case toolEnded(id: String, name: String, isError: Bool, result: String, outcome: PiActionRecord.Outcome? = nil,
                   fileAccessFailure: PiFileAccessFailure? = nil, parent: String? = nil)
    /// A running tool says where it is (`tool_execution_update` with `details.pippaProgress`, runtime/pippa-tools/digest.ts):
    /// part `part` of `of` of a long document; `merging`: the notes on the parts are being merged.
    case toolProgress(id: String, part: Int, of: Int, merging: Bool)
    /// `read` returned notes on a long document and saved them at `path` (`details.pippaDigest.notes`, digest.ts).
    /// Comes right before the tool's `toolEnded`.
    case toolNotes(id: String, path: String)
    /// Pi picked up another message from the person (delivered via `steer`).
    case userMessage(String)
    /// A model response is done. `stopReason`: "stop", "toolUse", "aborted", "error", …
    case assistantEnded(text: String, stopReason: String, error: String?)
    /// `ctx.ui.notify` of an extension.
    case notice(String, kind: String)
    /// The provider failed for now, for example "429 Too Many Requests" (`auto_retry_start`): Pi waits `delayMs` and then
    /// tries again, attempt `attempt` of `maxAttempts`. `error`: what the provider said.
    case retryScheduled(attempt: Int, maxAttempts: Int, delayMs: Int, error: String)
    /// Pi's tries end (`auto_retry_end`): a later try succeeded, or they ran out or were stopped (`finalError`).
    case retryEnded(success: Bool, attempt: Int, finalError: String?)
    /// The conversation had no room for the whole answer: Pi shortens it (`compaction_start`, `overflow`).
    case makingRoom
    /// Pi dropped its last, failed or cut answer and writes it again from the start (a `context_edit` that removes it,
    /// then `agent_start`): what was said of it comes once more.
    case startsOver
    /// Pi does not continue on its own (`agent_settled`). Cancellation can happen between assistant messages,
    /// so `aborted` is authoritative even when the last assistant stopped for tool use or completed normally.
    case settled(aborted: Bool)
}

/// A confirmation request from an extension (`extension_ui_request` with `confirm`, `select`, `input` or `editor`).
public struct PiUIRequest: Sendable, Equatable {
    /// How long a yes lasts when it opens more than this one time. Whoever grants it says so: Pippa's own code, or her
    /// extension in front of the title ("pippa:answer", first line), because Pi's `confirm` carries a title and a text only.
    public enum Lasting: String, Sendable { case answer, conversation }

    public let id: String
    public let method: String
    public let title: String
    public let message: String
    public let options: [String]
    public let placeholder: String?
    public let prefill: String?
    public let timeout: Int?
    public let lasting: Lasting?

    public init(id: String, method: String, title: String, message: String, options: [String] = [],
                placeholder: String? = nil, prefill: String? = nil, timeout: Int? = nil, lasting: Lasting? = nil) {
        self.id = id; self.method = method; self.title = title; self.message = message; self.options = options
        self.placeholder = placeholder; self.prefill = prefill; self.timeout = timeout; self.lasting = lasting
    }

    /// Takes the mark off a title from Pi. Only a first line that is exactly one counts.
    static func read(title: String) -> (title: String, lasting: Lasting?) {
        guard title.hasPrefix("pippa:"), let end = title.firstIndex(of: "\n"), let lasting = Lasting(rawValue: String(title[..<end].dropFirst("pippa:".count))) else { return (title, nil) }
        return (String(title[title.index(after: end)...]), lasting)
    }
}

public enum PiUIResponse: Sendable, Equatable {
    case confirmed(Bool)
    case value(String)
    /// From Pippa's own password card only (`method` "password"); never sent to Pi.
    case secret(String, remember: Bool)
    case cancelled
}

public typealias PiUIHandler = @Sendable (PiUIRequest) async -> PiUIResponse
