import Foundation

/// How much of an arriving answer is on screen. Models and networks send text in uneven pieces: a word, then four
/// hundred characters at once. Each piece is spread over the time it may take at most, so the text flows evenly and is
/// never further behind than that.
public struct AnswerPace: Sendable {
    /// A piece is on screen this many seconds after it arrived. With the screen's own steps (`step`) this stays well
    /// under the 300 ms the plan allows.
    public static let window = 0.2
    /// Seconds between two steps of the text: smooth for words that fade in, and the Mac stays free for the AI.
    public static let step = 1.0 / 30

    private var pending: [(end: Int, by: Double)] = []
    private var position = 0.0
    private var last: Double?
    private var due = 0
    /// UTF-8 length of what has arrived.
    public private(set) var total = 0

    public init() {}

    public mutating func arrived(_ total: Int, at now: Double) {
        guard total > self.total else { return }
        self.total = total
        pending.append((total, now + Self.window))
    }

    /// `wanted`: how far the text may be shown now. `due`: how far it has to be.
    public mutating func advance(to now: Double) -> (wanted: Int, due: Int) {
        let passed = min(0.1, max(0, now - (last ?? now - Self.step)))
        last = now
        while let first = pending.first, first.by <= now { due = first.end; pending.removeFirst() }
        // As fast as the piece in the greatest hurry needs, never faster: the rest keeps flowing behind it.
        let rate = pending.map { (Double($0.end) - position) / ($0.by - now + passed) }.max() ?? 0
        position = min(Double(total), max(position + max(0, rate) * passed, Double(due)))
        return (Int(position), due)
    }

    /// Everything is on screen: the answer ended, or nobody was looking.
    public mutating func finish() { pending = []; position = Double(total); due = total; last = nil }
}
