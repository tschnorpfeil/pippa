import Foundation

/// One or two short questions the person might ask next, written by the on-device model from their question and the
/// answer. The model only proposes; each proposal has to pass every rule here, and most of what it gets wrong (another
/// language, a question back to the person, a number it made up) never shows.
public enum FollowUpQuestions {
    public static let most = 2
    static let length = 10...64

    /// A question that begins with one of these only asks. Everything else goes into the composer instead of out.
    static let asks: Set<String> = [
        "was", "wie", "wann", "wo", "woher", "wohin", "warum", "wieso", "weshalb", "welche", "welcher", "welches", "welchen", "welchem", "wer", "wen", "wem", "wessen",
        "wieviel", "wieviele", "womit", "wofür", "worauf", "woran", "wozu",
        "what", "how", "when", "where", "why", "which", "who", "whom", "whose",
    ]
    /// How the other questions begin that a person asks. A closed list: a proposal that begins otherwise is dropped.
    private static let begins: Set<String> = asks.union([
        "gibt", "ist", "sind", "hat", "haben", "habe", "kann", "können", "kannst", "muss", "müssen", "darf", "dürfen", "soll", "sollte", "sollten", "lohnt", "gilt", "gelten", "reicht",
        "bis", "ab", "ob", "is", "are", "does", "do", "did", "can", "could", "should", "must", "may", "has", "have", "will",
    ])
    /// Talking to the person instead of for them.
    private static let toThePerson = ["möchtest du", "willst du", "brauchst du", "soll ich dir", "soll ich ihnen", "kann ich dir", "kann ich ihnen", "möchten sie", "wollen sie",
                                      "hast du", "do you", "would you", "can i help", "should i", "shall i", "are you", "have you"]

    public static func steps(from raw: [String], question: String, answer: String, asked: [String] = [], language: String) -> [NextStep] {
        var kept: [String] = []
        for line in raw.flatMap({ $0.components(separatedBy: .newlines) }) {
            guard kept.count < most, let proposal = check(line, question: question, answer: answer, asked: asked + kept, language: language) else { continue }
            kept.append(proposal)
        }
        return kept.map { text in
            let reads = text.lowercased().split { !$0.isLetter }.first.map { asks.contains(String($0)) } ?? false
            let ask = L("Answer this question for me.", table: "Core", language: language)
            // The model made it from the answer: it goes along as a passage, not as the person's words.
            return NextStep(kind: .question, title: text, action: reads ? .send(ask) : .fill(ask), along: QuestionContext(quotes: [text]))
        }
    }

    /// The proposal cleaned up, or `nil`.
    static func check(_ line: String, question: String, answer: String, asked: [String], language: String) -> String? {
        let text = line.replacingOccurrences(of: #"^\s*([-*•]|\d+[.):])\s*"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "`", with: "")
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'“”„‚‘’«» \t"))
            .split(separator: " ").joined(separator: " ")
        guard length.contains(text.count), text.hasSuffix("?"), text.filter({ $0 == "?" }).count == 1, !text.contains(where: { "<>[]{}|\\#:/".contains($0) }),
              text.first?.isLetter == true else { return nil }
        let lower = text.lowercased(), all = tokens(text)
        guard (3...11).contains(all.count), let first = all.first, begins.contains(first), !toThePerson.contains(where: lower.contains) else { return nil }
        guard TextLanguage.code(of: text, among: ["de", "en", "fr", "es", "it", "nl"]) == language else { return nil }
        // Numbers and names of days come from the answer, never from the model.
        let known = question + " " + answer
        let numbers = Set(known.split { !$0.isNumber }.map(String.init))
        guard text.split(whereSeparator: { !$0.isNumber }).allSatisfy({ numbers.contains(String($0)) }) else { return nil }
        // About this answer, and not the question again.
        let content = stems(text), here = stems(known)
        guard !content.isEmpty, !content.isDisjoint(with: here) else { return nil }
        guard !(asked + [question]).contains(where: { repeats(content, stems($0)) }) else { return nil }
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    private static func repeats(_ a: Set<String>, _ b: Set<String>) -> Bool {
        guard !a.isEmpty, !b.isEmpty else { return false }
        return Double(a.intersection(b).count) / Double(min(a.count, b.count)) > 0.66
    }

    private static func tokens(_ text: String) -> [String] { text.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init) }

    /// The longer words by how they begin: "Abrechnung" and "Abrechnungen" are the same.
    private static func stems(_ text: String) -> Set<String> {
        Set(tokens(text).filter { $0.count >= 4 && !begins.contains($0) && !common.contains($0) }.map { String($0.prefix(6)) })
    }

    private static let common: Set<String> = [
        "diese", "dieser", "dieses", "diesen", "diesem", "eine", "einen", "einem", "einer", "mein", "meine", "meinen", "meiner", "noch", "auch", "dann", "wenn", "denn", "oder", "über", "nach", "beim",
        "werden", "wird", "wurde", "sich", "nicht", "mehr", "sein", "dass", "damit", "dazu", "dafür", "dort", "this", "that", "these", "those", "with", "from", "about", "into", "your", "mine", "then",
        "there", "their", "they", "than", "more", "much", "many", "some", "would", "been", "were",
    ]
}
