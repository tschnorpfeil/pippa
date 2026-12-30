import Foundation

// A developer probe: compiled only into debug builds and builds with `PIPPA_PROBES` (scripts/build-app.sh), never shipped.
#if DEBUG || PIPPA_PROBES

/// What the triage probe asks Mail. Every call only reads.
public protocol MailTriageProbeMail: Sendable {
    func inboxAccounts() async throws -> [MailAccountInfo]
    func arrivedIDs(account: String, place: Int, since cutoff: Date) async throws -> [Int]
    func arrivedMail(account: String, place: Int, mailID: Int) async throws -> ArrivedMail?
    func waiting(account: String, since cutoff: Date) async throws -> MailWaitingInput
}

extension MailAccountScript.Live: MailTriageProbeMail {}

extension SystemIntegrations {
    /// The real Mail for `Pippa --mail-triage-probe` only.
    public var mailTriageProbe: any MailTriageProbeMail { MailAccountScript.Live() }
}

/// Developer measurement of `MailTriage` on real mail: `--list` writes the newest inbox mails into a private file for
/// the owner to mark, `--score` judges exactly those and compares. The marks are made without seeing Pippa's verdict.
/// stdout and stderr hold numbers and fixed words only: no subject, sender, account or path.
public enum MailTriageProbe {
    static let mostMails = 200
    /// Days back, the next one only when the last held fewer than `mostMails`.
    static let windows = [7, 14, 30, 60]

    public static let usage = """
        usage: Pippa --mail-triage-probe (--list | --score) <file>
          --list   writes the \(mostMails) newest inbox mails of all accounts (at most \(windows.last!) days back) into a new file that
                   only you can read, one line each, to be marked by hand. An existing file is never overwritten.
          --score  judges exactly the mails in that file as if they had just arrived and prints numbers as JSON.
          Both only read from Mail, which has to be open. Nothing leaves this Mac.
        """

    static let guide = """
        # Mark each mail as it was when it arrived, even if you have dealt with it since:
        #   [x] it needed a step from you (an answer, a form, an appointment, ...)
        #   [!] the step was a payment or had a deadline
        #   [ ] nothing to do
        # Leave the rest of each line as it is. Delete this file when you are done.
        """

    struct UsageError: Error { let message: String }

    /// One line of the file. `key` names the mail for `--score` without saying anything to a reader.
    struct Entry: Equatable {
        enum Mark: Equatable { case nothing, step, important }
        var account: String, mailID: Int, date: Date, mark: Mark = .nothing

        var key: String { Data("\(mailID) \(Int(date.timeIntervalSince1970)) \(account)".utf8).base64EncodedString() }

        init(account: String, mailID: Int, date: Date) { self.account = account; self.mailID = mailID; self.date = date }

        init?(line: Substring) {
            guard line.first == "[", let close = line.firstIndex(of: "]"), let hash = line.range(of: " #", options: .backwards), hash.lowerBound > close,
                  let data = Data(base64Encoded: line[hash.upperBound...].trimmingCharacters(in: .whitespaces)) else { return nil }
            let parts = String(decoding: data, as: UTF8.self).split(separator: " ", maxSplits: 2)
            guard parts.count == 3, let mailID = Int(parts[0]), let seconds = Int(parts[1]) else { return nil }
            self.init(account: String(parts[2]), mailID: mailID, date: Date(timeIntervalSince1970: TimeInterval(seconds)))
            switch line[line.index(after: line.startIndex)..<close].trimmingCharacters(in: .whitespaces).lowercased() {
            case "": mark = .nothing
            case "x": mark = .step
            case "!": mark = .important
            default: return nil
            }
        }
    }

    /// `mail` is only made after the arguments parsed and the file was checked.
    public static func execute(_ arguments: [String], mail: () -> any MailTriageProbeMail, model: any LocalReflexModel = AppleFoundationReflex(),
                               now: Date = Date()) async -> (exitCode: Int32, stdout: String, stderr: String) {
        if arguments.contains("--help") || arguments.contains("-h") { return (0, usage, "") }
        do {
            guard arguments.count == 3, arguments[0] == "--mail-triage-probe", !arguments[2].hasPrefix("--") else { throw UsageError(message: "One of --list and --score, and a file.") }
            let file = URL(fileURLWithPath: arguments[2])
            let report: [String: Any]
            switch arguments[1] {
            case "--list":
                guard (try? FileManager.default.attributesOfItem(atPath: file.path)) == nil else { throw UsageError(message: "The file is there already; nothing is overwritten.") }
                report = try await list(into: file, mail: mail(), now: now)
            case "--score":
                guard let text = try? String(contentsOf: file, encoding: .utf8) else { throw UsageError(message: "The file cannot be read.") }
                report = await score(try entries(in: text), mail: mail(), model: model)
            default: throw UsageError(message: "One of --list and --score, and a file.")
            }
            return (report["mails"] as? Int == 0 || report["mails"] as? Int == report["not_judged"] as? Int ? 1 : 0, MailMoveProbe.json(report), "")
        } catch let error as UsageError {
            return (2, "", error.message + "\n" + usage)
        } catch {
            return (1, MailMoveProbe.json(["error": MailMover.describe(error)]), "")
        }
    }

    static func entries(in text: String) throws -> [Entry] {
        var out: [Entry] = []
        for (index, line) in text.split(separator: "\n", omittingEmptySubsequences: false).enumerated() where !line.hasPrefix("#") && line.contains(where: { !$0.isWhitespace }) {
            guard let entry = Entry(line: line) else { throw UsageError(message: "Line \(index + 1) cannot be read: [ ], [x] or [!] in front, the key at the end.") }
            out.append(entry)
        }
        return out
    }

    // MARK: --list

    static func list(into file: URL, mail: any MailTriageProbeMail, now: Date) async throws -> [String: Any] {
        // The first Apple Event after Mail sat idle may time out: asked once more, as in the other probes.
        let accounts: [MailAccountInfo]
        do { accounts = try await mail.inboxAccounts() } catch MailAccountProblem.timeout { accounts = try await mail.inboxAccounts() }
        var failed = Set(accounts.filter(\.id.isEmpty).map(\.id)), days = 0, slowest = 0.0
        for window in windows {
            days = window
            var count = 0
            for (index, account) in accounts.enumerated() where !failed.contains(account.id) {
                let start = ContinuousClock.now
                do { count += try await mail.arrivedIDs(account: account.id, place: index + 1, since: now.addingTimeInterval(-Double(window) * 86_400)).count }
                catch { failed.insert(account.id) }
                slowest = max(slowest, seconds(since: start))
            }
            if count >= mostMails { break }
        }
        var found: [(entry: Entry, sender: String, subject: String)] = []
        for account in accounts where !failed.contains(account.id) {
            do {
                for one in try await mail.waiting(account: account.id, since: now.addingTimeInterval(-Double(days) * 86_400)).inbox {
                    if let date = one.date { found.append((Entry(account: account.id, mailID: one.id, date: date), one.sender, one.subject)) }
                }
            } catch { failed.insert(account.id) }
        }
        found = Array(found.sorted { $0.entry.date > $1.entry.date }.prefix(mostMails))
        if !found.isEmpty {
            let format = DateFormatter()
            format.locale = Locale(identifier: "en_US_POSIX")
            format.dateFormat = "yyyy-MM-dd HH:mm"
            func field(_ text: String) -> String {
                String(text.replacingOccurrences(of: "|", with: "/").split { $0.isWhitespace || $0.isNewline }.joined(separator: " ").prefix(120))
            }
            let lines = found.map { "[ ] \(format.string(from: $0.entry.date)) | \(field($0.sender)) | \(field($0.subject)) #\($0.entry.key)" }
            try writePrivately(Data((guide + "\n\n" + lines.joined(separator: "\n") + "\n").utf8), to: file)
        }
        return ["probe": "mail-triage-probe", "mails": found.count, "days_back": days, "accounts": accounts.count,
                "accounts_not_read": accounts.count(where: { failed.contains($0.id) }), "longest_read_s": rounded(slowest)]
    }

    /// A new file only its owner can read from the first byte on.
    private static func writePrivately(_ data: Data, to file: URL) throws {
        let descriptor = open(file.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw UsageError(message: errno == EEXIST ? "The file is there already; nothing is overwritten." : "The file cannot be written.") }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        do { try handle.write(contentsOf: data); try handle.close() } catch { throw UsageError(message: "The file could not be written to the end.") }
    }

    // MARK: --score

    static func score(_ entries: [Entry], mail: any MailTriageProbeMail, model: any LocalReflexModel) async -> [String: Any] {
        var accounts: [MailAccountInfo] = []
        do { accounts = try await mail.inboxAccounts() } catch { accounts = (try? await mail.inboxAccounts()) ?? [] }
        let triage = MailTriage(model: model)
        var found = 0, missed = 0, missedImportant = 0, wrong = 0, notJudged = 0, modelFailures = 0, repliedSince = 0, unchecked = 0
        var reads: [Double] = [], judged: [Double] = []
        for entry in entries {
            var kind: MailTriage.Kind?
            if let index = accounts.firstIndex(where: { $0.id == entry.account }) {
                let start = ContinuousClock.now
                let arrived = try? await mail.arrivedMail(account: entry.account, place: index + 1, mailID: entry.mailID)
                reads.append(seconds(since: start))
                if arrived?.replied == true { repliedSince += 1 }
                if let source = arrived?.source {
                    let start = ContinuousClock.now
                    // As when it arrived: a mail answered since then would otherwise always count as nothing to do.
                    let verdict = await triage.judge(source: source, replied: false)
                    judged.append(seconds(since: start))
                    kind = verdict.kind
                    unchecked += verdict.unchecked.count
                    if verdict.modelFailed { modelFailures += 1 }
                }
            }
            if kind == nil { notJudged += 1 }
            let isCard = kind == .reply || kind == .todo
            switch (entry.mark, isCard) {
            case (.nothing, true): wrong += 1
            case (.nothing, false): break
            case (_, true): found += 1
            case (let mark, false): missed += 1; if mark == .important { missedImportant += 1 }
            }
        }
        let dates = entries.map(\.date)
        let days = max(1, ((dates.max() ?? .distantPast).timeIntervalSince(dates.min() ?? .distantPast) / 86_400).rounded(.up))
        func mean(_ values: [Double]) -> Double { values.isEmpty ? 0 : values.reduce(0, +) / Double(values.count) }
        return ["probe": "mail-triage-probe", "mails": entries.count, "days": Int(days), "needed": found + missed, "found": found, "missed": missed,
                "missed_important": missedImportant, "false_cards": wrong, "false_cards_per_day": rounded(Double(wrong) / days), "not_judged": notJudged,
                "attachments_not_checked": unchecked, "model_failures": modelFailures, "replied_since": repliedSince, "longest_read_s": rounded(reads.max() ?? 0),
                "mean_read_s": rounded(mean(reads)), "mean_judge_s": rounded(mean(judged))]
    }

    private static func seconds(since start: ContinuousClock.Instant) -> Double { (ContinuousClock.now - start) / .seconds(1) }
    /// A decimal number, so that JSON does not print 0.35999999999999999.
    private static func rounded(_ value: Double) -> NSDecimalNumber { NSDecimalNumber(string: String(format: "%.2f", locale: Locale(identifier: "en_US_POSIX"), value)) }
}
#endif
