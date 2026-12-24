import Foundation
import os

/// Small rolling log for troubleshooting with testers: `pippa.log` plus an older file `pippa.1.log`.
/// Only events go in (name, error code, duration, model, version), never file contents, conversation text or paths.
/// Everything stays on this Mac; Pippa uploads nothing.
public final class DiagnosticsLog: @unchecked Sendable {
    public static let maxFileBytes = 1_000_000
    public static let maxFieldLength = 120
    public static let shared = DiagnosticsLog(directory: defaultDirectory)

    /// `~/Library/Logs/Pippa` (earlier versions ran in the App Sandbox and wrote to their container).
    public static var defaultDirectory: URL {
        if let override = ProcessInfo.processInfo.environment["PIPPA_LOG_DIR"], !override.isEmpty { return URL(fileURLWithPath: override, isDirectory: true) }
        return (FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first ?? FileManager.default.temporaryDirectory)
            .appendingPathComponent("Logs/Pippa", isDirectory: true)
    }

    public let directory: URL
    public var fileURL: URL { directory.appendingPathComponent("pippa.log") }
    private var olderURL: URL { directory.appendingPathComponent("pippa.1.log") }
    private let queue = DispatchQueue(label: "pippa.diagnostics")
    private let logger = Logger(subsystem: "app.pippa", category: "events")
    private let maxBytes: Int

    public init(directory: URL, maxFileBytes: Int = DiagnosticsLog.maxFileBytes) {
        self.directory = directory; self.maxBytes = maxFileBytes
    }

    /// Writes a line. `fields` only with short values (code, model, duration, version); everything is shortened and stripped of paths, addresses and keys.
    public func event(_ name: String, _ fields: [String: String] = [:]) {
        let date = Date()
        queue.async {
            let line = Self.format(name: name, fields: fields.mapValues { Vault.shared.clean($0) }, date: date)
            self.logger.notice("\(line, privacy: .public)")
            self.append(line)
        }
    }

    /// Waits until everything is written (for checks and before quitting).
    public func flush() { queue.sync {} }

    static func format(name: String, fields: [String: String], date: Date) -> String {
        var parts = [Timestamp.iso8601(date), Self.redact(name)]
        for key in fields.keys.sorted() { parts.append("\(Self.redact(key))=\(Self.redact(fields[key] ?? ""))") }
        return parts.joined(separator: " ")
    }

    private static let redactionRules: [(expression: NSRegularExpression, template: String)] = [
        (#"[\w.+\-]+@[\w\-]+\.[\w.\-]+"#, "<mail>"),
        (#"(?i)(bearer\s+|basic\s+|authorization[:\s]+|sk-|gh[pousr]_|github_pat_|xox[baprs]-|(?:api[_-]?key|key|token|secret|password|passwd|pwd|otp)[=:\s]+)[A-Za-z0-9._\-+/=]{4,}"#, "<schluessel>"),
        (#"[A-Za-z][A-Za-z0-9+.\-]*://\S+"#, "<adresse>"),
        (#"(~|/)[^\s]*/[^\s]*"#, "<pfad>"),
        (#"\b[A-Za-z0-9_\-]{32,}\b"#, "<kennung>"),
    ].compactMap { pattern, template in (try? NSRegularExpression(pattern: pattern)).map { ($0, template) } }

    /// Removes what looks like personal data, and shortens. Deliberately coarse: when in doubt, gone.
    public static func redact(_ text: String) -> String {
        var value = text.replacingOccurrences(of: "\n", with: " ").replacingOccurrences(of: "\r", with: " ")
        for (expression, template) in redactionRules {
            value = expression.stringByReplacingMatches(in: value, range: NSRange(value.startIndex..., in: value), withTemplate: template)
        }
        if value.count > maxFieldLength { value = String(value.prefix(maxFieldLength)) + "…" }
        return value
    }

    private func append(_ line: String) {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        let size = (try? fileURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if size + line.utf8.count + 1 > maxBytes {
            try? fm.removeItem(at: olderURL)
            try? fm.moveItem(at: fileURL, to: olderURL)
        }
        if !fm.fileExists(atPath: fileURL.path) { fm.createFile(atPath: fileURL.path, contents: nil, attributes: [.posixPermissions: 0o600]) }
        guard let handle = try? FileHandle(forWritingTo: fileURL) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((line + "\n").utf8))
    }
}

/// App version and build for the log and problem report.
public enum AppVersion {
    public static var short: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? L("Development", table: "Core") }
    public static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "0" }
    public static var label: String { "\(short) (\(build))" }
}

/// Error → a short German sentence for the UI. Technical details go only into the log.
public enum UserMessage {
    public static var generic: String { L("That didn’t work just now. Please try again, or restart Pippa if it keeps happening.", table: "Core") }

    /// Every error gets German text; system texts (English, with technical terms) never reach the person.
    public static func text(for error: Error, context: String = "") -> String {
        record(error, context: context)
        if error is PippaError || error is InferenceError || error is AnswerFailure { return error.localizedDescription }
        if let url = error as? URLError { return network(url) }
        let ns = error as NSError
        if ns.domain == NSPOSIXErrorDomain || ns.domain == NSCocoaErrorDomain {
            let reason = SystemError.reason(error)
            if reason != SystemError.reason(errno: 0) { return L("%@ Check the folder or the free space and try again.", table: "Core", reason) }
        }
        return generic
    }

    public static func network(_ error: URLError) -> String {
        switch error.code {
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed:
            L("There’s no internet connection right now. Check your Wi-Fi or cable, then try again.", table: "Core")
        case .timedOut, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
            L("The connection isn’t working right now. Please try again in a few minutes.", table: "Core")
        default: generic
        }
    }

    /// Only the kind and code of the error, never description or contents.
    public static func record(_ error: Error, context: String = "") {
        let ns = error as NSError
        var fields = ["art": String(describing: type(of: error)), "bereich": ns.domain, "code": String(ns.code)]
        if let failure = error as? AnswerFailure, case .pi(let code, _) = failure { fields["pi"] = code.rawValue }
        if !context.isEmpty { fields["wo"] = context }
        DiagnosticsLog.shared.event("fehler", fields)
    }
}

public extension ModelFailure {
    /// What the log keeps of a failed model turn: the fixed class, online or not, and the status. Never the text.
    func fields(online: Bool) -> [String: String] {
        var fields = ["klasse": failureClass.rawValue, "online": online ? "true" : "false"]
        if let httpStatus { fields["status"] = String(httpStatus) }
        return fields
    }

    func record(online: Bool, to log: DiagnosticsLog = .shared) { log.event("ki-fehler", fields(online: online)) }

    /// The everyday sentence for an online AI's failure. `nil` for sign-in and limits: the app words those itself
    /// (`ChatModel.limitMessage`), as the chat offers Settings or Continue for them.
    var onlineText: String? {
        switch failureClass {
        case .authentication, .rateLimited, .quotaExhausted: nil
        case .permission: L("Your account with this online AI doesn’t allow this right now. Check your account, or choose another AI in Settings.", table: "Core")
        case .timeout: L("The answer didn’t come through just now. Please try again in a moment.", table: "Core")
        case .unavailable: L("The online AI isn’t available right now. Please try again in a few minutes.", table: "Core")
        case .offline: L("There’s no internet connection right now. Check your Wi-Fi or cable, then try again.", table: "Core")
        case .invalidRequest: L("The online AI couldn’t take this request. Check the AI you chose in Settings, or ask in other words.", table: "Core")
        case .toolsUnsupported: L("The online AI you chose can’t work with Pippa’s tools. Choose another one in Settings.", table: "Core")
        case .contextTooLarge: L("This conversation is too long for the online AI. Start a new chat, or send fewer or smaller files.", table: "Core")
        case .unknown: UserMessage.generic
        }
    }
}

public extension AnswerFailureCode {
    /// Everyday sentence per code. `switch` without `default`: a new code breaks the build until it has a text.
    var fallbackText: String {
        switch self {
        case .providerUnreachable: L("The answer didn’t come through just now. Please try again in a moment.", table: "Core")
        case .providerRejected: L("The request was turned down. Please check your online AI in Settings → AI.", table: "Core")
        case .authFailed: L("The online AI didn’t let Pippa sign in. Please check your connection in Settings → AI.", table: "Core")
        case .providerBusy: L("The online AI is busy right now. Your connection works; try again in a moment.", table: "Core")
        }
    }
}
