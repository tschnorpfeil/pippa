import AppKit
import PippaCore

/// Deleting conversations and Undo, with real files in the check's own folder: what comes back, one Undo for each
/// deletion, after a restart too, and a Mac that has no room for what is deleted.
extension KeyboardChecks {
    static func deleting(_ check: (Bool, String) -> Void, _ root: URL) async {
        let place = root.appendingPathComponent("deleting", isDirectory: true), folder = place.appendingPathComponent("conversations"), sessions = place.appendingPathComponent("pi-sessions")
        let bin = root.appendingPathComponent("trash", isDirectory: true), fm = FileManager.default
        for url in [folder, sessions, bin] { try? fm.createDirectory(at: url, withIntermediateDirectories: true) }
        for conversation in sample { try? JSONEncoder().encode(conversation).write(to: folder.appendingPathComponent("\(conversation.id).json")) }
        // Pi's own session and the one an online AI had, for each.
        for id in sample.map(\.id) { for name in [id, id + "_online-abc"] {
            try? Data("{\"type\":\"session\",\"id\":\"\(name)\",\"cwd\":\"/tmp\"}\n{\"text\":\"kept \(name)\"}\n".utf8).write(to: sessions.appendingPathComponent("2026_\(name).jsonl"))
        } }
        func files() -> [String: Data] {
            var found: [String: Data] = [:]
            for directory in [folder, sessions] { for name in (try? fm.contentsOfDirectory(atPath: directory.path)) ?? [] { found[name] = try? Data(contentsOf: directory.appendingPathComponent(name)) } }
            return found
        }
        func settled(_ until: () -> Bool) async -> Bool {
            for _ in 0..<200 { if until() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
            return false
        }
        let before = files()
        let chat = await chat(root, "deleting", trash: { url in try FileManager.default.moveItem(at: url, to: bin.appendingPathComponent(url.lastPathComponent)) })
        check(chat.conversations.map(\.id) == ["k1", "k2", "k3", "k4"] && before.count == 12, "four conversations with their Pi sessions")
        chat.select("k2"); chat.draft = "Noch eine Frage"; chat.along.quotes = ["Am Donnerstag"]
        chat.undoneNotes["k1"] = ["Termin"]
        let shown = chat.conversations
        chat.delete(["k1", "k2"])
        check(chat.conversations.map(\.id) == ["k3", "k4"] && chat.currentID == nil && chat.composer.isEmpty, "both are gone from the list, and the question field is empty")
        check(await settled { files().count == 6 }, "and from both folders: \(files().count)")
        check((try? fm.contentsOfDirectory(atPath: bin.path))?.isEmpty == true, "nothing is in the Trash while Undo works")
        chat.undoDeletion()
        await chat.restoring?.value
        check(files() == before, "Undo brings every file back as it was, Pi's sessions too")
        check(chat.conversations == shown && chat.currentID == "k2" && chat.draft == "Noch eine Frage" && chat.along.quotes == ["Am Donnerstag"] && chat.undoneNotes["k1"] == ["Termin"],
              "and the list, the open conversation, its draft with the quote and the notes for Pi")
        check((try? fm.contentsOfDirectory(atPath: place.appendingPathComponent("deleted-conversations").path))?.isEmpty != false, "nothing is left behind where they waited")
        chat.delete("k1"); chat.delete("k3")
        let first = chat.deletions.first?.id
        chat.undoDeletion(first)
        await chat.restoring?.value
        check(chat.conversations.map(\.id) == ["k1", "k2", "k4"] && chat.deletions.count == 1, "Undo of an earlier deletion leaves the later one")
        _ = await settled { files().count == 9 }
        chat.replaceForSnapshot(sample, current: "k1", answering: true)
        check(!chat.canDelete("k1") && chat.canDelete("k2"), "the conversation being answered cannot be deleted")
        chat.delete(["k1", "k2"])
        check(chat.conversations.contains { $0.id == "k1" } && !chat.conversations.contains { $0.id == "k2" }, "deleting several leaves it in the list")
    }

    /// A folder with the sample's conversations and one Pi session each, and what stands in for the Trash.
    private struct Place {
        let folder: URL, sessions: URL, held: URL, bin: URL
        @MainActor init(_ root: URL, _ name: String) {
            let place = root.appendingPathComponent(name, isDirectory: true)
            folder = place.appendingPathComponent("conversations"); sessions = place.appendingPathComponent("pi-sessions")
            held = place.appendingPathComponent("deleted-conversations"); bin = place.appendingPathComponent("trash")
            for url in [folder, sessions, bin] { try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true) }
            for conversation in sample {
                try? JSONEncoder().encode(conversation).write(to: folder.appendingPathComponent("\(conversation.id).json"))
                try? Data("{\"type\":\"session\",\"id\":\"\(conversation.id)\",\"cwd\":\"/tmp\"}\n".utf8).write(to: sessions.appendingPathComponent("2026_\(conversation.id).jsonl"))
            }
        }
        static func names(_ folder: URL) -> Set<String> { Set((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []) }
        /// Pippa as she starts, with the last run's files.
        @MainActor func chat() async -> ChatModel {
            let bin = bin
            let chat = ChatModel(store: ConversationStore(folder: folder, sessions: sessions, trash: { try FileManager.default.moveItem(at: $0, to: bin.appendingPathComponent($0.lastPathComponent)) }))
            chat.undoManager = { nil }
            for _ in 0..<200 where !chat.isLoaded { try? await Task.sleep(for: .milliseconds(10)) }
            return chat
        }
    }

    private static func settled(_ until: () -> Bool) async -> Bool {
        for _ in 0..<200 { if until() { return true }; try? await Task.sleep(for: .milliseconds(10)) }
        return false
    }

    static func undoing(_ check: (Bool, String) -> Void, _ root: URL) async {
        let place = Place(root, "undoing"), all = Place.names(place.folder).union(Place.names(place.sessions))
        func files() -> Set<String> { Place.names(place.folder).union(Place.names(place.sessions)) }
        // ⌘Z takes back one thing the person did after the other.
        let chat = await place.chat(), undo = UndoManager()
        undo.groupsByEvent = false
        chat.undoManager = { undo }
        func commandZ() { if undo.canUndo { undo.undo() } }
        final class Typing { var text = "Hallo" }
        let typing = Typing()
        chat.delete("k1")
        _ = await settled { files().count == 6 }
        undo.beginUndoGrouping(); undo.registerUndo(withTarget: typing) { $0.text = "" }; undo.endUndoGrouping()
        chat.delete(["k3", "k4"])
        _ = await settled { files().count == 2 }
        commandZ()
        check(chat.conversations.map(\.id) == ["k2", "k3", "k4"] && typing.text == "Hallo", "⌘Z brings back what was deleted last: \(chat.conversations.map(\.id))")
        commandZ()
        check(typing.text.isEmpty && chat.deletions.count == 1, "the next ⌘Z takes back the typing in between")
        commandZ()
        check(chat.conversations.map(\.id) == ["k1", "k2", "k3", "k4"] && !undo.canUndo, "and the one after that the first deletion: \(chat.conversations.map(\.id))")
        await chat.restoring?.value
        check(files() == all, "with every file")
        chat.delete("k1"); chat.delete("k2")
        chat.undoDeletion(chat.deletions.first?.id)
        commandZ()
        check(chat.conversations.map(\.id) == ["k1", "k2", "k3", "k4"] && !undo.canUndo, "Undo below the list leaves ⌘Z to the other deletion: \(chat.conversations.map(\.id))")
        await chat.restoring?.value
        chat.undoManager = { nil }

        // Pippa ends, or crashes, with three deletions still open. One of them is older than Undo works.
        chat.delete("k1")
        _ = await settled { files().count == 6 }
        let old = Place.names(place.held).first ?? "-"
        chat.delete("k2")
        _ = await settled { files().count == 4 }
        chat.delete("k3")
        _ = await settled { files().count == 2 }
        try? FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-660)], ofItemAtPath: place.held.appendingPathComponent(old).path)
        _ = await place.chat()
        check(Place.names(place.bin).isEmpty && Place.names(place.held).count == 3, "another process reading the conversations ends no Undo")
        let next = await place.chat(), steps = UndoManager()
        next.undoManager = { steps }
        await next.offerEarlierDeletions()
        next.store.flush()
        check(next.conversations.map(\.id) == ["k4"] && next.deletions.map { $0.kept.map(\.conversation.id).sorted() } == [["k2"], ["k3"]],
              "after a restart what was deleted in the last ten minutes is offered again: \(next.deletions.map { $0.kept.count })")
        check(Place.names(place.bin) == ["k1.json", "2026_k1.jsonl"], "and only what is older goes to the Trash, whole: \(Place.names(place.bin).sorted())")
        steps.undo()
        check(next.conversations.map(\.id) == ["k3", "k4"], "there too ⌘Z brings back one deletion after the other: \(next.conversations.map(\.id))")
        steps.undo()
        await next.restoring?.value
        next.undoManager = { nil }
        check(next.conversations.map(\.id) == ["k2", "k3", "k4"] && files() == all.subtracting(["k1.json", "2026_k1.jsonl"]) && Place.names(place.held).isEmpty,
              "its Undo brings back the conversations and their Pi sessions: \(next.conversations.map(\.id))")
        // What waits only for the rest of its ten minutes goes then.
        next.delete("k2")
        _ = await settled { files().count == 4 }
        if let batch = Place.names(place.held).first {
            try? FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-599)], ofItemAtPath: place.held.appendingPathComponent(batch).path)
        }
        let last = await place.chat()
        await last.offerEarlierDeletions()
        let offered = last.deletions.count
        for _ in 0..<40 where !last.deletions.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
        last.store.flush()
        check(offered == 1 && last.deletions.isEmpty && Place.names(place.bin).contains("k2.json"), "its ten minutes count from the deletion, not from the restart")

        // An Undo that brought back only some of it: what is in the history again is neither offered nor thrown away.
        let half = Place(root, "half"), stopped = await half.chat()
        stopped.delete(["k1", "k2"])
        _ = await settled { Place.names(half.sessions).count == 2 }
        let batch = half.held.appendingPathComponent(Place.names(half.held).first ?? "-")
        try? FileManager.default.copyItem(at: batch.appendingPathComponent("k1.json"), to: half.folder.appendingPathComponent("k1.json"))
        try? FileManager.default.moveItem(at: batch.appendingPathComponent("sessions/2026_k1.jsonl"), to: half.sessions.appendingPathComponent("2026_k1.jsonl"))
        let again = await half.chat()
        await again.offerEarlierDeletions()
        check(again.deletions.map { $0.kept.map(\.conversation.id) } == [["k2"]], "a conversation that is in the list again is not offered as deleted: \(again.deletions.map { $0.kept.map(\.conversation.id) })")
        try? FileManager.default.setAttributes([.creationDate: Date().addingTimeInterval(-660)], ofItemAtPath: batch.path)
        let after = await half.chat()
        await after.offerEarlierDeletions()
        after.store.flush()
        check(Place.names(half.sessions).contains("2026_k1.jsonl") && Place.names(half.bin).contains("k2.json"), "and keeps its Pi session when the rest goes to the Trash: \(Place.names(half.bin).sorted())")
    }

    /// Something else is where deleted conversations wait, as on a full or damaged disk.
    static func cannotHold(_ check: (Bool, String) -> Void, _ root: URL) async {
        let place = Place(root, "full"), before = Place.names(place.folder)
        try? Data("x".utf8).write(to: place.held)
        let chat = await place.chat()
        chat.select("k2"); chat.draft = "Noch eine Frage"
        chat.delete(["k1", "k2"])
        try? await Task.sleep(for: .milliseconds(100))
        chat.store.flush()
        check(chat.conversations.map(\.id) == ["k1", "k2", "k3", "k4"] && Place.names(place.folder) == before && chat.deletions.isEmpty,
              "a conversation that cannot be put aside stays in the list: \(chat.conversations.map(\.id))")
        check(chat.deletionProblem != nil && chat.currentID == "k2" && chat.draft == "Noch eine Frage", "Pippa says so, and the open one stays open with its draft: \(chat.deletionProblem ?? "-")")
        try? FileManager.default.removeItem(at: place.held)
        chat.delete("k1")
        check(await settled { chat.conversations.map(\.id) == ["k2", "k3", "k4"] && !Place.names(place.folder).contains("k1.json") } && chat.deletionProblem == nil, "once there is room again it is deleted, and the notice goes")
    }
}
