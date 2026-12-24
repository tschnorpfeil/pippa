import AppKit
import PippaCore
import SwiftUI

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

    /// The whole answer. `formatted`: with its tables, lists and bold words as well; every app takes what it can show.
    static func put(_ markdown: String, formatted: Bool, on pasteboard: NSPasteboard = .general) {
        let rtf = formatted ? AnswerExport.rtf(markdown) : nil
        pasteboard.clearContents()
        if let rtf {
            pasteboard.setData(rtf, forType: .rtf)
            if let text = NSAttributedString(rtf: rtf, documentAttributes: nil), let html = data(text, .html) { pasteboard.setData(html, forType: .html) }
        }
        pasteboard.setString(AnswerExport.plain(markdown), forType: .string)
    }

    static func data(_ text: NSAttributedString, _ type: NSAttributedString.DocumentType) -> Data? {
        try? text.data(from: NSRange(location: 0, length: text.length), documentAttributes: [.documentType: type, .characterEncoding: String.Encoding.utf8.rawValue])
    }
}

/// Copies an answer as it looks; the small arrow beside it has the other ways.
struct CopyAnswerButton: View {
    var markdown: String
    /// Only the symbol, in a narrow window.
    var compact = false
    private let copiedState = State(initialValue: false)
    private let hoverState = State(initialValue: false)

    init(markdown: String, compact: Bool = false) { self.markdown = markdown; self.compact = compact }

    var body: some View {
        let copied = copiedState.wrappedValue
        HStack(spacing: 0) {
            GhostButton(title: copied ? T("Copied", table: "App") : T("Copy", table: "App"), symbol: copied ? "checkmark" : "doc.on.doc", compact: compact) {
                copy { AnswerCopy.put(markdown, formatted: true) }
            }
            Menu {
                Button(T("Copy with Formatting", table: "Answers")) { copy { AnswerCopy.put(markdown, formatted: true) } }
                Button(T("Copy as Plain Text", table: "Answers")) { copy { AnswerCopy.put(markdown, formatted: false) } }
                Button(T("Copy as Markdown", table: "Answers")) { CopyButton.copy(markdown, flag: copiedState) }
            } label: {
                Image(systemName: "chevron.down").font(Typo.caption.weight(.semibold)).imageScale(.small)
                    .foregroundStyle(hoverState.wrappedValue ? Theme.ink2 : Theme.ink3)
                    .frame(width: 18, height: 24)
                    .background(hoverState.wrappedValue ? Theme.rowHover : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                    .contentShape(Rectangle())
            }
            .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
            .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
            .help(T("More ways to copy", table: "Answers"))
            .accessibilityLabel(T("More ways to copy", table: "Answers"))
        }
    }

    private func copy(_ put: () -> Void) {
        put()
        CopyButton.confirm(copiedState)
    }
}
