import Foundation
import PiRPC
import PippaCore

/// The conversation files, read and written on one background queue: encoding and writing never hold up the window,
/// and saves land on disk in the order they were made (a later save of a conversation never loses to an earlier one).
///
/// Deleting moves a conversation and its Pi sessions into a folder of their own, one per deletion, and Undo moves them
/// back. From there they go to the Trash: once Undo has passed, or at the next launch when Pippa quit before that.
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

    func save(_ conversation: Conversation) {
        let folder = self.folder
        queue.async {
            guard let data = try? JSONEncoder().encode(conversation) else { return }
            try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try? data.write(to: folder.appendingPathComponent("\(conversation.id).json"), options: .atomic)
        }
    }

    /// Takes the conversations out of the history, after any save still waiting, so a late write never brings one back.
    func hold(_ ids: [String], as batch: UUID) {
        queue.async { [self] in
            let place = held.appendingPathComponent(batch.uuidString, isDirectory: true)
            for id in ids {
                let file = folder.appendingPathComponent("\(id).json")
                guard FileManager.default.fileExists(atPath: file.path) else { continue }
                move(file, into: place)
            }
        }
    }

    /// Their Pi sessions follow once no Pi has them open anymore.
    func holdSessions(_ ids: [String], as batch: UUID) {
        queue.async { [self] in
            let place = held.appendingPathComponent(batch.uuidString, isDirectory: true).appendingPathComponent("sessions", isDirectory: true)
            for id in ids {
                PiSessionFiles.trash(conversation: PippaPiLaunch.piSessionID(id), in: sessions) { url in
                    if !move(url, into: place) { throw CocoaError(.fileWriteUnknown) }
                }
            }
        }
    }

    /// Undo: everything goes back where it was, after a move still under way. `false`: something could not be moved back.
    func restore(_ batch: UUID) async -> Bool {
        await withCheckedContinuation { done in
            queue.async { [self] in
                let place = held.appendingPathComponent(batch.uuidString, isDirectory: true)
                var complete = true
                for (source, target) in [(place.appendingPathComponent("sessions", isDirectory: true), sessions), (place, folder)] {
                    for file in Self.files(in: source) where !move(file, into: target) { complete = false }
                }
                if complete { try? FileManager.default.removeItem(at: place) }
                done.resume(returning: complete)
            }
        }
    }

    /// Undo has passed: into the Trash.
    func discard(_ batch: UUID) {
        queue.async { [self] in empty(held.appendingPathComponent(batch.uuidString, isDirectory: true)) }
    }

    /// At launch: what the last run deleted and could still have undone. Only the app itself calls this; another process
    /// (a check, `Pippa --ask`) must never end the window's Undo.
    func discardEarlier() {
        queue.async { [self] in
            for batch in (try? FileManager.default.contentsOfDirectory(at: held, includingPropertiesForKeys: nil)) ?? [] { empty(batch) }
        }
    }

    /// Waits until every save and move so far is on disk (when Pippa quits).
    func flush() { queue.sync {} }

    /// On the queue. What cannot go to the Trash stays where it is and is tried again at the next launch.
    private func empty(_ place: URL) {
        let conversations = Self.files(in: place).filter { $0.pathExtension == "json" }
        for file in conversations {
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
