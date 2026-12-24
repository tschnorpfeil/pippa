import Foundation
import LocalAuthentication

/// One private detail, as everything but the unlocked Settings page knows it: its name and kind, never its value.
public struct VaultEntry: Identifiable, Sendable, Equatable {
    public static let maxLabel = 40, maxValue = 500
    public let id: UUID
    public var label: String
    public var kind: VaultKind
    public init(id: UUID = UUID(), label: String, kind: VaultKind) { self.id = id; self.label = label; self.kind = kind }
}

/// Where entries are kept. The app uses the Keychain; demo runs, pictures and checks use memory.
public protocol VaultStoring: Sendable {
    /// Reads no value.
    func entries() throws -> [VaultEntry]
    /// `nil`: gone, or the Keychain would have to ask the person first.
    func value(_ id: UUID) throws -> String?
    func save(_ entry: VaultEntry, value: String) throws
    func delete(_ id: UUID) throws
}

/// Pippa's Keychain items, through the store her API keys and PDF passwords use. Label and kind are attributes of the
/// item, so listing reads no value.
public struct KeychainVaultStore: VaultStoring {
    private let service: String
    public init(service: String = "de.pippa.vault") { self.service = service }

    public func entries() throws -> [VaultEntry] {
        try ModelCredentialStore.entries(service: service).map { VaultEntry(id: $0.id, label: $0.label, kind: VaultKind(rawValue: $0.kind) ?? .other) }
    }
    public func value(_ id: UUID) throws -> String? { try ModelCredentialStore.readWithoutPrompt(id, service: service) }
    public func save(_ entry: VaultEntry, value: String) throws {
        try ModelCredentialStore.save(value, for: entry.id, label: entry.label, kind: entry.kind.rawValue, service: service)
    }
    public func delete(_ id: UUID) throws { try ModelCredentialStore.delete(id, service: service) }
}

public final class MemoryVaultStore: VaultStoring, @unchecked Sendable {
    private let lock = NSLock()
    private var kept: [UUID: (entry: VaultEntry, value: String)] = [:]
    public init() {}
    public func entries() -> [VaultEntry] { lock.withLock { kept.values.map(\.entry) } }
    public func value(_ id: UUID) -> String? { lock.withLock { kept[id]?.value } }
    public func save(_ entry: VaultEntry, value: String) { lock.withLock { kept[entry.id] = (entry, value) } }
    public func delete(_ id: UUID) { lock.withLock { kept[id] = nil } }
}

/// Proof that the person at the Mac may see or use what is in the Vault.
public protocol VaultUnlocking: Sendable {
    /// `reason` completes macOS's sentence "Pippa is trying to …". Ends without a yes when its task is cancelled.
    func unlock(reason: String) async -> VaultUnlockOutcome
}

public enum VaultUnlockOutcome: Sendable, Equatable {
    case unlocked, cancelled
    /// The Mac's account has no password, so nothing can be proven.
    case noPassword
}

/// Touch ID, Apple Watch or the Mac's password, asked by macOS itself.
public struct SystemVaultUnlock: VaultUnlocking {
    public init() {}
    private struct Context: @unchecked Sendable { let it = LAContext() }

    public func unlock(reason: String) async -> VaultUnlockOutcome {
        let context = Context()
        var problem: NSError?
        guard context.it.canEvaluatePolicy(.deviceOwnerAuthentication, error: &problem) else {
            return problem?.code == LAError.passcodeNotSet.rawValue ? .noPassword : .cancelled
        }
        return await withTaskCancellationHandler {
            (try? await context.it.evaluatePolicy(.deviceOwnerAuthentication, localizedReason: reason)) == true ? .unlocked : .cancelled
        } onCancel: { context.it.invalidate() }
    }
}

/// For a Vault that holds only made-up entries: demo runs, pictures and checks never show a system dialog.
public struct NothingToUnlock: VaultUnlocking {
    public init() {}
    public func unlock(reason: String) async -> VaultUnlockOutcome { .unlocked }
}

/// The details a person keeps with Pippa to have them filled in, and the one filter that keeps complete numbers from every
/// AI (`VaultFilter`). `value(_:)` is for the unlocked Settings page and for a field after the person's yes, nothing else.
public final class Vault: @unchecked Sendable {
    /// The person's own. A check, a picture run and PIPPA_DEMO=1 never reach the Keychain or Touch ID.
    public static let shared = CheckHome.isActive || ProcessInfo.processInfo.environment["PIPPA_DEMO"] == "1"
        ? Vault(store: MemoryVaultStore(), unlock: NothingToUnlock()) : Vault(store: KeychainVaultStore(), unlock: SystemVaultUnlock())

    public let unlocker: any VaultUnlocking
    private let store: any VaultStoring
    private let lock = NSLock()
    /// Read once and after every change.
    private var filter: VaultFilter?
    /// The answer macOS last said yes for: one question per answer.
    private var unlockedTurn: UUID?

    public init(store: any VaultStoring, unlock: any VaultUnlocking) { self.store = store; unlocker = unlock }

    /// By label. Reads no value.
    public func entries() throws -> [VaultEntry] {
        do { return try store.entries().sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending } }
        catch { throw VaultProblem.storage }
    }

    public func value(_ id: UUID) throws -> String {
        let value: String?
        do { value = try store.value(id) } catch { throw VaultProblem.storage }
        guard let value else { throw VaultProblem.gone }
        return value
    }

    /// A new entry, or label, kind and value of the one with this `id`. Checked before anything is written.
    @discardableResult
    public func save(_ id: UUID? = nil, label: String, kind: VaultKind, value: String) throws -> VaultEntry {
        let kept = try entries(), others = kept.filter { $0.id != id }
        guard id == nil || kept.count > others.count else { throw VaultProblem.gone }
        let value = try kind.canonical(value)
        let entry = VaultEntry(id: id ?? UUID(), label: try Self.checked(label, value: value, others: others), kind: kind)
        defer { lock.withLock { filter = nil } }
        do { try store.save(entry, value: value) } catch { throw VaultProblem.storage }
        return entry
    }

    public func delete(_ id: UUID) throws {
        defer { lock.withLock { filter = nil } }
        do { try store.delete(id) } catch { throw VaultProblem.storage }
    }

    /// A label the AI may see: short, on one line, unique, usable in `{{vault:…}}`, without a long number or the value.
    private static func checked(_ raw: String, value: String, others: [VaultEntry]) throws -> String {
        let label = raw.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !label.isEmpty else { throw VaultProblem.emptyLabel }
        guard label.count <= VaultEntry.maxLabel else { throw VaultProblem.labelTooLong }
        guard !label.contains(where: { "{}[]<>\"\\".contains($0) }), BrowserWords.visible(label) == label else { throw VaultProblem.labelCharacters }
        guard !others.contains(where: { same($0.label, label) }) else { throw VaultProblem.labelTaken }
        let digits = VaultFilter.plain(label).count { (48...57).contains($0) }
        guard digits < 6, VaultFilter(numbers: [.init(label: "", plain: VaultFilter.plain(value))]).clean([label], named: false) == [label] else { throw VaultProblem.labelHoldsNumber }
        return label
    }

    static func same(_ a: String, _ b: String) -> Bool {
        a.compare(b, options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]) == .orderedSame
    }

    /// Touch ID or the password, once per answer; without an answer every time.
    func unlock(turn: UUID?, reason: String) async -> VaultUnlockOutcome {
        if let turn, lock.withLock({ unlockedTurn }) == turn { return .unlocked }
        let outcome = await unlocker.unlock(reason: reason)
        if let turn, outcome == .unlocked { lock.withLock { unlockedTurn = turn } }
        return outcome
    }

    // MARK: What an AI may read

    /// Stands for a text while the Keychain doesn't answer: then nobody knows what is in it.
    static let withheld = "[not passed on: Pippa’s Vault can’t be read right now]"

    /// `named`: the replacement says which entry it was. An online AI without Mac access doesn't learn the names.
    public func clean(_ text: String, named: Bool = true) -> String { clean([text], named: named)[0] }

    /// Texts that belong together, in this order.
    public func clean(_ texts: [String], named: Bool = true) -> [String] {
        guard let filter = current() else { return withheld(texts) }
        return filter.numbers.isEmpty ? texts : filter.clean(texts, named: named)
    }

    /// The same for texts of a website, which must not learn anything from what is missing (`VaultFilter.page`).
    func cleanPage(_ texts: [String]) -> [String] {
        guard let filter = current() else { return withheld(texts) }
        return filter.page(texts)
    }

    private func withheld(_ texts: [String]) -> [String] { texts.map { $0.contains(where: \.isNumber) && VaultFilter.plain($0).count >= 8 ? Self.withheld : $0 } }

    /// Every text and number in a JSON value, the names of its fields included.
    func clean(json value: Any, named: Bool = true) -> Any {
        switch value {
        case let text as String: return clean(text, named: named)
        case let list as [String]: return clean(list, named: named)
        case let list as [Any]: return list.map { clean(json: $0, named: named) }
        case let object as [String: Any]:
            return Dictionary(object.map { (clean($0.key, named: named), clean(json: $0.value, named: named)) }) { $1 }
        case let number as NSNumber where CFGetTypeID(number) != CFBooleanGetTypeID():
            let text = number.stringValue, cleaned = clean(text, named: named)
            return cleaned == text ? number : cleaned
        default: return value
        }
    }

    /// Whether anything has to be taken out of what an AI reads. An unreadable Vault counts.
    var hasNumbers: Bool { current()?.numbers.isEmpty != true }

    private func current() -> VaultFilter? {
        lock.withLock {
            if let filter { return filter }
            guard let entries = try? store.entries() else { return nil }
            var numbers: [VaultFilter.Number] = [], looks: [VaultFilter.Look] = []
            for entry in entries {
                guard let value = try? store.value(entry.id) else { return nil }
                guard entry.kind.isFiltered(value) else { continue }
                numbers.append(.init(label: entry.label, plain: VaultFilter.plain(value)))
                for text in [value] + entry.kind.numbers(in: value) where !looks.contains(.init(text)) { looks.append(.init(text)) }
            }
            filter = VaultFilter(numbers: numbers, looks: looks)
            return filter
        }
    }
}
