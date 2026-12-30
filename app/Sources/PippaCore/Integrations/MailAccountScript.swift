import Foundation

/// Mail's inboxes one account at a time, read only. Each step is its own Apple Event with its own timeout, so one slow or
/// refused account is reported as that account's problem and never as an empty inbox, and Stop works between accounts.
///
/// The top-level `inbox` lists one child mailbox per account inbox (`mailboxes of inbox`), and `id of account` is Mail's
/// stable account identifier (Mail.sdef: "The unique identifier of the account"). Confirmed on a Mac with three accounts
/// by a metadata-only run (account ids, inbox children and their names; no message read). Reading messages per account is
/// checked against the scripting dictionary and with synthetic stand-ins only.
/// Timeouts and refused access are never swallowed: a step that cannot ask Mail reports why, never "gone" or empty.
enum MailAccountScript {
    /// The real Mail, through Apple Events: one short step per call on the AppleScript queue.
    struct Live: MailAccountReading {
        func inboxAccounts() async throws -> [MailAccountInfo] {
            try await run("accountInboxes", { [] }) { try MailAccountParse.accounts($0) }
        }

        func candidates(account: String, query: String, unread: Bool) async throws -> [MailSearchCandidate] {
            try await candidates(account: account, query: query, readStatus: unread ? .unread : .all, mailbox: .inbox)
        }

        func candidates(account: String, query: String, readStatus: MailReadStatus, mailbox: MailBoxKind) async throws -> [MailSearchCandidate] {
            try await run("accountCandidates", {
                [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(string: query), NSAppleEventDescriptor(string: readStatus.rawValue),
                 NSAppleEventDescriptor(string: mailbox.rawValue)]
            }) { try MailSearchFlow.parseCandidates($0) }
        }

        func everyFolder(account: String, query: String, readStatus: MailReadStatus) async throws -> MailFolderMatches {
            try await run("searchFolders", {
                [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(string: query), NSAppleEventDescriptor(string: readStatus.rawValue)]
                    + [MailEveryFolder.largestFolder, MailEveryFolder.folderTimeout, MailEveryFolder.accountBound].map { NSAppleEventDescriptor(int32: Int32($0)) }
            }) { try MailAccountParse.everyFolder($0) }
        }

        func largeCandidates(account: String, query: String, readStatus: MailReadStatus, folder: [String]) async throws -> [MailSearchCandidate] {
            let found = try await MailHeaderCache.shared.search(self, account: account, folder: folder, query: query, readStatus: readStatus, limit: MailEveryFolder.largeMatches)
            let messageIDs = try await messageIDs(account: account, ids: found.map(\.id), folder: folder)
            return zip(found, messageIDs).map { MailSearchCandidate(id: $0.id, date: $0.row.date, messageID: $1.isEmpty ? nil : $1) }
        }

        func messageIDs(account: String, ids: [Int], folder: [String]) async throws -> [String] {
            guard !ids.isEmpty else { return [] }
            return try await run("folderMessageIDs", {
                let list = NSAppleEventDescriptor.list()
                for (i, id) in ids.enumerated() { list.insert(NSAppleEventDescriptor(int32: Int32(id)), at: i + 1) }
                return [NSAppleEventDescriptor(string: account), MailMoveParse.list(folder), list]
            }) { reply in
                guard reply.numberOfItems == ids.count else { throw MailAccountProblem.failed }
                return AppleEvents.strings(reply)
            }
        }

        func columns(_ wanted: [MailColumns.Name], account: String, folder: [String]) async throws -> MailColumns {
            try await run("folderColumns", { [NSAppleEventDescriptor(string: account), MailMoveParse.list(folder), MailMoveParse.list(wanted.map(\.rawValue))] }) { reply in
                let lists = AppleEvents.items(reply)
                guard lists.count == wanted.count else { throw MailAccountProblem.failed }
                var columns = MailColumns()
                for (name, list) in zip(wanted, lists) {
                    let values = AppleEvents.items(list)
                    switch name {
                    case .id: columns.ids = try values.map(MailSearchFlow.mailID)
                    case .sender: columns.senders = values.map { $0.stringValue ?? "" }
                    case .subject: columns.subjects = values.map { $0.stringValue ?? "" }
                    case .date: columns.dates = try values.map(MailSearchFlow.parseOptionalDate)
                    case .read: columns.read = values.map(\.booleanValue)
                    }
                }
                return columns
            }
        }

        func waiting(account: String, since cutoff: Date) async throws -> MailWaitingInput {
            let seconds = Int32(max(0, min(-cutoff.timeIntervalSinceNow, 365 * 86_400)))
            return try await run("accountWaiting", { [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(int32: seconds)] }) {
                try MailAccountParse.waiting($0)
            }
        }

        func rows(account: String, ids: [Int]) async throws -> [MailSearchRow] {
            try await rows(account: account, ids: ids, mailbox: .inbox)
        }

        func rows(account: String, ids: [Int], mailbox: MailBoxKind) async throws -> [MailSearchRow] {
            try await rows(account: account, ids: ids, mailbox: mailbox, headerOnly: false)
        }

        func rows(account: String, ids: [Int], mailbox: MailBoxKind, headerOnly: Bool) async throws -> [MailSearchRow] {
            try await rows(account: account, ids: ids, headerOnly: headerOnly) { NSAppleEventDescriptor(string: mailbox.rawValue) }
        }

        func rows(account: String, ids: [Int], folder: [String], headerOnly: Bool) async throws -> [MailSearchRow] {
            try await rows(account: account, ids: ids, headerOnly: headerOnly) { MailMoveParse.list(folder) }
        }

        private func rows(account: String, ids: [Int], headerOnly: Bool, place: @escaping @Sendable () -> NSAppleEventDescriptor) async throws -> [MailSearchRow] {
            try await run("accountRows", {
                let list = NSAppleEventDescriptor.list()
                for (i, id) in ids.enumerated() { list.insert(NSAppleEventDescriptor(int32: Int32(id)), at: i + 1) }
                return [NSAppleEventDescriptor(string: account), list, place(), NSAppleEventDescriptor(boolean: headerOnly)]
            }) { try MailSearchFlow.parseRows($0, expecting: ids.count, identity: true) }
        }

        func message(account: String, mailID: Int, messageID: String, path: [String]) async throws -> MailInboxMessage? {
            try await message(account: account, mailID: mailID, messageID: messageID, path: path, mailbox: .inbox)
        }

        func message(account: String, mailID: Int, messageID: String, path: [String], mailbox: MailBoxKind) async throws -> MailInboxMessage? {
            try await message(account: account, mailID: mailID, messageID: messageID, path: path) { NSAppleEventDescriptor(string: mailbox.rawValue) }
        }

        func message(account: String, mailID: Int, messageID: String, path: [String], folder: [String]) async throws -> MailInboxMessage? {
            try await message(account: account, mailID: mailID, messageID: messageID, path: path) { MailMoveParse.list(folder) }
        }

        private func message(account: String, mailID: Int, messageID: String, path: [String],
                             place: @escaping @Sendable () -> NSAppleEventDescriptor) async throws -> MailInboxMessage? {
            guard !messageID.isEmpty else { return nil }
            return try await run("accountMessage", {
                [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(int32: Int32(mailID)),
                 NSAppleEventDescriptor(string: messageID), MailMoveParse.list(path), place()]
            }) { try MailAccountParse.message($0) }
        }

        func threadActivity(account: String, messageID: String, subject: String, since: Date?) async throws -> MailThreadActivity? {
            let core = MailThreadMatch.core(subject)
            let boxes = try await run("accountThreadCandidates", {
                [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(string: core)]
            }) { try MailAccountParse.threadCandidates($0) }
            let sentPick = MailThreadMatch.selectCandidates(all: boxes.sent.all, coreMatches: boxes.sent.coreIDs, since: since)
            let draftsPick = MailThreadMatch.selectCandidates(all: boxes.drafts.all, coreMatches: boxes.drafts.coreIDs, since: since)
            if sentPick.ids.isEmpty && draftsPick.ids.isEmpty {
                return MailThreadActivity(sentReply: false, draft: false, sentComplete: sentPick.complete, draftsComplete: draftsPick.complete)
            }
            return try await run("accountThreadHeaders", {
                func idList(_ ids: [Int]) -> NSAppleEventDescriptor {
                    let list = NSAppleEventDescriptor.list()
                    for (i, id) in ids.enumerated() { list.insert(NSAppleEventDescriptor(int32: Int32(id)), at: i + 1) }
                    return list
                }
                return [NSAppleEventDescriptor(string: account), idList(sentPick.ids), idList(draftsPick.ids)]
            }) {
                try MailAccountParse.threadHeaders($0, messageID: messageID,
                                                   expecting: (sentPick.ids.count, draftsPick.ids.count),
                                                   complete: (sentPick.complete, draftsPick.complete))
            }
        }

        /// Mail ids that arrived in the account's inbox since `cutoff`. `place` counts from 1 in `inboxAccounts`.
        func arrivedIDs(account: String, place: Int, since cutoff: Date) async throws -> [Int] {
            let seconds = Int32(max(0, min(-cutoff.timeIntervalSinceNow, 365 * 86_400)))
            return try await run("arrivedIDs", {
                [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(int32: Int32(place)), NSAppleEventDescriptor(int32: seconds)]
            }) { try MailSearchFlow.parseIDs($0) }
        }

        /// One mail of that inbox as it arrived; `nil` when it is no longer there.
        func arrivedMail(account: String, place: Int, mailID: Int) async throws -> ArrivedMail? {
            let read = try await run("arrivedMail", {
                [NSAppleEventDescriptor(string: account), NSAppleEventDescriptor(int32: Int32(place)), NSAppleEventDescriptor(int32: Int32(mailID)),
                 NSAppleEventDescriptor(int32: Int32(ArrivedMail.largest))]
            }) { try MailAccountParse.arrivedMail($0) }
            return read.map { ArrivedMail(messageID: $0.messageID, size: $0.size, replied: $0.replied, source: $0.source.map(MailParser.bytes)) }
        }

        /// One step: descriptors are built and read on the AppleScript queue, only Swift values leave it. `mutation`: the
        /// write lease is dispatched right before the Apple Event (`AppleEvents.call`), and once it was sent its answer
        /// is returned even when the caller was cancelled meanwhile: what Mail did must reach the read-back.
        func run<T: Sendable>(_ handler: String, mutation: Bool = false, _ args: @escaping @Sendable () -> [NSAppleEventDescriptor],
                              _ parse: @escaping @Sendable (NSAppleEventDescriptor) throws -> T) async throws -> T {
            try Task.checkCancellation()
            guard AppleEvents.isRunning(.mail) else { throw PippaError.appNotOpen(Integration.mail.appName) }
            let value = try await AppleEvents.perform {
                // It may have quit while this waited in line, and a script would open it again.
                guard AppleEvents.isRunning(.mail) else { throw PippaError.appNotOpen(Integration.mail.appName) }
                return try parse(try MailAccountParse.payload(try AppleEvents.call(MailAccountScript.source, handler: handler, args(), app: .mail, mutation: mutation)))
            }
            if !mutation { try Task.checkCancellation() }
            return value
        }
    }
}

extension MailAccountScript.Live: MailHeaderSource {}

/// One new mail for the background check (`MailTriage`).
public struct ArrivedMail: Sendable {
    /// Bytes; the source of a larger mail is not read.
    static let largest = 10_000_000
    public var messageID: String
    public var size: Int
    /// Mail's own "was replied to".
    public var replied: Bool
    /// `nil` above `largest`.
    public var source: Data?
    public init(messageID: String, size: Int, replied: Bool, source: Data?) {
        self.messageID = messageID; self.size = size; self.replied = replied; self.source = source
    }
}

/// Strict reading of the per-account answers: `{"ok", payload}`, or one word for what went wrong.
public enum MailAccountParse {
    public static func payload(_ reply: NSAppleEventDescriptor) throws -> NSAppleEventDescriptor {
        guard reply.descriptorType == typeAEList, reply.numberOfItems >= 1, let head = reply.atIndex(1)?.stringValue else {
            throw MailAccountProblem.failed
        }
        switch head {
        case "ok":
            guard reply.numberOfItems == 2, let payload = reply.atIndex(2), payload.descriptorType == typeAEList else { throw MailAccountProblem.failed }
            return payload
        case "timeout": throw MailAccountProblem.timeout
        case "closed": throw PippaError.appNotOpen(Integration.mail.appName)
        case "denied": throw PippaError.accessDenied(Integration.mail.appName)
        case "nobox": throw MailMoveProblem.noFolder
        default: throw MailAccountProblem.failed
        }
    }

    /// `{}` (gone) or `{messageInfo, {acctID, {box, …}}}`; anything else fails.
    public static func message(_ payload: NSAppleEventDescriptor) throws -> MailInboxMessage? {
        if payload.numberOfItems == 0 { return nil }
        guard payload.numberOfItems == 2, let info = payload.atIndex(1), let ident = payload.atIndex(2), info.descriptorType == typeAEList,
              ident.descriptorType == typeAEList, ident.numberOfItems == 2, let account = ident.atIndex(1)?.stringValue,
              let pathList = ident.atIndex(2), pathList.descriptorType == typeAEList, let message = MailScript.message(info) else { throw MailAccountProblem.failed }
        let path = try AppleEvents.items(pathList).map { part -> String in
            guard part.descriptorType != typeAEList, let name = part.stringValue else { throw MailAccountProblem.failed }
            return name
        }
        return MailInboxMessage(message: message, accountID: account.trimmingCharacters(in: .whitespacesAndNewlines), path: path)
    }

    /// `{}` (gone) or `{Message-ID, size, replied, source read, source}`.
    static func arrivedMail(_ payload: NSAppleEventDescriptor) throws -> (messageID: String, size: Int, replied: Bool, source: String?)? {
        if payload.numberOfItems == 0 { return nil }
        guard payload.numberOfItems == 5, let messageID = payload.atIndex(1)?.stringValue, let size = payload.atIndex(2)?.int32Value,
              let replied = payload.atIndex(3), let isRead = payload.atIndex(4), let source = payload.atIndex(5)?.stringValue else { throw MailAccountProblem.failed }
        return (messageID, Int(size), replied.booleanValue, isRead.booleanValue ? source : nil)
    }

    /// `{{{path, role, ids, dates, Message-IDs}, …}, {{path, reason, count}, …}, unnamed}`.
    static func everyFolder(_ payload: NSAppleEventDescriptor) throws -> MailFolderMatches {
        guard payload.numberOfItems == 3, let hits = payload.atIndex(1), hits.descriptorType == typeAEList,
              let skipped = payload.atIndex(2), skipped.descriptorType == typeAEList, let unnamed = payload.atIndex(3) else { throw MailAccountProblem.failed }
        func path(_ list: NSAppleEventDescriptor?) throws -> [String] {
            guard let list, list.descriptorType == typeAEList else { throw MailAccountProblem.failed }
            let names = AppleEvents.strings(list)
            guard !names.isEmpty, names.count == list.numberOfItems else { throw MailAccountProblem.failed }
            return names
        }
        return MailFolderMatches(
            folders: try AppleEvents.items(hits).map { entry in
                guard entry.descriptorType == typeAEList, entry.numberOfItems == 5, let ids = entry.atIndex(3), let dates = entry.atIndex(4),
                      let messageIDs = entry.atIndex(5) else { throw MailAccountProblem.failed }
                let columns = NSAppleEventDescriptor.list()
                for (i, column) in [ids, dates, messageIDs].enumerated() { columns.insert(column, at: i + 1) }
                return MailFolderMatches.Folder(path: try path(entry.atIndex(1)), role: entry.atIndex(2)?.stringValue.flatMap(MailFolderRole.init(rawValue:)),
                                                mails: try MailSearchFlow.parseCandidates(columns))
            },
            notSearched: try AppleEvents.items(skipped).map { entry in
                guard entry.descriptorType == typeAEList, entry.numberOfItems == 3, let reason = entry.atIndex(2)?.stringValue.flatMap(MailFolderSkip.Reason.init(rawValue:)),
                      let count = entry.atIndex(3)?.int32Value else { throw MailAccountProblem.failed }
                return MailFolderSkip(path: try path(entry.atIndex(1)), reason: reason, count: count < 0 ? nil : Int(count))
            },
            unlisted: unnamed.int32Value > 0)
    }

    /// `{{ids, subjects, senders, dates, replied}, {subjects, dates}, sentRead}`, each list one value per mail.
    public static func waiting(_ payload: NSAppleEventDescriptor) throws -> MailWaitingInput {
        func columns(_ entry: NSAppleEventDescriptor?, _ count: Int) throws -> [[NSAppleEventDescriptor]] {
            guard let entry, entry.descriptorType == typeAEList, entry.numberOfItems == count else { throw MailAccountProblem.failed }
            let lists = try AppleEvents.items(entry).map { list -> [NSAppleEventDescriptor] in
                guard list.descriptorType == typeAEList else { throw MailAccountProblem.failed }
                return AppleEvents.items(list)
            }
            // One Apple Event per property: a mail that arrived in between must not shift one column against another.
            guard lists.count == count, Set(lists.map(\.count)).count <= 1 else { throw MailAccountProblem.failed }
            return lists
        }
        guard payload.numberOfItems == 3, let sentRead = payload.atIndex(3) else { throw MailAccountProblem.failed }
        let inbox = try columns(payload.atIndex(1), 5), sent = try columns(payload.atIndex(2), 2)
        do {
            let ids = try inbox[0].map(MailSearchFlow.mailID)
            guard Set(ids).count == ids.count else { throw MailAccountProblem.failed }
            return MailWaitingInput(
                inbox: try ids.indices.map { i in
                    MailWaitingInput.Mail(id: ids[i], subject: inbox[1][i].stringValue ?? "", sender: inbox[2][i].stringValue ?? "",
                                          date: try MailSearchFlow.parseOptionalDate(inbox[3][i]), replied: inbox[4][i].booleanValue)
                },
                sent: sentRead.booleanValue ? try sent[0].indices.map { i in
                    MailWaitingInput.Sent(subject: sent[0][i].stringValue ?? "", date: try MailSearchFlow.parseOptionalDate(sent[1][i]))
                } : nil)
        } catch { throw MailAccountProblem.failed }
    }

    /// `{sent, drafts}`, each `{candidatesReply, coreIDs}`.
    public static func threadCandidates(_ payload: NSAppleEventDescriptor) throws
        -> (sent: (all: [MailSearchCandidate], coreIDs: Set<Int>), drafts: (all: [MailSearchCandidate], coreIDs: Set<Int>)) {
        guard payload.numberOfItems == 2 else { throw MailAccountProblem.failed }
        let parsed = try AppleEvents.items(payload).map { entry -> (all: [MailSearchCandidate], coreIDs: Set<Int>) in
            guard entry.descriptorType == typeAEList, entry.numberOfItems == 2,
                  let candidates = entry.atIndex(1), let coreList = entry.atIndex(2) else { throw MailAccountProblem.failed }
            do {
                let all = try MailSearchFlow.parseCandidates(candidates)
                guard Set(all.map(\.id)).count == all.count else { throw MailAccountProblem.failed }
                return (all, Set(try MailSearchFlow.parseIDs(coreList)))
            } catch {
                throw MailAccountProblem.failed
            }
        }
        return (parsed[0], parsed[1])
    }

    /// `{sent, drafts}`, each `{{headers, own Message-ID, headersComplete, ownComplete} or {}, …}`.
    public static func threadHeaders(_ payload: NSAppleEventDescriptor, messageID: String,
                                     expecting: (Int, Int), complete: (Bool, Bool)) throws -> MailThreadActivity {
        guard payload.numberOfItems == 2 else { throw MailAccountProblem.failed }
        let boolTypes: Set<DescType> = [typeBoolean, typeTrue, typeFalse]
        let counts = [expecting.0, expecting.1]
        let boxes = try zip(AppleEvents.items(payload), counts).map { box, expected -> (hit: Bool, allPresent: Bool) in
            guard box.descriptorType == typeAEList, box.numberOfItems == expected else { throw MailAccountProblem.failed }
            var hit = false
            var allPresent = true
            for entry in AppleEvents.items(box) {
                guard entry.descriptorType == typeAEList else { throw MailAccountProblem.failed }
                if entry.numberOfItems == 0 { allPresent = false; continue }
                guard entry.numberOfItems == 4,
                      entry.atIndex(1)?.descriptorType != typeAEList, let hdrs = entry.atIndex(1)?.stringValue,
                      entry.atIndex(2)?.descriptorType != typeAEList, let ownRaw = entry.atIndex(2)?.stringValue,
                      let hdrsFlag = entry.atIndex(3), boolTypes.contains(hdrsFlag.descriptorType),
                      let ownFlag = entry.atIndex(4), boolTypes.contains(ownFlag.descriptorType) else { throw MailAccountProblem.failed }
                let hdrsComplete = hdrsFlag.booleanValue
                let ownComplete = ownFlag.booleanValue
                if !hdrsComplete || !ownComplete { allPresent = false }
                let safeHdrs = hdrsComplete ? hdrs : MailThreadMatch.completeHeaderLines(hdrs)
                let canExcludeSelf = ownComplete || MailReplySource.capture(headers: Data(safeHdrs.utf8))?.messageID != nil
                if canExcludeSelf, MailThreadMatch.isConfirmedReply(headers: safeHdrs, ownMessageID: ownRaw, to: messageID) {
                    hit = true
                }
            }
            return (hit, allPresent)
        }
        return MailThreadActivity(sentReply: boxes[0].hit, draft: boxes[1].hit,
                                  sentComplete: complete.0 && boxes[0].allPresent,
                                  draftsComplete: complete.1 && boxes[1].allPresent)
    }

    /// `{{id, name}, …}`. An inbox whose account Mail could not name keeps an empty id: it is reported, never dropped.
    public static func accounts(_ payload: NSAppleEventDescriptor) throws -> [MailAccountInfo] {
        try AppleEvents.items(payload).map { entry in
            guard entry.descriptorType == typeAEList, entry.numberOfItems == 2,
                  let id = entry.atIndex(1)?.stringValue, let name = entry.atIndex(2)?.stringValue else { throw MailAccountProblem.failed }
            return MailAccountInfo(id: id.trimmingCharacters(in: .whitespacesAndNewlines), name: name)
        }
    }
}
