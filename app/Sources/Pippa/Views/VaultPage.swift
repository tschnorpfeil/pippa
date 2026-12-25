import AppKit
import PippaCore

/// What the Vault page in Settings shows. Values are here only after Touch ID or the Mac's password, and for at most two
/// minutes; leaving the page, closing the window or a sleeping display takes them away at once.
@MainActor
final class VaultPage: ObservableObject {
    static let shared = VaultPage(vault: .shared)
    static let openFor: Duration = .seconds(120)

    enum Sheet: Identifiable, Equatable {
        case add(VaultKind)
        /// The value was unlocked for this sheet.
        case edit(VaultEntry, value: String)
        var id: String {
            switch self {
            case .add: "add"
            case .edit(let entry, _): entry.id.uuidString
            }
        }
    }

    /// `nil`: not read yet.
    @Published private(set) var entries: [VaultEntry]?
    @Published private(set) var problem: String?
    @Published private(set) var shown: [UUID: String] = [:]
    @Published var sheet: Sheet?
    @Published var deleting: VaultEntry?

    private let vault: Vault
    /// Counts up whenever the page locks, so an unlock that comes too late opens nothing.
    private var session = 0
    private var closing: Task<Void, Never>?

    init(vault: Vault) { self.vault = vault }

    func load() {
        do { entries = try vault.entries(); problem = nil } catch { problem = error.localizedDescription }
    }

    func toggle(_ entry: VaultEntry) async {
        if shown.removeValue(forKey: entry.id) != nil { return }
        if let value = await value(entry, reason: T("show “%@” from your Vault", table: "Vault", entry.label)) { shown[entry.id] = value }
    }

    func edit(_ entry: VaultEntry) async {
        if let value = await value(entry, reason: T("change “%@” in your Vault", table: "Vault", entry.label)) { sheet = .edit(entry, value: value) }
    }

    private func value(_ entry: VaultEntry, reason: String) async -> String? {
        if closing == nil {
            let asked = session, outcome = await vault.unlocker.unlock(reason: reason)
            guard asked == session, outcome != .cancelled else { return nil }
            guard outcome == .unlocked else {
                problem = T("The Vault needs a password for your Mac. Set one in System Settings, then try again.", table: "Vault")
                return nil
            }
            closing?.cancel()
            closing = Task { [weak self] in
                try? await Task.sleep(for: Self.openFor)
                if !Task.isCancelled { self?.lock() }
            }
        }
        do { problem = nil; return entry.kind.display(try vault.value(entry.id)) } catch { problem = error.localizedDescription; return nil }
    }

    /// An open sheet for changing an entry holds its value too, so it closes as well.
    func lock() {
        session += 1
        closing?.cancel(); closing = nil
        shown = [:]
        if case .edit = sheet { sheet = nil }
    }

    /// `nil`: saved. Otherwise the reason, for the sheet.
    func save(_ sheet: Sheet, label: String, kind: VaultKind, value: String) -> VaultProblem? {
        do {
            if case .edit(let entry, _) = sheet {
                try vault.save(entry.id, label: label, kind: kind, value: value)
                shown[entry.id] = nil
            } else { try vault.save(label: label, kind: kind, value: value) }
        } catch { return error as? VaultProblem ?? .storage }
        self.sheet = nil
        load()
        return nil
    }

    func delete(_ entry: VaultEntry) {
        do { try vault.delete(entry.id); shown[entry.id] = nil; load() } catch { problem = error.localizedDescription }
    }

    /// The kind's name, or "IBAN 2" when that is taken.
    func suggestedLabel(_ kind: VaultKind) -> String {
        let name = kind.suggestedLabel, taken = Set((entries ?? []).map { $0.label.lowercased() })
        guard !name.isEmpty else { return "" }
        return ([name] + (2...99).map { "\(name) \($0)" }).first { !taken.contains($0.lowercased()) } ?? name
    }

    /// From the card under an answer: the Vault page with a new entry of this kind.
    func offer(_ kind: VaultKind) {
        SettingsWindow.shared.show(.vault)
        load()
        sheet = .add(kind)
    }

    /// The kind `remember` named when it refused a number (`[vault:iban]`, runtime/pippa-tools/pippa-memory.ts). Only the
    /// kind is taken from the result, never the text.
    static func offer(tool: String, isError: Bool, result: String) -> VaultKind? {
        guard tool == "remember", isError, let mark = result.range(of: #"\[vault:[a-zA-Z]+\]"#, options: .regularExpression) else { return nil }
        return VaultKind(rawValue: String(result[mark].dropFirst("[vault:".count).dropLast()))
    }
}

/// Saved PDF passwords by file name, as the Keychain lists them; the passwords themselves are never read here.
@MainActor
final class SavedPasswords: ObservableObject {
    static let shared = SavedPasswords()
    @Published private(set) var entries: [DocumentPasswords.Saved] = []
    @Published private(set) var problem: String?
    /// The person is asked whether this one goes.
    @Published var removing: DocumentPasswords.Saved?

    func refresh() { Task { entries = await DocumentPasswords.shared.saved(); problem = nil } }

    func remove(_ id: UUID) {
        Task {
            do { try await DocumentPasswords.shared.remove(id); refresh() }
            catch { problem = T("The password couldn’t be removed. Please try again.", table: "Settings") }
        }
    }

    func showForSnapshot(_ entries: [DocumentPasswords.Saved]) { self.entries = entries }
}

extension ChatModel {
    /// The person hid the card under an answer in which `remember` refused a number.
    func dismissVaultOffer(in messageID: UUID) {
        guard let id = currentID else { return }
        update(messageID, in: id) { $0.vaultOffer = nil }
        save(id)
    }
}
