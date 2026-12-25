import Foundation

/// `save_document`: what Pi wrote, as a finished file or as it is (`DocumentExport`, `DocumentFormat`). Always a new file, never in a protected
/// place, read back before it counts, and journaled so Undo moves it to the Trash while it is unchanged.
public struct PippaMCPSaveDocument: Sendable {
    public static let name = "save_document"
    static let maxCharacters = 300_000
    private let host: PippaMCPHost
    private let turn: PippaMCPTurn?
    private let scope: PippaMCPWriteScope
    private let home: URL
    private let protected: ProtectedPaths

    public init(host: PippaMCPHost, turn: PippaMCPTurn?, scope: PippaMCPWriteScope,
                home: URL = ExistingModels.realHome, protected: ProtectedPaths = .app()) {
        self.host = host; self.turn = turn; self.scope = scope; self.home = home; self.protected = protected
    }

    public static func toolList() -> [[String: Any]] {
        [["name": name, "title": "Save document",
          "description": "New file by the ending of name: Markdown→.pdf/.docx/.rtf, table or CSV→.csv/.xlsx, text as is→.html/.md/.txt/.ics/.vcf/.svg/.json/.xml/.css/.js. folder: ~/Documents.",
          "inputSchema": ["type": "object", "additionalProperties": false, "required": ["name", "content"], "properties": [
            "name": ["type": "string"], "content": ["type": "string"], "folder": ["type": "string"],
          ]],
          "annotations": PippaActionClasses.annotations(name)]]
    }

    public func call(_ raw: [String: Any]) async -> PippaMCPToolResult {
        let lease = scope.lease(action: "create")
        defer { _ = lease.finish(nil) }
        do {
            try lease.check()
            guard let turn, scope.turnID == turn.id, host.turns.active === turn else { throw CancellationError() }
            guard Set(raw.keys).isSubset(of: ["name", "content", "folder"]), let asked = raw["name"] as? String,
                  let content = raw["content"] as? String, raw["folder"] == nil || raw["folder"] is String else {
                return Self.failure("invalid_arguments", "Use name (with its ending), content and optionally folder.")
            }
            guard let fileName = DocumentExport.fileName(asked), let format = DocumentFormat(fileName: fileName) else {
                return Self.failure("invalid_arguments", "Nothing was saved. name must end in \(Self.endings { !$0.isText && !$0.isTable }) (content: Markdown), \(Self.endings(\.isTable)) (a Markdown table or CSV text) or \(Self.endings(\.isText)) (the text as it is). Any other text file: write.")
            }
            guard content.count <= Self.maxCharacters else { return Self.failure("invalid_arguments", "content is too long for one document.") }
            guard let folder = folder(raw["folder"] as? String) else {
                return Self.failure("not_dispatched", ProtectedPaths.reason)
            }
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: folder.path, isDirectory: &isFolder), isFolder.boolValue else {
                return Self.failure("not_dispatched", "There is no folder at \(folder.path). Nothing was saved; use an existing folder or omit it.")
            }
            let title = (fileName as NSString).deletingPathExtension
            let data: Data
            do { data = try DocumentExport.data(markdown: content, format: format, title: title) }
            catch DocumentExport.Failure.noTable(let uneven) {
                let near = uneven.map { " Row \($0.row) has \($0.cells) cells, the first has \($0.first): put a cell that holds the separator in \"quotes\"." } ?? ""
                return Self.failure("invalid_arguments", "Nothing was saved: content is neither a Markdown table (| a | b | with a |---| line) nor CSV text (two rows or more, each with the same number of cells, separated by ; or , or a tab).\(near)")
            }
            catch DocumentExport.Failure.empty { return Self.failure("invalid_arguments", "content is empty.") }

            try lease.check()
            // On disk before the file is written.
            let row = try await PippaMCPRunRow.dispatch(host, lease: lease, tool: Self.name,
                object: RunObject(kind: "file.create", fields: ["path": folder.appendingPathComponent(fileName).path]), label: fileName)
            let url: URL
            do {
                try lease.beginDispatch()
                url = try DocumentExport.save(data, name: fileName, in: folder)
            } catch {
                await row?.abandon(dispatched: false)
                throw error
            }
            let identity = try? DurableFileIdentity.capture(url)
            let facts: (pages: Int?, rows: Int?)
            do { facts = try DocumentExport.verify(url, data: data, format: format, markdown: content) }
            catch {
                await row?.complete(verified: false, object: .file(kind: "file.create", path: url.path, identity: identity), after: ["path": url.path])
                return PippaMCPToolResult(text: PippaMCPTools.json(["done": false, "state": "unclear", "dispatched": true, "path": url.path,
                    "next": "The file was written but does not read back as asked. Say so; do not repeat it."]), isError: true)
            }
            await row?.complete(verified: identity != nil, object: .file(kind: "file.create", path: url.path, identity: identity), after: ["path": url.path])
            let words = FolderWords.words(folder, home: home)
            var fields: [String: Any] = ["path": url.path, "folder": words]
            if let pages = facts.pages { fields["pages"] = pages }
            if let rows = facts.rows { fields["rows"] = rows }
            let card = SavedDocumentCard(run: turn.id, path: url.path, folder: words, bytes: Int64(data.count), pages: facts.pages, rows: facts.rows)
            // A page is looked at like one that `write` saved.
            let seen = ["html", "htm"].contains(url.pathExtension.lowercased()) ? await host.checkPage?(content) : nil
            return PippaMCPToolResult(text: PippaMCPTools.json(["done": true, "dispatched": true, "verified": "1 of 1", "data": fields,
                "next": (seen.map { $0 + " " } ?? "") + "Saved as a new file and shown as a card with Undo. Say its name and folder in one sentence; do not repeat the content."]),
                isError: false, card: .savedDocument(card))
        } catch is CancellationError {
            return Self.failure("not_dispatched", "This request stopped. Do not continue it through another tool.")
        } catch is PippaMCPWritePolicyDenied {
            return Self.failure("not_dispatched", "This request permits text drafts only. Do not retry through another tool.")
        } catch {
            if PermissionRepairTarget.isFileAccessDenied(error as NSError) {
                var failure = Self.failure("denied", "macOS does not let Pippa write into that folder. Say so; do not try another way.")
                failure.permissionRepair = folder(raw["folder"] as? String).flatMap { PermissionRepairTarget.forDeniedFile(at: $0) }
                return failure
            }
            return Self.failure("failed", "The file could not be saved: \(error.localizedDescription)")
        }
    }

    /// The folder asked for: absolute, "~/…", or a name in the home folder; Documents when none was named. `nil`: a
    /// place no document goes (Pippa's and Pi's folders, hidden folders, the Library outside cloud drives, app bundles).
    func folder(_ asked: String?) -> URL? {
        let text = (asked ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.contains("\0"), !text.contains(where: \.isNewline) else { return nil }
        let url: URL
        if text.isEmpty { url = home.appendingPathComponent("Documents", isDirectory: true) }
        else if text == "~" { url = home }
        else if text.hasPrefix("~/") { url = home.appendingPathComponent(String(text.dropFirst(2)), isDirectory: true) }
        else if text.hasPrefix("/") { url = URL(fileURLWithPath: text, isDirectory: true) }
        else { url = home.appendingPathComponent(text, isDirectory: true) }
        guard let resolved = try? protected.authorizedURL(url) else { return nil }
        let real = resolved.path, base = home.resolvingSymlinksInPath().path
        for prefix in ["/System", "/Library", "/Applications", "/usr", "/bin", "/sbin", "/private/etc", "/etc"]
        where real == prefix || real.hasPrefix(prefix + "/") { return nil }
        let inside = real == base || real.hasPrefix(base + "/")
        let parts = (inside ? String(real.dropFirst(base.count)) : real).split(separator: "/").map(String.init)
        if parts.contains(where: { $0.hasPrefix(".") || $0.lowercased().hasSuffix(".app") }) { return nil }
        if inside, parts.first?.lowercased() == "library", !(parts.count > 1 && ["mobile documents", "cloudstorage"].contains(parts[1].lowercased())) { return nil }
        return resolved
    }

    private static func endings(_ kind: (DocumentFormat) -> Bool) -> String {
        DocumentFormat.allCases.filter(kind).map { ".\($0.rawValue)" }.joined(separator: ", ")
    }

    private static func failure(_ status: String, _ why: String) -> PippaMCPToolResult {
        PippaMCPToolResult(text: PippaMCPTools.json(["done": false, "status": status, "dispatched": false, "error": why]), isError: true)
    }
}
