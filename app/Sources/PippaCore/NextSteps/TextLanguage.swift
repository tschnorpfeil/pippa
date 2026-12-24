import Foundation
import NaturalLanguage

/// The language a text is written in, worked out on this Mac.
public enum TextLanguage {
    /// "de", "en", "fr"…; `nil` when the text is too short or mixed to say. `among`: only these are possible.
    public static func code(of text: String, among: [String]? = nil) -> String? {
        let words = InlineText.plain(String(text.prefix(4_000)))
        guard words.contains(where: \.isLetter) else { return nil }
        let recognizer = NLLanguageRecognizer()
        if let among { recognizer.languageConstraints = among.map(NLLanguage.init(rawValue:)) }
        recognizer.processString(words)
        guard let (language, share) = recognizer.languageHypotheses(withMaximum: 1).first, share >= 0.5 else { return nil }
        return language.rawValue
    }
}
