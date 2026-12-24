import AppKit
import PiRPC
import PippaCore
import SwiftUI

/// `Pippa --bench-answer`: how an answer reads while it comes in, measured in the real chat window off screen. It feeds
/// recorded chunk patterns through the chat's own event path and prints, per pattern, the main thread's processor time
/// for each update of the text, how far the text on screen is behind the source, and how even it flows. Made-up text only.
@MainActor
enum AnswerStreamBench {
    /// The limits of docs/pippa-10x.md ("A Answers").
    nonisolated static let updateLimit = 4.0, lagLimit = 300.0

    /// Told by `AnswerFlow` how much of the answer (UTF-8) it has just put on screen.
    static var shown: ((Int) -> Void)?

    struct Pattern {
        var name: String
        /// Milliseconds to wait before each piece of text.
        var chunks: [(wait: Double, text: String)]
        /// Only updates from this length on count for the time per update.
        var measuredFrom = 0
    }

    struct Result {
        var name: String
        var updates = 0
        var times: [Double] = [], lags: [Double] = [], steps: [Int] = []
        var pauses: [Double] = []
        /// All of the main thread's time while the answer came in, as a share of one core.
        var load = 0.0
        var mean: Double { times.isEmpty ? 0 : times.reduce(0, +) / Double(times.count) }
        var ok: Bool { mean <= updateLimit && (lags.max() ?? 0) <= lagLimit }

        var line: String {
            func f(_ value: Double) -> String { String(format: "%.1f", value) }
            return "\(name): \(updates) updates · main thread per update \(f(mean)) ms on average, \(f(percentile(times, 0.5))) ms median, \(f(percentile(times, 0.95))) ms p95, "
                + "\(f(times.max() ?? 0)) ms worst · behind the source \(f(percentile(lags, 0.5))) ms median, \(f(lags.max() ?? 0)) ms worst · "
                + "\(Int(percentile(steps.map(Double.init), 0.5))) characters per update median, \(steps.max() ?? 0) largest · "
                + "longest wait with text pending \(f(pauses.max() ?? 0)) ms · main thread busy \(Int(load * 100)) %"
        }
    }

    static func run() async -> Int32 {
        var results: [Result] = []
        // One pattern alone, for a profiler: PIPPA_BENCH_PATTERN=0…3.
        let only = ProcessInfo.processInfo.environment["PIPPA_BENCH_PATTERN"].flatMap(Int.init)
        for (index, pattern) in patterns().enumerated() where only == nil || only == index { results.append(await measure(pattern)) }
        for result in results { print("\(result.ok ? "PASS" : "FAIL") \(result.line)") }
        print("Limits: \(Int(updateLimit)) ms per update on average, \(Int(lagLimit)) ms behind the source.")
        return results.allSatisfy(\.ok) ? 0 : 1
    }

    // MARK: Patterns

    static func patterns() -> [Pattern] {
        func words(_ text: String, every wait: Double) -> [(Double, String)] {
            text.split(separator: " ", omittingEmptySubsequences: false).enumerated().map { (wait, ($0 == 0 ? "" : " ") + $1) }
        }
        let long = answer(10_000)
        let burst = answer(6_000)
        var bursts: [(Double, String)] = [], rest = Substring(burst)
        while !rest.isEmpty { bursts.append((450, String(rest.prefix(400)))); rest = rest.dropFirst(400) }
        return [
            Pattern(name: "one word every 30 ms", chunks: words(answer(1_800), every: 30)),
            Pattern(name: "bursts of 400 characters", chunks: bursts),
            Pattern(name: "10,000 characters with a table and code", chunks: words(long, every: 8), measuredFrom: 8_000),
            // What the window costs by itself while an answer runs.
            Pattern(name: "a pause of 3 seconds", chunks: [(3_000, "Ende")]),
        ]
    }

    /// At least `length` characters of an answer as small models write them.
    static func answer(_ length: Int) -> String {
        let section = """
        ## Nebenkosten und Fristen

        Die Abrechnung der **Hausverwaltung Berger** nennt eine Nachzahlung von **184,37 €**, zahlbar innerhalb von vier Wochen. \
        Mehr dazu steht auf der [Seite der Verbraucherzentrale](https://www.verbraucherzentrale.example/nebenkosten) und in deinem Mietvertrag.

        - **Heizung:** 812,40 €, etwas mehr als im Vorjahr, weil der Winter länger war
        - **Wasser:** 301,15 €, praktisch unverändert
        - **Müll und Reinigung:** 420,00 €, seit Januar mit dem neuen Anbieter

        """
        let table = """
        | Jahr | Vorauszahlung | Abrechnung | Ergebnis |
        |---|---:|---:|---:|
        | 2023 | 1.920,00 € | 1.874,12 € | −45,88 € |
        | 2024 | 1.920,00 € | 2.010,55 € | 90,55 € |
        | 2025 | 2.040,00 € | 2.224,37 € | 184,37 € |

        """
        let code = """
        ```swift
        let payments = [1920.0, 1920.0, 2040.0]
        let costs = [1874.12, 2010.55, 2224.37]
        for (paid, cost) in zip(payments, costs) {
            print(cost - paid)
        }
        ```

        """
        var text = "", round = 0
        while text.count < length {
            text += section + "\n" + (round % 3 == 1 ? table + "\n" : round % 3 == 2 ? code + "\n" : "")
            round += 1
        }
        return String(text.prefix(length))
    }

    // MARK: Measuring

    private static func measure(_ pattern: Pattern) async -> Result {
        Snapshots.reset()
        let chat = ChatModel.shared
        chat.showSample([Conversation(id: "bench", title: "Bench", updated: Date(), messages: [
            ChatMessage(role: .user, text: "Was steht in der Abrechnung?"), ChatMessage(role: .assistant, text: ""),
        ])], current: "bench", answering: true, writing: true)
        let window = NSWindow(contentRect: NSRect(x: -4000, y: -4000, width: 1240, height: 760),
                              styleMask: [.titled, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = NSHostingView(rootView: ChatView(chat: chat, setup: .shared))
        window.orderFrontRegardless()
        AnswerFlow.showsEverywhere = true
        defer { AnswerFlow.showsEverywhere = false; window.orderOut(nil); window.contentView = nil; Approvals.shared.dismiss("chat"); shown = nil; Snapshots.reset() }
        try? await Task.sleep(for: .seconds(1))

        var result = Result(name: pattern.name)
        var arrivals: [(end: Int, at: Double)] = [], onScreen = 0, lastChange = now(), next = 0, sent = 0, changed = false
        shown = { length in
            let time = now()
            guard length > onScreen else { return }
            changed = true
            result.steps.append(length - onScreen)
            // Waiting counts from the later of the last change and the oldest text not on screen yet.
            if next < arrivals.count { result.pauses.append((time - max(lastChange, arrivals[next].at)) * 1000) }
            while next < arrivals.count, arrivals[next].end <= length { result.lags.append((time - arrivals[next].at) * 1000); next += 1 }
            onScreen = length
            lastChange = time
        }
        let clock = PassClock { milliseconds in
            guard changed else { return }
            changed = false
            result.updates += 1
            if onScreen >= pattern.measuredFrom { result.times.append(milliseconds) }
        }
        let startCPU = threadTime(), start = now()
        var due = start
        for chunk in pattern.chunks {
            due += chunk.wait / 1000
            let rest = due - now()
            if rest > 0.0005 { try? await Task.sleep(for: .seconds(rest)) } else { await Task.yield() }
            sent += chunk.text.utf8.count
            arrivals.append((sent, now()))
            chat.apply(.textDelta(chunk.text), in: "bench")
        }
        let end = now() + 2
        while onScreen < sent, now() < end { try? await Task.sleep(for: .milliseconds(10)) }
        result.load = (threadTime() - startCPU) / max(0.001, now() - start)
        clock.stop()
        if onScreen < sent { result.lags.append(.infinity) }
        return result
    }

    nonisolated static func now() -> Double { ProcessInfo.processInfo.systemUptime }

    /// Processor time of this thread in seconds. Waiting for a core does not count, but on a busy Mac the same work took
    /// up to three times as long: compare two builds in turns, and judge the limits on a quiet Mac.
    nonisolated static func threadTime() -> Double { Double(clock_gettime_nsec_np(CLOCK_THREAD_CPUTIME_ID)) / 1e9 }

    nonisolated static func percentile(_ values: [Double], _ share: Double) -> Double {
        guard !values.isEmpty else { return 0 }
        let sorted = values.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * share))]
    }

    /// Calls back at the end of each pass of the main run loop with the processor time it took: the text's own work, SwiftUI's
    /// layout and the drawing that Core Animation commits.
    @MainActor
    private final class PassClock {
        private var observers: [CFRunLoopObserver] = []
        private var started = threadTime()

        init(_ ended: @escaping (Double) -> Void) {
            let begin = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.afterWaiting.rawValue, true, CFIndex.min) { [weak self] _, _ in
                MainActor.assumeIsolated { self?.started = threadTime() }
            }
            let finish = CFRunLoopObserverCreateWithHandler(nil, CFRunLoopActivity.beforeWaiting.rawValue, true, CFIndex.max) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    let time = threadTime()
                    ended((time - self.started) * 1000)
                    self.started = time
                }
            }
            observers = [begin, finish].compactMap { $0 }
            for observer in observers { CFRunLoopAddObserver(CFRunLoopGetMain(), observer, .commonModes) }
        }

        func stop() { observers.forEach(CFRunLoopObserverInvalidate); observers = [] }
    }
}
