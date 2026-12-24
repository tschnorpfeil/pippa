import Foundation

/// What a step changed on the page, short: the lines that are new and the elements that are new. Both pages come from
/// `PippaMCPBrowserTool.seen`, so nothing here reaches the AI that the page itself would not.
struct BrowserChange: Equatable {
    static let maxText = 600

    var changed: Bool
    /// Another address, and nothing on it that was there before: then marking what is new says nothing.
    var isNewPage: Bool
    var text: String
    /// Refs of elements that were not there, or say something else now.
    var refs: Set<String>

    static func between(_ before: BrowserSnapshot, _ after: BrowserSnapshot) -> BrowserChange {
        let isElsewhere = !(URL(string: before.url).flatMap { old in URL(string: after.url).map { BrowserClickRules.sameDocument(old, $0) } } ?? false)
        var known: [Substring: Int] = [:]
        for line in before.text.split(separator: "\n") { known[line, default: 0] += 1 }
        var fresh: [Substring] = []
        var length = 0, isCut = false
        for line in after.text.split(separator: "\n") {
            if let count = known[line], count > 0 { known[line] = count - 1; continue }
            guard length < maxText else { isCut = true; continue }
            fresh.append(line)
            length += line.count + 1
        }
        var text = fresh.joined(separator: "\n")
        if text.count > maxText { text = String(text.prefix(maxText)); isCut = true }
        if isCut { text += " …" }

        func key(_ element: BrowserElementRef) -> String {
            [element.role, element.name, element.type ?? "", PippaMCPBrowserTool.isSensitive(element) ? "" : element.value ?? ""].joined(separator: "\u{1}")
        }
        var elements: [String: Int] = [:]
        for element in before.refs { elements[key(element), default: 0] += 1 }
        var refs = Set<String>()
        for element in after.refs {
            if let count = elements[key(element)], count > 0 { elements[key(element)] = count - 1 } else { refs.insert(element.ref) }
        }
        let isGone = known.values.contains { $0 > 0 } || elements.values.contains { $0 > 0 }
        return BrowserChange(changed: isElsewhere || !fresh.isEmpty || !refs.isEmpty || isGone, isNewPage: isElsewhere && refs.count == after.refs.count, text: text, refs: refs)
    }
}
