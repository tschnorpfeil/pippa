import Foundation
import PDFKit
import PippaCore

/// Answers the password card from a list and counts how often it was shown.
private actor PasswordCard {
    private var answers: [DocumentPasswords.Answer]
    private let delay: Duration
    private(set) var requests: [DocumentPasswords.Request] = []
    init(_ answers: [DocumentPasswords.Answer], delay: Duration = .zero) { self.answers = answers; self.delay = delay }
    func next(_ request: DocumentPasswords.Request) async -> DocumentPasswords.Answer {
        requests.append(request)
        let answer = answers.isEmpty ? .cancelled : answers.removeFirst()
        if delay > .zero { try? await Task.sleep(for: delay) }
        return answer
    }
}

/// Locked PDFs through the app's password card. Synthetic files, a test-only Keychain service, deleted afterwards.
func runDocumentPasswordChecks() async {
    let folder = dir("document-passwords").resolvingSymlinksInPath()
    let secret = "geheim & 42 "   // the space at the end counts
    let first = folder.appendingPathComponent("Kontoauszug.pdf"), second = folder.appendingPathComponent("Kontoauszug-2.pdf")
    let other = folder.appendingPathComponent("Other.pdf"), plain = folder.appendingPathComponent("Plain.pdf")
    ToolFixtures.lockedPDF(["Saldo 1234 Euro am Monatsende"], password: secret, at: first)
    ToolFixtures.lockedPDF(["Saldo 5678 Euro am Monatsende"], password: secret, at: second)
    ToolFixtures.lockedPDF(["Another synthetic statement"], password: "different", at: other)
    makePDF(["An open synthetic document"], at: plain)
    let service = "de.pippa.checks.document-passwords.\(UUID().uuidString)"

    func read(_ file: URL, _ vault: DocumentPasswords, _ card: PasswordCard, turn: PippaMCPTurn = PippaMCPTurn()) async -> PippaMCPToolResult {
        let turns = PippaMCPTurns(); turns.begin(turn)
        return await PippaMCPTurnTools(turns: turns, passwords: vault, askPassword: { await card.next($0) })
            .call("read_document", ["path": file.path], turn: turn)
    }

    await checkAsync("PDF password: wrong, then right; the text is read, the password is in no result, and the file is not asked again") {
        let vault = DocumentPasswords(service: service)
        let card = PasswordCard([.password("wrong", remember: true), .password(secret, remember: false)])
        let result = await read(first, vault, card), again = await read(first, vault, card)
        let requests = await card.requests, saved = await vault.saved()
        return !result.isError && result.text.contains("1234") && !again.isError
            && requests.map(\.isRetry) == [false, true] && requests.allSatisfy { $0.fileName == "Kontoauszug.pdf" }
            && !result.text.contains("geheim") && !again.text.contains("geheim") && saved.isEmpty
    }

    await checkAsync("PDF password: a closed card is asked once per answer and tells the model not to ask in the chat; the next answer asks again") {
        let vault = DocumentPasswords(service: service), card = PasswordCard([])
        let turn = PippaMCPTurn()
        let result = await read(first, vault, card, turn: turn)
        _ = await read(first, vault, card, turn: turn)
        let once = await card.requests.count
        _ = await read(first, vault, card)
        let twice = await card.requests.count
        return result.isError && result.text.contains("password_needed") && once == 1 && twice == 2
    }

    await checkAsync("PDF password: open PDFs never ask; without a card a locked one stays locked") {
        let vault = DocumentPasswords(service: service), card = PasswordCard([])
        let open = await read(plain, vault, card)
        let silent = await vault.unlock(first, ask: nil)
        let asked = await card.requests.count
        return !open.isError && silent == .declined && asked == 0
    }

    await checkAsync("PDF password: two reads of one file share one card") {
        let vault = DocumentPasswords(service: service)
        let card = PasswordCard([.password(secret, remember: false)], delay: .milliseconds(150))
        async let a = read(first, vault, card)
        async let b = read(first, vault, card)
        let results = await [a, b], asked = await card.requests.count
        return results.allSatisfy { !$0.isError } && asked == 1
    }

    await checkAsync("PDF password: remembered in the Keychain, opens other files after a restart, asks where it does not fit, and Remove forgets it") {
        let card = PasswordCard([.password(secret, remember: true)])
        _ = await DocumentPasswords(service: service).unlock(first, ask: { await card.next($0) })
        let restarted = DocumentPasswords(service: service)
        let saved = await restarted.saved()
        guard saved.count == 1, let entry = saved.first else { return false }
        let reused = await restarted.unlock(second, ask: nil)
        let foreign = await restarted.unlock(other, ask: nil)
        try await restarted.remove(entry.id)
        let forgotten = await restarted.unlock(second, ask: nil), left = await restarted.saved()
        return entry.fileName == "Kontoauszug.pdf" && reused == .unlocked(secret) && foreign == .declined
            && forgotten == .declined && left.isEmpty
    }
    for entry in (try? ModelCredentialStore.entries(service: service)) ?? [] { try? ModelCredentialStore.delete(entry.id, service: service) }

    check("PDF password: a PDF that only restricts printing or copying is read without a password") {
        let source = folder.appendingPathComponent("Source.pdf"), restricted = folder.appendingPathComponent("Restricted.pdf")
        makePDF(["Restricted but readable document"], at: source)
        guard let document = PDFDocument(url: source),
              document.write(to: restricted, withOptions: [.ownerPasswordOption: "owner"]),
              let written = PDFDocument(url: restricted) else { return false }
        return written.isEncrypted && TextReader.read(restricted).problem == .none
    }

    func preparation(_ name: String, _ card: PasswordCard) async throws -> (PippaMCPToolResult, DurableJobStore) {
        let directory = dir("document-passwords/" + name)
        let store = try DurableJobStore(baseDirectory: directory)
        var host = PippaMCPHost.demo()
        host.turns = PippaMCPTurns(); host.filePreparationStore = store
        host.reminderJournal = try Executor(baseDirectory: directory)
        host.documentPasswords = DocumentPasswords(service: service)
        host.askDocumentPassword = { await card.next($0) }
        let turn = PippaMCPTurn(origin: .init(conversationID: UUID(), requestID: UUID()))
        host.turns.begin(turn)
        return (await PippaMCPFilePreparation(host: host, turn: turn, scope: turn.writes).call(["paths": [first.path, plain.path]]), store)
    }
    let priorResults = getenv("PIPPA_RESULTS_DIR").map { String(cString: $0) }
    setenv("PIPPA_RESULTS_DIR", folder.appendingPathComponent("results").path, 1)
    defer { if let priorResults { setenv("PIPPA_RESULTS_DIR", priorResults, 1) } else { unsetenv("PIPPA_RESULTS_DIR") } }

    await checkAsync("PDF password: prepare_files opens a locked PDF, says the new one has no password, and saves the password nowhere") {
        let (result, store) = try await preparation("prepared", PasswordCard([.password(secret, remember: false)]))
        guard let record = try await store.records().first, let file = record.artifacts.first?.url else { return false }
        let stored = String(decoding: record.payload + (record.resultData ?? Data()), as: UTF8.self)
        return !result.isError && PDFDocument(url: file)?.isLocked == false && PDFDocument(url: first)?.isLocked == true
            && result.text.contains(L("The new PDF opens without a password.", table: "FilePreparation"))
            && !stored.contains("geheim") && !result.text.contains("geheim")
    }

    await checkAsync("PDF password: a closed card leaves no prepare_files job behind") {
        let (result, store) = try await preparation("declined", PasswordCard([]))
        let records = try await store.records()
        return result.isError && result.text.contains("password_needed") && records.isEmpty
    }
}
