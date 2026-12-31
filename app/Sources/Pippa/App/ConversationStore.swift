import Foundation
import PiRPC
import PippaCore

/// The conversation files, read and written on one background queue: encoding and writing never hold up the window,
/// and saves land on disk in the order they were made (a later save of a conversation never loses to an earlier one).
///
/// Deleting moves a conversation and its Pi sessions into a folder of their own, one per deletion, and Undo moves them
/// back, also after Pippa was quit or crashed. From there they go to the Trash once Undo has passed.
///
/// An edited question uses the same folder: the Pi sessions that know the old one wait there until the new answer has begun.
final class ConversationStore: Sendable {
    private let folder: URL
    private let sessions: URL
    private let held: URL
    private let toTrash: @Sendable (URL) throws -> Void
    private let queue = DispatchQueue(label: "Pippa.conversations", qos: .utility)

    /// `trash`: where deleted files end up; checks use a folder of their own.
    init(folder: URL, sessions: URL, trash: @escaping @Sendable (URL) throws -> Void = { try FileManager.default.trashItem(at: $0, resultingItemURL: nil) }) {
        self.folder = folder; self.sessions = sessions
        held = folder.deletingLastPathComponent().appendingPathComponent("deleted-conversations", isDirectory: true)
        toTrash = trash
    }

    /// Called off the main actor (at launch). Every file that can be read counts; a missing folder is a first run. The
    /// folder or files that cannot be read are counted and logged, so they never pass for an empty history.
    func load() -> (conversations: [Conversation], unreadable: Int) {
        queue.sync {
            let files: [URL]
            do { files = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) }
            catch {
                if (error as NSError).code == NSFileReadNoSuchFileError { return ([], 0) }
                UserMessage.record(error, context: "gespraeche-ordner")
                return ([], 1)
            }
            let decoder = JSONDecoder()
            var conversations: [Conversation] = [], unreadable = 0
            for file in files where file.pathExtension == "json" {
                do { conversations.append(try decoder.decode(Conversation.self, from: Data(contentsOf: file))) }
                catch { unreadable += 1; UserMessage.record(error, context: "gespraech-lesen") }
            }
            return (conversations.sorted { $0.updated > $1.updated }, unreadable)
        }
    }

    /// `true`: it is on disk now.
    func saveNow(_ conversation: Conversation) async -> Bool {
        await withCheckedContinuation { done in queue.async { [self] in done.resume(returning: write(conversation)) } }
    }

    func save(_ conversation: Conversation) {
        queue.async { [self] in write(conversation) }
    }

    /// On the queue.
    @discardableResult
    private func write(_ conversation: Conversation) -> Bool {
        guard let data = try? JSONEncoder().encode(conversation) else { return false }
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return (try? data.write(to: folder.appendingPathComponent("\(conversation.id).json"), options: .atomic)) != nil
    }

    // MARK: An edited question

    /// Pi is to forget `question`, asked at `asked`, and all that followed: its sessions that know it wait beside deleted
    /// ones, under its name, and what stood before it takes their place. No Pi may hold them. `shownBefore`: how many
    /// questions above it have the same words. `false`: that could not be done, and every file is as it was.
    func holdSessions(of id: String, before question: UUID, asked: Date, text: String, shownBefore: Int) async -> Bool {
        await onQueue { [self] in
            // Left from a time they could not be moved back.
            let place = edited(question)
            if FileManager.default.fileExists(atPath: place.path) { settleEdited(question) }
            guard !FileManager.default.fileExists(atPath: place.path) else { return false }
            let all = PiSessionFiles.sessions(of: PippaPiLaunch.piSessionID(id), in: sessions)
            var beginnings: [URL: Data] = [:], known: Set<String> = []
            for file in all {
                // One that cannot be read may know the question.
                guard let data = try? Data(contentsOf: file.url) else { return false }
                let beginning = PiSessionFiles.beginning(of: data, before: asked, text: text, shownBefore: shownBefore)
                if beginning != nil { known.insert(file.id) }
                beginnings[file.url] = beginning ?? data
            }
            // Every file of such a session, so that what Pi adds to it can be told from what was there. The folder gets its
            // name once all are in it: before that, nothing has changed.
            let files = all.filter { known.contains($0.id) }, part = place.appendingPathExtension("part")
            guard !files.isEmpty else { return true }
            do {
                try FileManager.default.createDirectory(at: part, withIntermediateDirectories: true)
                for file in files { try FileManager.default.copyItem(at: file.url, to: part.appendingPathComponent(file.url.lastPathComponent)) }
                try FileManager.default.moveItem(at: part, to: place)
            } catch {
                UserMessage.record(error, context: "frage-ersetzen")
                try? FileManager.default.removeItem(at: place.deletingLastPathComponent())
                return false
            }
            do {
                for file in files {
                    if let beginning = beginnings[file.url], !beginning.isEmpty { try beginning.write(to: file.url, options: .atomic) } else { try FileManager.default.removeItem(at: file.url) }
                }
            } catch {
                UserMessage.record(error, context: "frage-ersetzen")
                returnEdited(question)
                return false
            }
            return true
        }
    }

    /// Nothing came of the new question: the old sessions are back, and what Pi wrote into them since is gone.
    func bringBackSessions(before question: UUID) async { await onQueue { [self] in returnEdited(question) } }

    /// The new answer has begun: the conversation is saved with it, and only then the sessions with the old question go. In
    /// that order one or the other is whole whenever Pippa ends.
    func save(_ conversation: Conversation, lettingGo question: UUID) {
        queue.async { [self] in
            if write(conversation) { try? FileManager.default.removeItem(at: edited(question).deletingLastPathComponent()) }
        }
    }

    private func edited(_ question: UUID) -> URL {
        held.appendingPathComponent(question.uuidString, isDirectory: true).appendingPathComponent("edited", isDirectory: true)
    }

    /// On the queue. `gone`: takes what Pi wrote since; what only repeats the beginning of an old session is not kept.
    private func returnEdited(_ question: UUID, gone: (URL) throws -> Void = { try FileManager.default.removeItem(at: $0) }) {
        let place = edited(question), files = Self.files(in: place), old = files.compactMap { try? Data(contentsOf: $0) }
        PiSessionFiles.trash(ids: files.compactMap(PiSessionFiles.id), in: sessions) { url in
            let data = try Data(contentsOf: url)
            if old.contains(where: { $0.starts(with: data) }) { try FileManager.default.removeItem(at: url) } else { try gone(url) }
        }
        for file in files { move(file, into: sessions) }
        if Self.files(in: place).isEmpty { try? FileManager.default.removeItem(at: place.deletingLastPathComponent()) }
    }

    /// At launch, on the queue. Sessions from before a replaced question are right only while the conversation on disk still
    /// shows that question and nothing asked since: Pippa ended before the new answer began. Otherwise the conversation has
    /// moved on without them, whatever kept them here, and they go to the Trash. A folder without its name yet was given up
    /// before anything changed.
    private func settleEdited(_ question: UUID) {
        let place = edited(question), ids = Self.files(in: place).compactMap(PiSessionFiles.id)
        let conversation = Self.files(in: folder).first { file in
            let id = PippaPiLaunch.piSessionID(file.deletingPathExtension().lastPathComponent)
            return file.pathExtension == "json" && ids.contains { $0 == id || $0.hasPrefix(id + "_") }
        }
        if let conversation {
            guard let saved = try? JSONDecoder().decode(Conversation.self, from: Data(contentsOf: conversation)) else { return }
            let made = (try? place.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast
            if saved.messages.contains(where: { $0.id == question }), !saved.messages.contains(where: { $0.asked.map { $0 > made } ?? false }) { return returnEdited(question, gone: toTrash) }
        }
        for file in Self.files(in: place) { try? toTrash(file) }
        if Self.files(in: place).isEmpty { try? FileManager.default.removeItem(at: place.deletingLastPathComponent()) }
    }

    // MARK: Deleting

    /// Takes the conversations out of the history and says which ones could not be moved: they are still there, so they
    /// are not deleted. It waits for the saves so far, so a late write never brings one back; moving is only a rename.
    func hold(_ ids: [String], as batch: UUID) -> Set<String> {
        queue.sync {
            let place = held.appendingPathComponent(batch.uuidString, isDirectory: true)
            return Set(ids.filter { id in
                let file = folder.appendingPathComponent("\(id).json")
                return FileManager.default.fileExists(atPath: file.path) && !move(file, into: place)
            })
        }
    }

    /// Their Pi sessions follow once no Pi has them open anymore.
    func holdSessions(_ ids: [String], as batch: UUID) async {
        await onQueue { [self] in
            let place = held.appendingPathComponent(batch.uuidString, isDirectory: true).appendingPathComponent("sessions", isDirectory: true)
            for id in ids {
                PiSessionFiles.trash(conversation: PippaPiLaunch.piSessionID(id), in: sessions) { url in
                    if !move(url, into: place) { throw CocoaError(.fileWriteUnknown) }
                }
            }
        }
    }

    /// Undo: the conversations are in the history again when this returns. `false`: something could not be moved back.
    func bringBack(_ batch: UUID) -> Bool {
        queue.sync {
            let place = held.appendingPathComponent(batch.uuidString, isDirectory: true)
            return Self.files(in: place).filter { !move($0, into: folder) }.isEmpty
        }
    }

    /// Their Pi sessions follow, also when the conversation was deleted once more by now: that deletion takes them next.
    func bringBackSessions(_ batch: UUID) async {
        await onQueue { [self] in returnSessions(from: held.appendingPathComponent(batch.uuidString, isDirectory: true)) { _ in true } }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }

    /// On the queue. An empty folder goes.
    private func returnSessions(from place: URL, where belongs: (URL) -> Bool) {
        let kept = place.appendingPathComponent("sessions", isDirectory: true)
        for file in Self.files(in: kept) where belongs(file) { move(file, into: sessions) }
        if Self.files(in: kept).isEmpty, Self.files(in: place).isEmpty { try? FileManager.default.removeItem(at: place) }
    }

    /// Undo has passed: into the Trash.
    func discard(_ batch: UUID) {
        queue.async { [self] in empty(held.appendingPathComponent(batch.uuidString, isDirectory: true)) }
    }

    struct Held: Sendable {
        var batch: UUID
        var age: TimeInterval
        var conversations: [Conversation]
    }

    /// At launch: what earlier runs deleted less than `limit` seconds ago, for its Undo, the latest last. What is older
    /// goes to the Trash. What an Undo brought back only in part is in the history again, and not deleted. Only the app
    /// itself calls this; another process (a check, `Pippa --ask`) must never end the window's Undo.
    func heldEarlier(limit: TimeInterval, now: Date = Date()) -> [Held] {
        queue.sync {
            var found: [Held] = []
            let history = Set(Self.files(in: folder).filter { $0.pathExtension == "json" }.map { PippaPiLaunch.piSessionID($0.deletingPathExtension().lastPathComponent) })
            for place in (try? FileManager.default.contentsOfDirectory(at: held, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
                // The folder was made for this one deletion.
                let made = (try? place.resourceValues(forKeys: [.creationDateKey]))?.creationDate
                guard let batch = UUID(uuidString: place.lastPathComponent) else { continue }
                if [edited(batch), edited(batch).appendingPathExtension("part")].contains(where: { FileManager.default.fileExists(atPath: $0.path) }) { settleEdited(batch); continue }
                // Pippa ended while an Undo was still bringing them back.
                returnSessions(from: place) { PiSessionFiles.belongs($0, to: history) }
                guard let made, now.timeIntervalSince(made) < limit else { empty(place); continue }
                let conversations = Self.files(in: place).filter { $0.pathExtension == "json" && !inHistory($0) }.compactMap { try? JSONDecoder().decode(Conversation.self, from: Data(contentsOf: $0)) }
                if !conversations.isEmpty { found.append(Held(batch: batch, age: max(0, now.timeIntervalSince(made)), conversations: conversations)) }
            }
            return found.sorted { $0.age > $1.age }
        }
    }

    /// Waits until every save and move so far is on disk (when Pippa quits).
    func flush() { queue.sync {} }

    private func inHistory(_ file: URL) -> Bool { FileManager.default.fileExists(atPath: folder.appendingPathComponent(file.lastPathComponent).path) }

    /// On the queue. What cannot go to the Trash stays where it is and is tried again at the next launch.
    private func empty(_ place: URL) {
        let conversations = Self.files(in: place).filter { $0.pathExtension == "json" }
        for file in conversations where !inHistory(file) {
            // A quit right after deleting can leave the Pi sessions in their folder.
            PiSessionFiles.trash(conversation: PippaPiLaunch.piSessionID(file.deletingPathExtension().lastPathComponent), in: sessions, trash: toTrash)
        }
        let kept = place.appendingPathComponent("sessions", isDirectory: true)
        for file in Self.files(in: kept) + conversations { try? toTrash(file) }
        if Self.files(in: kept).isEmpty, Self.files(in: place).isEmpty { try? FileManager.default.removeItem(at: place) }
    }

    /// Never over a file that is there.
    @discardableResult
    private func move(_ file: URL, into place: URL) -> Bool {
        do {
            try FileManager.default.createDirectory(at: place, withIntermediateDirectories: true)
            try FileManager.default.moveItem(at: file, to: place.appendingPathComponent(file.lastPathComponent))
            return true
        } catch {
            UserMessage.record(error, context: "gespraech-loeschen")
            return false
        }
    }

    private static func files(in place: URL) -> [URL] {
        ((try? FileManager.default.contentsOfDirectory(at: place, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles)) ?? [])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) != true }
    }
}
