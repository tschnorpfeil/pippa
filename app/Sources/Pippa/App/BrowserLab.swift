import Foundation
import Network
import PippaCore
import WebKit

/// Pages for the browser's checks and pictures, written here and served from this Mac to one throwaway browser. The web
/// view asks for `http://shop.example.org/…` as it would on the internet and is led here through a proxy setting of its
/// own store, so clicks, forms, redirects, windows and files are real while nothing leaves the Mac.
final class BrowserLab: @unchecked Sendable {
    struct Request: Equatable {
        var method: String, host: String, path: String, body: String
        /// `POST shop.example.org/buy`
        var line: String { "\(method) \(host)\(path)" }
    }
    struct Reply {
        var status = 200
        var headers: [String: String] = ["Content-Type": "text/html; charset=utf-8"]
        var body = Data()
        var delay: TimeInterval = 0

        static func html(_ body: String, title: String = "Seite", head: String = "", delay: TimeInterval = 0) -> Reply {
            Reply(body: Data("<!doctype html><html lang=de><head><meta charset=utf-8><title>\(title)</title>\(head)</head><body>\(body)</body></html>".utf8), delay: delay)
        }
        static func redirect(_ to: String) -> Reply { Reply(status: 302, headers: ["Location": to]) }
        static func file(_ name: String, _ text: String, type: String = "application/octet-stream", disposition: String? = nil, delay: TimeInterval = 0) -> Reply {
            Reply(headers: ["Content-Type": type, "Content-Disposition": disposition ?? "attachment; filename=\"\(name)\""], body: Data(text.utf8), delay: delay)
        }
    }

    private let listener: NWListener
    private let answer: @Sendable (Request) -> Reply
    private let lock = NSLock()
    private var seen: [Request] = []

    /// Everything a page asked for, in order, without the icon browsers look for.
    var requests: [Request] { lock.withLock { seen } }
    func clear() { lock.withLock { seen = [] } }
    func got(_ line: String) -> Int { requests.filter { $0.line == line }.count }

    private init(_ listener: NWListener, _ answer: @escaping @Sendable (Request) -> Reply) { self.listener = listener; self.answer = answer }

    static func start(_ answer: @escaping @Sendable (Request) -> Reply) async -> BrowserLab? {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        guard let listener = try? NWListener(using: parameters) else { return nil }
        let lab = BrowserLab(listener, answer)
        listener.newConnectionHandler = { [weak lab] connection in
            connection.start(queue: .global())
            lab?.serve(connection, Data())
        }
        listener.start(queue: .global())
        for _ in 0..<100 where (listener.port?.rawValue ?? 0) == 0 { try? await Task.sleep(for: .milliseconds(20)) }
        return (listener.port?.rawValue ?? 0) == 0 ? nil : lab
    }

    func stop() { listener.cancel() }

    /// A store that remembers nothing and reaches this server only.
    @MainActor func store() -> WKWebsiteDataStore {
        let store = WKWebsiteDataStore.nonPersistent()
        store.proxyConfigurations = [ProxyConfiguration(httpCONNECTProxy: .hostPort(host: "127.0.0.1", port: listener.port!))]
        return store
    }

    private func serve(_ connection: NWConnection, _ pending: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 65_536) { [weak self] data, _, isComplete, error in
            guard let self, error == nil else { return connection.cancel() }
            var buffer = pending + (data ?? Data())
            while let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                let lines = String(decoding: buffer[..<end.lowerBound], as: UTF8.self).components(separatedBy: "\r\n")
                let first = lines[0].split(separator: " ").map(String.init)
                func header(_ name: String) -> String? {
                    lines.dropFirst().first { $0.lowercased().hasPrefix(name + ":") }.map { $0.drop { $0 != ":" }.dropFirst().trimmingCharacters(in: .whitespaces) }
                }
                let length = Int(header("content-length") ?? "") ?? 0
                guard buffer.distance(from: end.upperBound, to: buffer.endIndex) >= length else { break }
                let body = buffer[end.upperBound..<(end.upperBound + length)]
                let request = Request(method: first.first ?? "", host: header("host") ?? "", path: first.count > 1 ? first[1] : "/", body: String(decoding: body, as: UTF8.self))
                buffer = Data(buffer[(end.upperBound + length)...])
                if request.method == "CONNECT" { connection.send(content: Data("HTTP/1.1 200 OK\r\n\r\n".utf8), completion: .idempotent); continue }
                if request.path != "/favicon.ico" { self.lock.withLock { self.seen.append(request) } }
                let reply = request.path == "/favicon.ico" ? Reply(status: 404) : self.answer(request)
                var head = "HTTP/1.1 \(reply.status) \(reply.status == 200 ? "OK" : "Other")\r\nContent-Length: \(reply.body.count)\r\nCache-Control: no-store\r\n"
                for (name, value) in reply.headers { head += "\(name): \(value)\r\n" }
                let answer = Data((head + "\r\n").utf8) + reply.body
                DispatchQueue.global().asyncAfter(deadline: .now() + reply.delay) { connection.send(content: answer, completion: .idempotent) }
            }
            if isComplete { return connection.cancel() }
            self.serve(connection, buffer)
        }
    }
}

/// A browser on the lab's pages with the real tool, the real approvals and a person who answers as told.
@MainActor
final class BrowserLabWorld {
    let pool: WKBrowserSession
    let tools: PippaMCPTools
    let turns = PippaMCPTurns()
    let approvals: PippaMCPBrowserApprovals
    let files: URL
    let journal: Executor?
    let notes = PippaMCPService.Notes<PippaMCPReadNote>()
    private(set) var turn = PippaMCPTurn(conversation: "lab")
    var cards: [(kind: String, title: String, message: String)] = []
    var saved: [URL] = []
    /// The answers: on a card that offers the clicks of the site ("site"), on one that offers everything on it (`nil`: as on every
    /// other card), and on every other card.
    var site = BrowserClickAnswer.forThisAnswer
    var all: BrowserClickAnswer?
    /// Cards that offered everything on the site.
    var offers = 0
    var yes = true
    var whileAsking: (() async -> Void)?

    init(_ lab: BrowserLab, files: URL, patience: Duration = .seconds(3), vault: Vault = .shared) {
        self.files = files
        pool = .makeLocalPool(store: lab.store())
        pool.resolvesToPrivateAddress = { $0 == "intranet.example.org" }
        pool.filesFolder = files
        var host = PippaMCPHost.demo()
        host.turns = turns
        host.browser = pool
        host.vault = vault
        host.resolveHostIsPrivate = { $0 == "intranet.example.org" }
        host.browserPatience = patience
        journal = try? Executor(baseDirectory: files.appendingPathComponent("journal-" + UUID().uuidString))
        host.reminderJournal = journal
        host.onRead = { [notes] note in notes.append(note) }
        approvals = host.browserApprovals
        let box = Box()
        host.confirmBrowser = { action, title, message, _ in await box.world?.ask(action, title, message) ?? false }
        host.confirmBrowserClicks = { action, title, message, longer in await box.world?.askLonger(action, title, message, longer) ?? .no }
        tools = PippaMCPTools(host: host)
        box.world = self
        PippaMCPService.wire(pool, turns: turns, approvals: approvals) { title, message, _, advice in await box.world?.ask(advice == nil ? "save" : "save?", title, message) ?? false }
        pool.authorizeNavigation = { [turns, approvals] url, key, personsStep in
            await PippaMCPService.authorizeLocalNavigation(url: url, tabKey: key, personsStep: personsStep, turns: turns, approvals: approvals) { title, message, _ in
                await box.world?.ask("goto", title, message) ?? false
            }
        }
        pool.onPersonsFile = { url, _ in box.world?.saved.append(url) }
        pool.onStop = { box.world?.turn.cancelWrites() }
        turns.begin(turn)
        pool.selectConversation("lab")
    }

    private final class Box: @unchecked Sendable { @MainActor weak var world: BrowserLabWorld? }

    private func ask(_ kind: String, _ title: String, _ message: String) async -> Bool {
        cards.append((kind, title, message))
        await whileAsking?()
        return yes
    }
    private func askLonger(_ action: String, _ title: String, _ message: String, _ longer: String) async -> BrowserClickAnswer {
        let isForClicks = !longer.contains("shop.example.org")
        cards.append((isForClicks ? "site" : action, title, message))
        if !isForClicks { offers += 1 }
        await whileAsking?()
        return isForClicks ? site : all ?? (yes ? .once : .no)
    }

    var asked: [String] { cards.map(\.kind) }
    var tab: WKBrowserSession.Tab { pool.tab(for: "lab") }

    /// Another answer, in the same conversation or another one.
    func nextAnswer(in conversation: String? = "lab") {
        turns.end(turn); pool.endWork()
        turn = PippaMCPTurn(conversation: conversation)
        turns.begin(turn)
    }

    struct Result: @unchecked Sendable { var json: [String: Any], text: String, isError: Bool
        var data: [String: Any] { json["data"] as? [String: Any] ?? [:] }
        var done: Bool { json["done"] as? Bool ?? false }
        var status: String { json["status"] as? String ?? "" }
        var refs: [[String: Any]] { data["refs"] as? [[String: Any]] ?? [] }
        func ref(_ name: String) -> String { refs.first { ($0["name"] as? String)?.hasPrefix(name) == true }?["ref"] as? String ?? "@e9999" }
        var fresh: [String] { refs.filter { $0["new"] as? Bool == true }.compactMap { $0["name"] as? String } }
        var newText: String { data["new_text"] as? String ?? "" }
    }

    func browse(_ arguments: [String: Any]) async -> Result {
        let body = try! JSONSerialization.data(withJSONObject: ["jsonrpc": "2.0", "id": 1, "method": "tools/call", "params": ["name": "browse", "arguments": arguments]])
        let reply = await tools.handle(body).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        let result = reply?["result"] as? [String: Any] ?? [:]
        let text = ((result["content"] as? [[String: Any]])?.first?["text"] as? String) ?? ""
        let json = (try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]) ?? [:]
        return Result(json: json, text: text, isError: result["isError"] as? Bool ?? true)
    }

    /// Opens a page and looks at all of it.
    @discardableResult
    func open(_ address: String) async -> Result {
        _ = await browse(["action": "open", "url": address])
        return await browse(["action": "snapshot"])
    }

    /// Clicks the element with this name on the page as it is.
    @discardableResult
    func click(_ name: String) async -> Result {
        let page = await browse(["action": "snapshot"])
        return await browse(["action": "click", "ref": page.ref(name)])
    }

    /// The yes for the site, as if it had been given on a card.
    func allowClicks(everything: Bool = false) { if let url = pool.currentURL { approvals.allowClicks(on: url, conversation: "lab", turn: turn.id, everything: everything) } }

    func script(_ code: String) async -> Any? { try? await tab.shownView?.evaluateJavaScript(code) }
}
