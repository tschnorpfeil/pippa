import CryptoKit
import Foundation

/// Reads and updates Pippa's plain-text `memory.md` file (`- fact` per line), matching `runtime/pippa-tools/pippa-memory.ts`.
public enum PersonalMemoryStore {
    public static let maxEntries = 30

    /// Names a fact without repeating it, the same way as `factDigest` in `pippa-memory.ts`.
    public static func digest(_ fact: String) -> String {
        String(SHA256.hash(data: Data(fact.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16))
    }

    /// Parses `- fact` lines from `memory.md`, returning empty if the file does not exist yet.
    public static func load(from url: URL) -> [String] {
        guard let raw = try? String(contentsOf: url, encoding: .utf8) else { return [] }
        return parse(raw)
    }

    /// Parses raw markdown lines matching `pippa-memory.ts`'s `^- (.+)$` convention.
    public static func parse(_ raw: String) -> [String] {
        raw.split(whereSeparator: \.isNewline).compactMap { line -> String? in
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            guard trimmed.hasPrefix("- ") else { return nil }
            let fact = String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespaces)
            return fact.isEmpty ? nil : fact
        }
    }

    /// Writes `facts` atomically with `0o600` permissions (matching `pippa-memory.ts:98-103`).
    public static func save(_ facts: [String], to url: URL) throws {
        let cleaned = facts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let fm = FileManager.default
        if cleaned.isEmpty {
            if fm.fileExists(atPath: url.path) {
                try fm.removeItem(at: url)
            }
            return
        }
        let dir = url.deletingLastPathComponent()
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let body = cleaned.prefix(maxEntries).map { "- \($0)" }.joined(separator: "\n") + "\n"
        let temp = dir.appendingPathComponent(".\(url.lastPathComponent).tmp-\(UUID().uuidString)")
        let data = Data(body.utf8)
        let created = fm.createFile(atPath: temp.path, contents: data, attributes: [.posixPermissions: 0o600])
        guard created else {
            throw CocoaError(.fileWriteUnknown)
        }
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: temp.path)
        do {
            _ = try fm.replaceItemAt(url, withItemAt: temp)
        } catch {
            try? fm.removeItem(at: temp)
            throw error
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }

    /// Removes the fact at `index` and returns the remaining facts.
    @discardableResult
    public static func remove(at index: Int, in url: URL) throws -> [String] {
        var facts = load(from: url)
        guard facts.indices.contains(index) else { return facts }
        facts.remove(at: index)
        try save(facts, to: url)
        return facts
    }

    /// Removes the first exact matching `fact` and returns the remaining facts.
    @discardableResult
    public static func remove(fact: String, in url: URL) throws -> [String] {
        var facts = load(from: url)
        guard let index = facts.firstIndex(of: fact) else { return facts }
        facts.remove(at: index)
        try save(facts, to: url)
        return facts
    }

    /// Forgets every saved personal fact by removing `memory.md`.
    public static func clear(at url: URL) throws {
        try save([], to: url)
    }
}
