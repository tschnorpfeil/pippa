import AppKit
import PippaCore

/// An answer or a passage of it on the pasteboard: formatted for Mail, Pages or Word, as plain words for everything else.
/// Neither has Markdown signs or the chat's own colours, which would be white text in dark mode.
@MainActor
enum AnswerCopy {
    /// The passage without the chat's own drawing: a print font, list signs in the text, links kept.
    static func formatted(_ text: NSAttributedString) -> NSAttributedString {
        let result = NSMutableAttributedString(attributedString: AnswerTextView.withSigns(text))
        let all = NSRange(location: 0, length: result.length)
        result.enumerateAttributes(in: all) { attributes, range, _ in
            let font = attributes[.font] as? NSFont ?? AnswerTextStyle.body
            let traits = font.fontDescriptor.symbolicTraits
            var descriptor = traits.contains(.monoSpace) ? NSFontDescriptor(name: "Menlo-Regular", size: 11) : NSFontDescriptor(name: "HelveticaNeue", size: font.pointSize > 15 ? font.pointSize - 1 : 13)
            descriptor = descriptor.withSymbolicTraits(traits.intersection([.bold, .italic]))
            var kept: [NSAttributedString.Key: Any] = [.font: NSFont(descriptor: descriptor, size: 0) ?? font]
            kept[.link] = attributes[.link]
            kept[.strikethroughStyle] = attributes[.strikethroughStyle]
            let paragraph = NSMutableParagraphStyle()
            paragraph.paragraphSpacing = 6
            if attributes[.answerQuote] != nil { paragraph.headIndent = 18; paragraph.firstLineHeadIndent = 18 }
            kept[.paragraphStyle] = paragraph
            result.setAttributes(kept, range: range)
        }
        return result
    }

    static func data(_ text: NSAttributedString, _ type: NSAttributedString.DocumentType) -> Data? {
        try? text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type, .characterEncoding: String.Encoding.utf8.rawValue])
    }
}
