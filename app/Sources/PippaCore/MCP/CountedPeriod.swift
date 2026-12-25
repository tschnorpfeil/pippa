import Foundation

/// "Three months before the end of the insurance year (28.02.2027)": the day to act by is not the date that stands
/// there. The AI on this Mac took it for that and named a deadline three months too late, so the readers of documents
/// and mails work such a day out where the text arrives. Where a period counts from something else ("after receipt"),
/// from no date, or in working days, they only say that it has to be calculated.
public enum CountedPeriod {
    static let limit = 5
    private static let words: [String: Int] = ["zwei": 2, "drei": 3, "vier": 4, "fünf": 5, "sechs": 6, "sieben": 7, "acht": 8, "neun": 9, "zehn": 10, "zwölf": 12, "vierzehn": 14,
                                               "one": 1, "two": 2, "three": 3, "four": 4, "five": 5, "six": 6, "seven": 7, "eight": 8, "nine": 9, "ten": 10, "twelve": 12, "fourteen": 14, "thirty": 30]
    /// `counted`: from or up to something. `bare`: a period of notice that says no more than how long it is.
    private static let (counted, bare): (NSRegularExpression, NSRegularExpression) = {
        let count = #"(?<![\p{L}\d.,])(\d{1,3}|eine[rsmn]?|\#(words.keys.sorted().joined(separator: "|")))"#
        let unit = #"\s+(?:(?:volle[nr]?|ganze[nr]?|full|calendar)\s+)?((?:Kalender|Werk|Arbeits|business |working )?(?:tage?[ns]?|days?)|Wochen?|weeks?|Monate?[ns]?|months?|Jahre?[ns]?|years?)"#
        func pattern(_ text: String) -> NSRegularExpression { try! NSRegularExpression(pattern: text, options: .caseInsensitive) }
        return (pattern(count + unit + #"[’']?\s+(vor|nach|ab|zum|before|after|from|prior|of\s+receipt)(?!\p{L})"#), pattern(#"(?:frist|notice)[^.\n]{0,40}?"# + count + unit + #"(?!\p{L})"#))
    }()
    /// It counts from the day something arrived, which the person knows and the text does not.
    private static let arrival = "Zugang|Erhalt|Empfang|Zustellung|Bekanntgabe|Eingang|receipt|receiving|delivery"

    /// What to say next about a text with such a period, `nil` without one. The days that can be worked out go into `data`:
    /// beside the text, because its words stand there too.
    public static func explain(_ text: String, in data: inout [String: Any], calendar: Calendar, now: Date) -> String? {
        let whole = NSRange(text.startIndex..., in: text), found = counted.matches(in: text, range: whole)
        guard !found.isEmpty || bare.firstMatch(in: text, range: whole) != nil else { return nil }
        let days = found.lazy.compactMap { day(of: $0, in: text, calendar: calendar, now: now) }.prefix(limit)
        guard !days.isEmpty else {
            return "It counts a period from a day: work the day to act by out with compute (add_days, add_weeks, add_months; n negative for before), or say from when it counts."
        }
        data["periods"] = Array(days)
        return "In periods stand the days its periods come to: act by that day, not by the date in the text, and say so when it is past."
    }

    private static func day(of match: NSTextCheckingResult, in text: String, calendar: Calendar, now: Date) -> [String: Any]? {
        guard let whole = Range(match.range, in: text), let count = Range(match.range(at: 1), in: text), let unit = Range(match.range(at: 2), in: text), let side = Range(match.range(at: 3), in: text) else { return nil }
        let number = text[count].lowercased(), name = text[unit].lowercased(), before = ["vor", "before", "prior"].contains(text[side].lowercased())
        guard let n = Int(number) ?? words[number] ?? (number.hasPrefix("ein") ? 1 : nil), text[side].lowercased() != "zum", !["werk", "arbeits", "business", "working"].contains(where: name.hasPrefix) else { return nil }
        // The date belongs to the period only in the same sentence and close by.
        let rest = String(text[whole.upperBound...].prefix(90))
        guard let date = DateEvidence.dates(in: rest).first else { return nil }
        let between = String(rest[..<date.range.lowerBound])
        guard between.range(of: #"[.;!?]\s|\n\s*\n"#, options: .regularExpression) == nil, between.range(of: arrival, options: [.regularExpression, .caseInsensitive]) == nil,
              let anchor = calendar.date(from: DateComponents(year: date.value.year, month: date.value.month, day: date.value.day, hour: 12)) else { return nil }
        let component: Calendar.Component = name.hasPrefix("mon") ? .month : name.hasPrefix("jahr") || name.hasPrefix("year") ? .year : .day
        let step = name.hasPrefix("woche") || name.hasPrefix("week") ? n * 7 : n
        guard let day = calendar.date(byAdding: component, value: before ? -step : step, to: anchor) else { return nil }
        let parts = calendar.dateComponents([.year, .month, .day], from: day)
        var entry: [String: Any] = ["text": (text[whole] + rest[..<date.range.upperBound]).replacingOccurrences(of: "\n", with: " "),
                                    "day": String(format: "%04d-%02d-%02d", parts.year!, parts.month!, parts.day!)]
        if calendar.startOfDay(for: day) < calendar.startOfDay(for: now) { entry["past"] = true }
        return entry
    }
}
