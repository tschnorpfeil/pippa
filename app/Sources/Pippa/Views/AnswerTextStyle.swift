import AppKit
import PippaCore

extension NSAttributedString.Key {
    /// A paragraph with the bar of a quote beside it, drawn by `AnswerTextView`.
    static let answerQuote = NSAttributedString.Key("app.pippa.quote")
    /// "\t•\t" before a list item: tabs that place the sign and are left out when the text is copied.
    static let answerMarker = NSAttributedString.Key("app.pippa.marker")
}

/// The chat's reading text for `AnswerTextView`: the same sizes and spacing as `MarkdownStyle.chat`.
@MainActor
enum AnswerTextStyle {
    static let ink = NSColor(Theme.ink), ink2 = NSColor(Theme.ink2), ink3 = NSColor(Theme.ink3)
    static let accent = NSColor(Theme.accent)
    static let body = NSFont.systemFont(ofSize: 14)
    static let code = NSFont.monospacedSystemFont(ofSize: 12.5, weight: .regular)
    static let quoteBar: CGFloat = 3, quoteText = quoteBar + Space.ml
    private static let step: CGFloat = 18

    static func isText(_ block: MarkdownBlock) -> Bool {
        switch block {
        case .paragraph, .heading, .quote: true
        // Boxes to tick are buttons (`MarkdownList`).
        case .list(let items, _): !items.contains { $0.check != nil }
        case .table, .code, .artifact, .rule: false
        }
    }

    /// `block` as text to append after `previous`, with the line break between them. `nil`: not a text block.
    static func text(_ block: MarkdownBlock, after previous: MarkdownBlock?) -> NSAttributedString? {
        // The line above already ends with its line spacing, except a heading's.
        var gap: CGFloat = 0
        if let previous { if case .heading = previous { gap = Space.l } else { gap = Space.l - Typo.reading } }
        let result = NSMutableAttributedString()
        if previous != nil { result.append(NSAttributedString(string: "\n", attributes: [.font: body])) }
        switch block {
        case .paragraph(let text):
            result.append(inline(text, font: body, color: ink, paragraph: paragraph(before: gap)))
        case .heading(let level, let text):
            let font = NSFont.systemFont(ofSize: level <= 1 ? 20 : level == 2 ? 17 : 14.5, weight: .semibold)
            result.append(inline(text, font: font, color: ink, paragraph: paragraph(before: previous == nil ? 0 : gap + Space.m, lineSpacing: 0)))
        case .quote(let text):
            let quote = NSMutableAttributedString(attributedString: inline(text, font: body, color: ink2, paragraph: paragraph(before: gap, indent: quoteText)))
            quote.addAttribute(.answerQuote, value: true, range: NSRange(location: 0, length: quote.length))
            result.append(quote)
        case .list(let items, let ordered):
            for (index, item) in items.enumerated() {
                if index > 0 { result.append(NSAttributedString(string: "\n", attributes: [.font: body])) }
                let marker = ordered ? "\(index + 1)." : "•"
                let font = NSFont.monospacedDigitSystemFont(ofSize: 14, weight: .regular)
                // Room for "99.", so the tenth item does not move the nine above it.
                let width = max(ordered ? 22 : 10, (marker as NSString).size(withAttributes: [.font: font]).width.rounded(.up))
                let start = CGFloat(item.indent) * step, text = start + width + Space.m
                let style = paragraph(before: index == 0 ? gap : Space.s - Typo.reading, indent: text)
                style.firstLineHeadIndent = 0
                style.tabStops = [NSTextTab(textAlignment: .right, location: start + width), NSTextTab(textAlignment: .left, location: text)]
                result.append(NSAttributedString(string: "\t\(marker)\t", attributes: [.font: font, .foregroundColor: ink3, .paragraphStyle: style, .answerMarker: true]))
                result.append(inline(item.text, font: body, color: ink, paragraph: style))
            }
        case .table, .code, .artifact, .rule: return nil
        }
        return result
    }

    static func code(_ text: String) -> NSAttributedString {
        let style = paragraph(before: 0, lineSpacing: 3)
        return NSAttributedString(string: text, attributes: [.font: code, .foregroundColor: ink, .paragraphStyle: style])
    }

    private static func paragraph(before: CGFloat, indent: CGFloat = 0, lineSpacing: CGFloat = Typo.reading) -> NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = lineSpacing
        style.paragraphSpacingBefore = before
        style.headIndent = indent
        style.firstLineHeadIndent = indent
        return style
    }

    /// Bold, italics and links; inline code reads as part of the sentence, at medium weight, never monospaced or boxed.
    private static func inline(_ text: String, font: NSFont, color: NSColor, paragraph: NSParagraphStyle) -> NSAttributedString {
        let result = NSMutableAttributedString(), parsed = MarkdownText.inline(text)
        for run in parsed.runs {
            // A line break inside a paragraph is not a new paragraph.
            let words = String(parsed[run.range].characters).replacingOccurrences(of: "\n", with: "\u{2028}")
            let intent = run.inlinePresentationIntent ?? []
            var styled = font
            if intent.contains(.stronglyEmphasized) { styled = .systemFont(ofSize: font.pointSize, weight: .bold) }
            else if intent.contains(.code), font == body { styled = .systemFont(ofSize: font.pointSize, weight: .medium) }
            if intent.contains(.emphasized) { styled = NSFont(descriptor: styled.fontDescriptor.withSymbolicTraits(.italic), size: styled.pointSize) ?? styled }
            var attributes: [NSAttributedString.Key: Any] = [.font: styled, .foregroundColor: color, .paragraphStyle: paragraph]
            if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
            if let link = run.link {
                attributes[.foregroundColor] = accent
                // One whose address is still being typed already looks like a link.
                if AnswerLink.opens(link) {
                    attributes[.link] = link
                    attributes[.toolTip] = AnswerLink.shown(link)
                }
            }
            result.append(NSAttributedString(string: words, attributes: attributes))
        }
        return result
    }
}

/// What a click on a link in an answer does. The model wrote the address, so only the web, a new mail and showing a
/// file in the Finder are possible: nothing is ever started by it.
@MainActor
enum AnswerLink {
    static func opens(_ url: URL) -> Bool { ["http", "https", "mailto", "file"].contains(url.scheme?.lowercased() ?? "") }

    static func shown(_ url: URL) -> String { url.isFileURL ? url.path : url.absoluteString }

    static func open(_ url: URL) {
        guard opens(url) else { return }
        if url.isFileURL { NSWorkspace.shared.activateFileViewerSelecting([url]) } else { NSWorkspace.shared.open(url) }
    }
}
