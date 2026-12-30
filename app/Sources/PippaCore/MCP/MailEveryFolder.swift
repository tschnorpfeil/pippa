import Foundation

// `mail_search` with a search word looks into every folder of an account, not only the inbox: Archive, Sent, the
// person's own folders, Trash and Junk too. Mail is asked in one pass per account (`searchFolders`).

/// A folder a mail was found in, and whether it is the account's Inbox, Sent or Drafts.
struct MailPlace: Sendable, Equatable, Hashable {
    var path: [String]
    var kind: MailBoxKind?
}

/// A folder the search left out. Never "nothing there".
public struct MailFolderSkip: Sendable, Equatable {
    public enum Reason: String, Sendable { case tooLarge = "too_large", slow, failed, firstOnly = "first_only" }
    public var path: [String]
    public var reason: Reason
    public var count: Int?
    public init(path: [String], reason: Reason, count: Int? = nil) { self.path = path; self.reason = reason; self.count = count }
}

/// What one pass over an account's folders found.
public struct MailFolderMatches: Sendable {
    public struct Folder: Sendable {
        public var path: [String]
        public var role: MailFolderRole?
        public var mails: [MailSearchCandidate]
        /// Such as All Mail, which holds a copy of what other folders hold: they name a mail's place first.
        public var isLarge: Bool
        public init(path: [String], role: MailFolderRole?, mails: [MailSearchCandidate], isLarge: Bool = false) { self.path = path; self.role = role; self.mails = mails; self.isLarge = isLarge }
    }
    public var folders: [Folder]
    public var notSearched: [MailFolderSkip]
    /// Mail did not name every folder.
    public var unlisted: Bool
    public init(folders: [Folder], notSearched: [MailFolderSkip] = [], unlisted: Bool = false) {
        self.folders = folders; self.notSearched = notSearched; self.unlisted = unlisted
    }
}

enum MailEveryFolder {
    /// Mail searches 11,000 mails in about a second but needs over a minute for 64,000 (Gmail's All Mail), and answers
    /// nothing else meanwhile. A larger folder is searched by its headers instead (`MailHeaderCache`: some 20 seconds the
    /// first time; later 3, plus up to 25 for the Message-IDs of `largeMatches` matches).
    static let largestFolder = 20_000
    /// Seconds for one question about one folder, and for all folders of one account.
    static let folderTimeout = 20, accountBound = 60
    /// Seconds after which no further large folder is started.
    static let largeBound: Duration = .seconds(100)
    static let largeMatches = 500

    /// Each mail once, where it comes first: Inbox, own folders and Archive, Sent, Drafts, a very large folder, Trash, Junk. The same Mail id
    /// or Message-ID in a later folder is the same mail.
    static func unique(_ folders: [MailFolderMatches.Folder]) -> [MailSearchCandidate] {
        func rank(_ folder: MailFolderMatches.Folder) -> Int {
            let info = MailFolderInfo(path: folder.path, count: nil, role: folder.role)
            return switch MailFolderRole.refused(info, in: []) ?? folder.role {
            case .inbox: 0
            case nil: folder.isLarge ? 4 : 1
            case .sent, .outbox: 2
            case .drafts: 3
            case .trash: 5
            case .junk: 6
            }
        }
        var ids = Set<Int>(), messageIDs = Set<String>()
        return folders.enumerated().sorted { (rank($0.element), $0.offset) < (rank($1.element), $1.offset) }.flatMap { _, folder in
            let kind: MailBoxKind? = switch folder.role {
            case .inbox: .inbox
            case .sent: .sent
            case .drafts: .drafts
            default: nil
            }
            return folder.mails.compactMap { found -> MailSearchCandidate? in
                guard ids.insert(found.id).inserted else { return nil }
                if let id = found.messageID.flatMap(MailReplySource.canonicalMessageID), !messageIDs.insert(id).inserted { return nil }
                var mail = found
                mail.place = MailPlace(path: folder.path, kind: kind)
                return mail
            }
        }
    }

    private static let leftOutStart = "Not completely searched:", unlistedStart = "Mail did not list every folder of"
    private static let leftOutEnd = "The mail may be there: name these folders to the person and never say it does not exist."

    /// The `sentence` inside a result's `next`: a stopped search still names its folders.
    static func leftOut(in next: String) -> String? {
        guard let start = next.range(of: leftOutStart) ?? next.range(of: unlistedStart),
              let end = next.range(of: leftOutEnd, range: start.lowerBound..<next.endIndex) else { return nil }
        return String(next[start.lowerBound..<end.upperBound])
    }

    /// The left-out folders in the model's words, at most five by name. `nil`: every folder was searched.
    static func sentence(_ coverage: [MailAccountCoverage]) -> String? {
        let left = coverage.flatMap { c in c.notSearched.map { (c.label, $0) } }
        var parts: [String] = []
        if !left.isEmpty {
            let named = left.prefix(5).map { label, skip in
                let why = switch skip.reason {
                case .slow, .tooLarge: "Mail did not answer in time"
                case .failed: "Mail could not read it"
                case .firstOnly: "only its first \(largeMatches) matches were read; use a narrower query"
                }
                return "\(label): \(PippaMCPTools.clip(skip.path.joined(separator: "/"), 60, bytes: 90)) (\(why))"
            }
            parts.append("\(leftOutStart) \(named.joined(separator: "; "))\(left.count > 5 ? "; and \(left.count - 5) more" : "").")
        }
        let unlisted = coverage.filter(\.foldersUnlisted).map(\.label)
        if !unlisted.isEmpty { parts.append("\(unlistedStart) \(unlisted.prefix(3).joined(separator: ", ")).") }
        guard !parts.isEmpty else { return nil }
        return parts.joined(separator: " ") + " " + leftOutEnd
    }
}
