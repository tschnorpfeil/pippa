import CoreServices
import Foundation

/// Files by name from Spotlight's index, for "@": no file or folder is opened, so macOS asks nothing.
public enum FileNameSearch {
    public struct Found: Sendable, Equatable {
        public var url: URL
        /// Last opened, as Spotlight knows it.
        public var used: Date?
        public init(url: URL, used: Date?) { self.url = url; self.used = used }
    }

    /// Files and folders in the person's home folder whose name has every word, the best and latest first.
    public static func find(_ text: String, limit: Int = 8) async -> [Found] {
        let query = SearchQuery(text)
        guard let expression = expression(text) else { return [] }
        let found = await Task.detached(priority: .userInitiated) { run(expression) }.value
        return found.compactMap { item in
            SearchEntry(id: "", title: item.url.lastPathComponent, recent: item.used).score(query).map { (item, $0) }
        }.sorted { $0.1 > $1.1 }.prefix(limit).map(\.0)
    }

    /// `nil` when there is too little to search for. Quotes and wildcards the person typed are letters, never syntax.
    static func expression(_ text: String) -> String? {
        let words = text.split { !$0.isLetter && !$0.isNumber }.map(String.init).prefix(6)
        guard words.contains(where: { $0.count >= 2 }) else { return nil }
        return words.map { word in
            // Spotlight takes ü for u by itself, but not ue for ü.
            let umlaut = [("ae", "ä"), ("oe", "ö"), ("ue", "ü")].reduce(word.lowercased()) { $0.replacingOccurrences(of: $1.0, with: $1.1) }
            let ways = umlaut == word.lowercased() ? [word] : [word, umlaut]
            return "(" + ways.map { "kMDItemFSName == \"*\($0)*\"cd" }.joined(separator: " || ") + ")"
        }.joined(separator: " && ")
    }

    private static func run(_ expression: String) -> [Found] {
        guard let query = MDQueryCreate(kCFAllocatorDefault, expression as CFString, nil, nil) else { return [] }
        MDQuerySetSearchScope(query, [kMDQueryScopeHome] as CFArray, 0)
        MDQuerySetMaxCount(query, 400)
        guard MDQueryExecute(query, CFOptionFlags(kMDQuerySynchronous.rawValue)) else { return [] }
        return (0..<MDQueryGetResultCount(query)).compactMap { index in
            guard let raw = MDQueryGetResultAtIndex(query, index) else { return nil }
            let item = Unmanaged<MDItem>.fromOpaque(raw).takeUnretainedValue()
            guard let path = MDItemCopyAttribute(item, kMDItemPath) as? String, offers(path) else { return nil }
            return Found(url: URL(fileURLWithPath: path), used: MDItemCopyAttribute(item, kMDItemLastUsedDate) as? Date)
        }
    }

    /// Not the insides of apps, projects and the Library.
    static func offers(_ path: String) -> Bool {
        let parts = path.split(separator: "/")
        return !parts.contains { $0.hasPrefix(".") || $0 == "Library" || $0 == "node_modules" }
            && !parts.dropLast().contains { $0.hasSuffix(".app") || $0.hasSuffix(".bundle") || $0.hasSuffix(".framework") }
    }
}
