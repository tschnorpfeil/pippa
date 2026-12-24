/// The number each ordered item prints: the one written, so a list interrupted by blank lines or sub-bullets goes on.
/// A repeated number ("1. 1. 1.", as Markdown allows) counts up.
struct ListNumbers {
    private var last: [Int: (written: Int, shown: Int)] = [:]

    mutating func next(_ item: MarkdownBlock.Item) -> Int {
        let written = item.number ?? 1, level = min(item.indent, 3)
        let shown = last[level].map { $0.written == written ? $0.shown + 1 : written } ?? written
        last = last.filter { $0.key < level }
        last[level] = (written, shown)
        return shown
    }

    /// Anything but a list ends the numbering.
    mutating func reset() { last = [:] }
}
