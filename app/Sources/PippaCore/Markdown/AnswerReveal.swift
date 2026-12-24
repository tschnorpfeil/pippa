import Foundation

/// An answer as it appears: takes the source as it grows and gives the blocks to show now. Text flows evenly
/// (`AnswerPace`), ends at whole words, and never shows a sign that styling takes back (`MarkdownTail`).
public struct AnswerReveal: Sendable {
    private var pace = AnswerPace()
    private var stream = MarkdownStream()
    private var source = ""
    /// The line the visible end is in, and how many marks opened the code it starts in (0: no code).
    private var line = 0
    private var fence = 0
    /// UTF-8 length of the source that is on screen.
    public private(set) var shown = 0
    /// The same, counting signs that never show: an address being typed is not text that is missing.
    public private(set) var accounted = 0
    public private(set) var finished = false

    public init() {}

    /// Blocks no later text can change.
    public var closed: [MarkdownBlock] { stream.closed }
    /// The blocks still being written, styled as they will look when they are done.
    public private(set) var open: [MarkdownBlock] = []
    public var blocks: [MarkdownBlock] { closed + open }
    /// Counts up when a text did not continue the last one and everything starts over.
    public var restarts: Int { stream.restarts + replaced }
    private var replaced = 0

    /// The source at `now`. Returns whether something on screen changes.
    public mutating func update(_ text: String, at now: Double) -> Bool {
        begin(text)
        pace.arrived(text.utf8.count, at: now)
        let (wanted, due) = pace.advance(to: now)
        guard max(wanted, due) > shown else { return false }
        var copy = text
        let (line, fence, end, hidden) = copy.withUTF8 { bytes -> (Int, Int, Int, Bool) in
            var line = self.line, fence = self.fence
            while let newline = bytes[line...].firstIndex(of: UInt8(ascii: "\n")), newline < max(wanted, due) {
                fence = Self.fence(after: bytes[line..<newline], in: fence)
                line = newline + 1
            }
            let cut = MarkdownTail.cut(bytes, line: line, wanted: max(wanted, line), due: due, fence: fence)
            // Signs without a letter or digit among them are nothing a reader waits for.
            let readable = bytes[min(cut.end, due)..<due].contains { $0 >= 0x80 || (0x30...0x39).contains($0) || (0x41...0x5A).contains($0) || (0x61...0x7A).contains($0) }
            return (line, fence, cut.end, cut.hidden || !readable)
        }
        self.line = line
        self.fence = fence
        accounted = max(accounted, end, hidden ? due : 0)
        guard end > shown else { return false }
        shown = end
        stream.update(String(text[..<text.utf8.index(text.startIndex, offsetBy: end)]))
        open = MarkdownTail.settled(stream.open)
        return true
    }

    /// Everything at once: the answer ended or was stopped, or the window was hidden.
    public mutating func finish(_ text: String, ended: Bool = true) -> Bool {
        begin(text)
        let changed = shown < text.utf8.count || finished != ended
        pace.arrived(text.utf8.count, at: 0)
        pace.finish()
        stream.update(text)
        open = ended ? stream.open : MarkdownTail.settled(stream.open)
        shown = text.utf8.count
        accounted = shown
        finished = ended
        // Where the next piece goes on.
        var copy = text
        (line, fence) = copy.withUTF8 { bytes in
            var line = self.line, fence = self.fence
            while let newline = bytes[line...].firstIndex(of: UInt8(ascii: "\n")) {
                fence = Self.fence(after: bytes[line..<newline], in: fence)
                line = newline + 1
            }
            return (line, fence)
        }
        return changed
    }

    private mutating func begin(_ text: String) {
        if !MarkdownStream.continues(text, source, count: source.utf8.count) {
            let count = restarts + 1
            self = AnswerReveal()
            replaced = count
        }
        source = text
    }

    /// Three marks or more open code; only as many close it again (`MarkdownLineState`).
    private static func fence(after line: Slice<UnsafeBufferPointer<UInt8>>, in fence: Int) -> Int {
        let marks = line.drop { $0 == 0x20 || $0 == 0x09 }.prefix { $0 == UInt8(ascii: "`") }.count
        return marks < max(3, fence) ? fence : fence == 0 ? marks : 0
    }
}
