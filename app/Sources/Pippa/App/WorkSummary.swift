import Foundation

/// What Pippa did for an answer, in words: "3 files and 1 mail read · 24 s". Built from what her tools read, never
/// from the model's text.
enum WorkSummary {
    static func text(_ message: ChatMessage) -> String {
        if message.stopped == true { return T("Stopped", table: "App") }
        let time = message.duration.map(WorkView.time), read = reads(message.sources ?? [])
        if !read.isEmpty {
            let what = T("Read %@", table: "Answers", read.formatted(.list(type: .and).locale(Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en"))))
            return time.map { "\(what) · \($0)" } ?? what
        }
        let count = message.steps.count
        guard let time else {
            if count == 0 { return T("Thought it through", table: "App") }
            return count == 1 ? T("1 step", table: "App") : T("%lld steps", table: "App", count)
        }
        switch count {
        case 0: return T("Thought for %@", table: "App", time)
        case 1: return T("Worked for %@ · 1 step", table: "App", time)
        default: return T("Worked for %@ · %lld steps", table: "App", time, count)
        }
    }

    /// "2 files", "1 mail", "3 web pages".
    static func reads(_ sources: [ChatSource]) -> [String] {
        func count(_ kind: ChatSource.Kind) -> Int { sources.count { $0.kind == kind } }
        let files = count(.file), mails = count(.mail), pages = count(.web)
        return [
            files == 0 ? nil : files == 1 ? T("1 file", table: "Answers") : T("%lld files", table: "Answers", files),
            mails == 0 ? nil : mails == 1 ? T("1 mail", table: "Answers") : T("%lld mails", table: "Answers", mails),
            pages == 0 ? nil : pages == 1 ? T("1 web page", table: "Answers") : T("%lld web pages", table: "Answers", pages),
        ].compactMap { $0 }
    }

    /// The same step several times in a row is one line with a count.
    struct Group: Identifiable, Equatable {
        var steps: [ChatStep]
        var id: String { steps[0].id }
        var label: String { steps[0].label }
        var done: Bool { steps.allSatisfy(\.done) }
        var failed: Bool { steps.contains(where: \.failed) }
        var duration: TimeInterval? {
            let known = steps.compactMap(\.duration)
            return known.isEmpty ? nil : known.reduce(0, +)
        }
    }

    static func groups(_ steps: [ChatStep]) -> [Group] {
        steps.reduce(into: []) { groups, step in
            if let last = groups.last, last.label == step.label, last.failed == step.failed { groups[groups.count - 1].steps.append(step) } else { groups.append(Group(steps: [step])) }
        }
    }
}
