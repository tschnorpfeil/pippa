import Foundation

/// What Pi gets at the start of each turn of a run. Beside the person's words stand only Pippa's own notes on what
/// happened. They may quote a tool's answer, so an address in them is not one the person gave (`webGuard`).
public enum TaskMessages {
    /// `run` as it was claimed, `steps` after the call the person allowed was made.
    public static func next(_ task: PippaTask, _ run: TaskRun, _ steps: [TaskStep]) -> String {
        guard run.begun else {
            return [task.goal, task.doneWhen.map { "Done when: " + $0 }, started(task, run), notes(run, steps)].compactMap { $0 }.joined(separator: "\n\n")
        }
        return [notes(run, steps), "Go on with the task: " + task.title + ". When its goal is reached, call task_done with the whole result."]
            .compactMap { $0 }.joined(separator: "\n\n")
    }

    /// Why it starts now. What is new itself comes from `task_news`: it holds words of others.
    private static func started(_ task: PippaTask, _ run: TaskRun) -> String? {
        guard task.trigger != nil else { return nil }
        guard let count = run.entryCount else { return "This task starts by itself at its time. It is that time now." }
        return "This task starts by itself when something is new. \(count) new now: call task_news first. Handle only these."
    }

    private static func notes(_ run: TaskRun, _ steps: [TaskStep]) -> String? {
        var notes: [String] = []
        if run.interrupted {
            let made = steps.filter { $0.state == .finished && !$0.isYes }.suffix(10), open = steps.filter { $0.state == .unclear }
            notes.append("You were interrupted. Results of your last calls may be missing here."
                + (made.isEmpty ? "" : "\nAlready made, never repeat:\n" + made.map(line).joined(separator: "\n"))
                + (open.isEmpty ? "" : "\nNot clear whether these happened. Look first with a tool that reads; only if it did not happen, make the same call again:\n"
                    + open.map(line).joined(separator: "\n")))
        }
        switch run.arrival {
        case .news?: notes.append("What you waited for may be here: \(run.entryCount ?? 0) new. Call task_news first. If it is something else, wait again.")
        case .time?: notes.append("The time you waited for has come.")
        case .nothing?: notes.append("Nothing new came until the end you set for waiting. Go on without it, or finish and say so.")
        case nil: break
        }
        if let answer = run.answer { notes.append(told(answer, steps)) }
        return notes.isEmpty ? nil : notes.joined(separator: "\n\n")
    }

    private static func told(_ answer: TaskAnswer, _ steps: [TaskStep]) -> String {
        let asked = answer.question.title
        switch (answer.question.kind, answer.reply) {
        case (.call(let key), .yes):
            let step = steps.first { $0.key == key }
            if let step, step.state == .unclear {
                return "The person said yes and Pippa made this call, but it is not clear whether it took effect. Look first with a tool that reads:\n" + line(step)
            }
            guard let step, step.state == .finished else {
                return "The person said yes to: \(asked). The call did not take effect. Look how things are, then decide."
            }
            return "The person said yes and Pippa made this call:\n" + line(step)
        case (.call(let key), _) where steps.first(where: { $0.key == key })?.isRepeat == true:
            return "It was not clear whether this had already happened. The person looked and does not want it made again:\n"
                + (steps.first { $0.key == key }.map(line) ?? "")
        case (.call, _): return "The person said no to: \(asked). Nothing happened. Do not try another way to do the same."
        case (.pi(_, "confirm"), .yes):
            return "The person said yes to: \(asked)\n\(answer.question.message)\nMake exactly the same call again now."
        case (.pi(_, "confirm"), _): return "The person said no to: \(asked). Do not try another way to do the same."
        case (.pi, .text(let words)): return "You asked: \(asked)\nThe person answered: \(quoted(words)). Do not ask this again."
        case (.pi, _): return "You asked: \(asked)\nThe person gave no answer. Take the most reasonable reading and say in the result what you assumed."
        case (.page, .yes): return "The person says they are done with the page. Call browse with action snapshot and go on from what it shows."
        case (.stuck, .text(let words)), (.page, .text(let words)): return "The person says: \(quoted(words))"
        case (.page, _): return "The person did not finish what the page asked of them. Go on without it, or finish and say so."
        case (.stuck, _): return "The person wants you to try again."
        }
    }

    private static func line(_ step: TaskStep) -> String {
        "- \(step.tool) \((step.note ?? step.arguments).prefix(400))" + (step.state == .finished ? " → " + (step.result ?? "").prefix(400) : "")
    }
    private static func quoted(_ text: String) -> String {
        (try? JSONSerialization.data(withJSONObject: [text], options: .withoutEscapingSlashes)).map { String(String(decoding: $0, as: UTF8.self).dropFirst().dropLast()) } ?? text
    }
}
