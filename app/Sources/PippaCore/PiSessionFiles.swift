import Foundation


/// Pi's session files in Pippa's session folder (`--session-dir`): `<time>_<id>.jsonl`, first line
/// `{"type":"session","id":…,"cwd":…}` (Pi docs, session-format.md).
///
/// Pi finds `--session-id` with its own `--session-dir` only among sessions with the **same working folder**
/// (`SessionManager.findById`, Pi 1.0.4); with another folder it creates a second file with the same id. Pippa
/// therefore pins the working folder to the session: if the session exists, Pi starts in its folder
/// (`pinnedWorkingDirectory`). The session file stays the one source; Pippa needs no table of its own.
public enum PiSessionFiles {
    public struct File: Sendable, Equatable {
        public var url: URL
        public var cwd: String?
        public var modified: Date
    }

    /// All files with this session id, newest first.
    public static func files(id: String, in directory: URL) -> [File] {
        let fm = FileManager.default
        let urls = (try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        return urls.filter { $0.pathExtension == "jsonl" && $0.lastPathComponent.hasSuffix("_\(id).jsonl") }.compactMap { url in
            guard let header = header(url), header["type"] as? String == "session", header["id"] as? String == id else { return nil }
            let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return File(url: url, cwd: header["cwd"] as? String, modified: modified)
        }.sorted { $0.modified > $1.modified }
    }

    /// Working folder of the existing session if it still exists; otherwise `nil` (then the desired folder applies).
    public static func pinnedWorkingDirectory(id: String, in directory: URL) -> URL? {
        var isFolder: ObjCBool = false
        for file in files(id: id, in: directory) {
            if let cwd = file.cwd, FileManager.default.fileExists(atPath: cwd, isDirectory: &isFolder), isFolder.boolValue {
                return URL(fileURLWithPath: cwd, isDirectory: true)
            }
        }
        return nil
    }

    /// Sets aside all files of these ids (Trash, never delete for good). `trash`: where (checks).
    @discardableResult
    public static func trash(ids: [String], in directory: URL, trash: (URL) throws -> Void) -> [URL] {
        var moved: [URL] = []
        for id in Set(ids) {
            for file in files(id: id, in: directory) {
                do { try trash(file.url); moved.append(file.url) } catch { continue }
            }
        }
        return moved
    }

    /// Sets aside the conversation's own session and every scoped one (`<id>_<scope>`, PippaPiLaunch.sessionID): the
    /// sessions each online AI and each single question had for it.
    @discardableResult
    public static func trash(conversation id: String, in directory: URL, trash: (URL) throws -> Void) -> [URL] {
        sessions(of: id, in: directory).map(\.url).filter { url in (try? trash(url)) != nil }
    }

    /// The files of a conversation's sessions with their ids: its own and every scoped one.
    public static func sessions(of conversation: String, in directory: URL) -> [(url: URL, id: String)] {
        ((try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)) ?? []).compactMap { url in
            guard url.pathExtension == "jsonl", let id = header(url)?["id"] as? String, id == conversation || id.hasPrefix(conversation + "_"),
                  url.lastPathComponent.hasSuffix("_\(id).jsonl") else { return nil }
            return (url, id)
        }
    }

    /// The session as it was before the question asked at `asked`: Pi only ever appends to such a file, so that is its
    /// beginning. Empty: no answer stands before the question, so there is nothing to go on from and Pi starts a new
    /// session with the same id. `nil`: the question is not in it. Ask Again used to leave the question it replaced in the
    /// session: `shownBefore` says how many with the same words are to stay.
    public static func beginning(of session: Data, before asked: Date, text: String, shownBefore: Int = .max) -> Data? {
        question(in: session, asked: asked, text: text, shownBefore: shownBefore).map { $0.answered ? session[..<$0.start] : Data() }
    }

    /// Where the line of that question starts, and whether an answer stands before it. The clock decides; a follow-up
    /// into a running answer is dated a moment after Pi wrote it down, so close to it the words count too.
    private static func question(in data: Data, asked: Date, text: String, shownBefore: Int) -> (start: Int, answered: Bool)? {
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let precise = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
        var answered = false, start = data.startIndex, same: [(start: Int, answered: Bool)] = []
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: 10) ?? data.endIndex
            defer { start = end < data.endIndex ? data.index(after: end) : data.endIndex }
            guard let entry = (try? JSONSerialization.jsonObject(with: data[start..<end])) as? [String: Any], entry["type"] as? String == "message",
                  let message = entry["message"] as? [String: Any], let role = message["role"] as? String else { continue }
            if role == "assistant" { answered = true }
            guard role == "user", let stamp = entry["timestamp"] as? String,
                  let date = (try? precise.parse(stamp)) ?? (try? Date.ISO8601FormatStyle().parse(stamp)) else { continue }
            let said = message["content"] as? String ?? ((message["content"] as? [[String: Any]]) ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
            if date >= asked || date >= asked.addingTimeInterval(-2) && !words.isEmpty && said.contains(words) { return same.count > shownBefore ? same[shownBefore] : (start, answered) }
            if !words.isEmpty, said.hasPrefix(words) { same.append((start, answered)) }
        }
        return nil
    }

    /// The session this file is of.
    public static func id(_ url: URL) -> String? { header(url)?["id"] as? String }

    /// Whether this file is the session of one of these conversations, or one scoped to it (`trash(conversation:)`).
    public static func belongs(_ url: URL, to conversations: Set<String>) -> Bool {
        guard let id = header(url)?["id"] as? String else { return false }
        return conversations.contains(id) || id.indices.contains { id[$0] == "_" && conversations.contains(String(id[..<$0])) }
    }

    /// First line as JSON (read at most 64 KB).
    static func header(_ url: URL) -> [String: Any]? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        let data = (try? handle.read(upToCount: 64 * 1024)) ?? Data()
        let line = data.split(separator: 10, maxSplits: 1, omittingEmptySubsequences: false).first ?? Data()
        return (try? JSONSerialization.jsonObject(with: Data(line))) as? [String: Any]
    }
}
