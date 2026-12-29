import Foundation
import PippaCore

#if DEBUG || PIPPA_PROBES
/// An invented Mail for `--mail-triage-probe`: never the real one. One account, its mails by id.
private struct FakeTriageMail: MailTriageProbeMail {
    var mails: [Int: (sender: String, subject: String, date: Date, source: Data?)]

    func inboxAccounts() async throws -> [MailAccountInfo] { [MailAccountInfo(id: "acct-erfunden", name: "Erfundenes Konto")] }
    func arrivedIDs(account: String, place: Int, since cutoff: Date) async throws -> [Int] { mails.filter { $0.value.date > cutoff }.map(\.key) }
    func arrivedMail(account: String, place: Int, mailID: Int) async throws -> ArrivedMail? {
        guard place == 1, let mail = mails[mailID] else { return nil }
        return ArrivedMail(messageID: "\(mailID)@example.test", size: mail.source?.count ?? 20_000_000, replied: false, source: mail.source)
    }
    func waiting(account: String, since cutoff: Date) async throws -> MailWaitingInput {
        MailWaitingInput(inbox: mails.filter { $0.value.date > cutoff }.map { .init(id: $0.key, subject: $0.value.subject, sender: $0.value.sender, date: $0.value.date, replied: false) }, sent: nil)
    }
}
#endif

func runMailTriageChecks() async {
    func eml(_ headers: String, _ body: String) -> Data {
        Data((headers + "\r\nMIME-Version: 1.0\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Transfer-Encoding: 8bit\r\n\r\n" + body).utf8)
    }
    func model(_ answer: String?) -> StubReflexModel {
        let stub = StubReflexModel()
        stub.answerHandler = { _, _ in answer }
        return stub
    }

    await checkAsync("Mail triage: an automatic no-reply invoice whose deadline is only in its PDF is something to do, whatever the model says") {
        let pdf = root.appendingPathComponent("triage-invoice.pdf")
        makePDF(["Stadtwerke Musterstadt\nRechnung 2026-118\nGesamtbetrag 84,20 Euro\nZahlbar bis zum 30. Mai 2026 auf das genannte Konto"], at: pdf)
        let mail = Data("""
        From: Stadtwerke <no-reply@stadtwerke.example>
        Subject: Ihr Dokument
        Auto-Submitted: auto-generated
        MIME-Version: 1.0
        Content-Type: multipart/mixed; boundary="b1"

        --b1
        Content-Type: text/plain; charset=utf-8

        Guten Tag, Ihr Dokument finden Sie im Anhang.
        --b1
        Content-Type: application/pdf; name="Dokument.pdf"
        Content-Disposition: attachment; filename="Dokument.pdf"
        Content-Transfer-Encoding: base64

        \(try Data(contentsOf: pdf).base64EncodedString(options: .lineLength76Characters))
        --b1--
        """.utf8)
        for (answer, failed) in [(nil, true), ("none", false)] as [(String?, Bool)] {
            let verdict = await MailTriage(model: model(answer)).judge(source: mail, replied: false)
            guard verdict.kind == .todo, verdict.deadline == "30. Mai 2026", verdict.unchecked.isEmpty, verdict.modelFailed == failed else { print("  \(verdict)"); return false }
        }
        let left = try fm.contentsOfDirectory(atPath: fm.temporaryDirectory.path).filter { $0.hasPrefix("pippa-mail-triage-") }
        return left.isEmpty
    }

    await checkAsync("Mail triage: the deadline is the one day behind a word such as \"bis\", as written; two different ones or a period give none") {
        let cases: [(String, String?)] = [
            ("Rechnung vom 12. Mai, zahlbar bis 30. Mai", "30. Mai"),
            ("Zahlbar bis 30. Mai, Widerspruch bis zum 15.06.", nil),
            ("Fällig am: 30.05.\nBitte zahlen Sie bis spätestens 30.05.2026.", "30.05.2026"),
            ("Rechnung für 01.04. bis 30.04.2026, zahlbar in 14 Tagen", nil),
            ("Your invoice is due by May 30.", "May 30"),
            ("Bitte geben Sie das Formular bis Freitag, 30. Mai ab.", "30. Mai"),
            ("Ferien vom 3. April bis Freitag, 17. April", nil),
            ("Ferien vom 3. April 2026 bis 17. April 2026", nil),
            ("Ferien vom 03.04 bis 17.04.", nil),
            ("Bitte überweisen Sie CHF 49.90 bis 30.05.", "30.05."),
            ("Ferien vom 2026-04-03 bis 2026-04-17", nil),
            ("Bitte zahlen Sie bis 30.05. 12:00 Uhr", "30.05."),
            ("Rechnung 123 bis zum 15.06.2026 bezahlen", "15.06.2026"),
        ]
        for (body, deadline) in cases {
            let verdict = await MailTriage(model: model("todo")).judge(source: eml("From: a@example.test\r\nSubject: Post", body), replied: false)
            guard verdict.deadline == deadline else { print("  \(body): \(verdict.deadline ?? "none")"); return false }
        }
        return true
    }

    await checkAsync("Mail triage: a newsletter without attachment or signal words is nothing, and the model is not asked") {
        let stub = model("todo")
        let mail = eml("From: News <news@example.test>\r\nSubject: Neuigkeiten\r\nList-Unsubscribe: <https://example.test/u>", "Unsere schönsten Wanderwege im Herbst.")
        let verdict = await MailTriage(model: stub).judge(source: mail, replied: false)
        return verdict.kind == .none && stub.receivedTexts.isEmpty
    }

    #if DEBUG || PIPPA_PROBES
    await checkAsync("Mail triage probe: the list is private and never overwritten, the score has the marks right and names no mail") {
        let now = Date()
        let secrets = ["Erfunden Absender", "erfunden@example.test", "Geheimer Betreff", "Erfundenes Konto", "acct-erfunden", "triage-list"]
        func one(_ n: Int, _ body: String?) -> (sender: String, subject: String, date: Date, source: Data?) {
            let subject = "Geheimer Betreff | \(n)"
            return ("Erfunden Absender <erfunden@example.test>", subject, now.addingTimeInterval(-Double(n) * 86_400),
                    body.map { eml("From: Erfunden Absender <erfunden@example.test>\r\nSubject: \(subject)", $0) })
        }
        // Newest first: found, missed with a deadline, wrong card, too large to read.
        let mail = FakeTriageMail(mails: [11: one(1, "antwort"), 12: one(2, "still"), 13: one(3, "antwort"), 14: one(4, nil)])
        let stub = StubReflexModel()
        stub.answerHandler = { text, _ in text.contains("antwort") ? "reply" : "none" }
        let file = root.appendingPathComponent("triage-list.txt")
        func run(_ mode: String) async -> (exitCode: Int32, stdout: String, stderr: String) {
            await MailTriageProbe.execute(["--mail-triage-probe", mode, file.path], mail: { mail }, model: stub, now: now)
        }
        let listed = await run("--list")
        let text = try String(contentsOf: file, encoding: .utf8)
        let mode = try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        var lines = text.components(separatedBy: "\n")
        let rows = lines.indices.filter { lines[$0].hasPrefix("[ ] ") }
        guard listed.exitCode == 0, mode == 0o600, rows.count == 4, lines[rows[0]].contains("| Geheimer Betreff / 1 #") else { print("  \(listed) \(text)"); return false }
        lines[rows[0]].replaceSubrange(lines[rows[0]].startIndex..<lines[rows[0]].index(lines[rows[0]].startIndex, offsetBy: 3), with: "[x]")
        lines[rows[1]].replaceSubrange(lines[rows[1]].startIndex..<lines[rows[1]].index(lines[rows[1]].startIndex, offsetBy: 3), with: "[!]")
        let marked = lines.joined(separator: "\n")
        try marked.write(to: file, atomically: false, encoding: .utf8)
        let again = await run("--list")
        let kept = try String(contentsOf: file, encoding: .utf8) == marked
        let scored = await run("--score")
        guard let report = try JSONSerialization.jsonObject(with: Data(scored.stdout.utf8)) as? [String: Any] else { return false }
        let expected = ["mails": 4, "days": 3, "needed": 2, "found": 1, "missed": 1, "missed_important": 1, "false_cards": 1, "not_judged": 1, "model_failures": 0]
        let wrong = expected.filter { report[$0.key] as? Int != $0.value }
        if !wrong.isEmpty { print("  \(scored.stdout)") }
        let output = [listed, again, scored].map { $0.stdout + $0.stderr }.joined()
        return again.exitCode == 2 && kept && scored.exitCode == 0 && wrong.isEmpty && !secrets.contains(where: output.contains)
    }
    #endif
}
