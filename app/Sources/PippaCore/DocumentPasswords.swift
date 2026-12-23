import Foundation
import PDFKit

/// Passwords of locked PDFs. The app asks the person on its own secure card and hands the password straight to PDFKit:
/// no tool argument, tool result, transcript or log ever carries it, so no model sees it.
///
/// A password that opened a file is kept in memory for that file until Pippa quits. Only with the person's tick it is
/// saved in the Keychain, and then also tried on other locked PDFs (a bank uses one password for every statement).
public actor DocumentPasswords {
    public static let keychainService = "de.pippa.document-passwords"
    public static let shared = DocumentPasswords()

    /// What the card shows. `isRetry`: the last password did not open the file.
    public struct Request: Sendable, Equatable {
        public let fileName: String
        public let isRetry: Bool
        public init(fileName: String, isRetry: Bool) { self.fileName = fileName; self.isRetry = isRetry }
    }
    public enum Answer: Sendable, Equatable {
        case password(String, remember: Bool)
        case cancelled
    }
    public typealias Ask = @Sendable (Request) async -> Answer

    public enum Outcome: Sendable, Equatable {
        /// Not a locked PDF: nothing to do.
        case notLocked
        case unlocked(String)
        /// The person closed the card, or nobody can be asked.
        case declined
    }

    /// A saved password by the file it was entered for; the password itself is never part of it.
    public struct Saved: Identifiable, Sendable, Equatable {
        public let id: UUID
        public let fileName: String
        public init(id: UUID, fileName: String) { self.id = id; self.fileName = fileName }
    }

    private let service: String
    private var opened: [String: String] = [:]
    /// Files whose card was closed during an answer: that answer does not ask again.
    private var declined: Set<String> = []
    private var asking: [String: Task<Outcome, Never>] = [:]

    /// `service` other than the default only for checks (a clearly test-only name, deleted afterwards).
    public init(service: String = DocumentPasswords.keychainService) { self.service = service }

    /// The password for `url` if it is locked: known, saved, or entered by the person now. Calls for the same file
    /// that arrive while its card is open share its answer. `turn`: the answer that needs the file.
    public func unlock(_ url: URL, turn: UUID? = nil, ask: Ask?) async -> Outcome {
        guard Self.isLocked(url) else { return .notLocked }
        let path = url.standardizedFileURL.resolvingSymlinksInPath().path
        if let running = asking[path] { return await running.value }
        if let known = opened[path], Self.opens(url, with: known) { return .unlocked(known) }
        for entry in saved() {
            guard let password = try? ModelCredentialStore.readWithoutPrompt(entry.id, service: service),
                  Self.opens(url, with: password) else { continue }
            opened[path] = password
            return .unlocked(password)
        }
        let refusal = turn.map { $0.uuidString + "|" + path }
        guard let ask, !Task.isCancelled, refusal.map({ !declined.contains($0) }) ?? true else { return .declined }
        let task = Task { await self.askUntilOpen(url, path: path, ask: ask) }
        asking[path] = task
        let outcome = await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
        asking[path] = nil
        if outcome == .declined, let refusal { declined.insert(refusal) }
        return outcome
    }

    private func askUntilOpen(_ url: URL, path: String, ask: Ask) async -> Outcome {
        let name = url.lastPathComponent.split(whereSeparator: \.isNewline).joined(separator: " ")
        var isRetry = false
        while !Task.isCancelled {
            guard case .password(let password, let remember) = await ask(Request(fileName: name, isRetry: isRetry)) else { return .declined }
            if Self.opens(url, with: password) {
                opened[path] = password
                if remember { save(password, fileName: name) }
                return .unlocked(password)
            }
            isRetry = true
        }
        return .declined
    }

    // MARK: Keychain

    /// Saved passwords by file name, for Settings. Reads names only.
    public func saved() -> [Saved] {
        ((try? ModelCredentialStore.entries(service: service)) ?? [])
            .map { Saved(id: $0.id, fileName: $0.label) }
            .sorted { $0.fileName.localizedStandardCompare($1.fileName) == .orderedAscending }
    }

    private func save(_ password: String, fileName: String) {
        do { try ModelCredentialStore.save(password, for: UUID(), label: fileName, service: service) }
        catch { DiagnosticsLog.shared.event("pdf-passwort-nicht-gespeichert", [:]) }
    }

    /// Removes a saved password, also from this run's memory, so the next locked file asks again.
    public func remove(_ id: UUID) throws {
        let password = try? ModelCredentialStore.readWithoutPrompt(id, service: service)
        try ModelCredentialStore.delete(id, service: service)
        if let password { opened = opened.filter { $0.value != password } }
    }

    // MARK: PDFKit

    static func isLocked(_ url: URL) -> Bool {
        guard url.pathExtension.lowercased() == "pdf", !FileFacts.isCloudPlaceholder(url) else { return false }
        return PDFDocument(url: url)?.isLocked == true
    }

    private static func opens(_ url: URL, with password: String) -> Bool {
        PDFDocument(url: url)?.unlock(withPassword: password) == true
    }
}
