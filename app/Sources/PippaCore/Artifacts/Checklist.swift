import Foundation

/// The items of a checklist in an answer, on their way to Reminders.
public enum Checklist {
    /// `items` (inline Markdown) as plain titles, each once and without those the answer's receipts already have in
    /// Reminders. One that was undone or never arrived may go again.
    public static func remaining(_ items: [String], receipts: [PippaMCPWriteReceipt]) -> [String] {
        var there = receipts.filter { receipt in
            receipt.action == "reminderAdd" && receipt.outcome != "failed" && receipt.outcome != "cancelled"
                && receipt.undo != "removed" && receipt.undo != "gone"
        }.map(\.name)
        var seen: Set<String> = []
        return items.compactMap { item in
            let title = title(item)
            guard !title.isEmpty, seen.insert(title).inserted else { return nil }
            // A reminder Pi added has its name shortened: it stands for one item, not for all that start like it.
            guard let known = there.firstIndex(of: title) ?? there.firstIndex(of: receiptName(title)) else { return title }
            there.remove(at: known)
            return nil
        }
    }

    /// An item as the reminder is called.
    static func title(_ item: String) -> String { InlineText.plain(item).split(whereSeparator: \.isWhitespace).joined(separator: " ") }

    /// The reminders among these receipts that stand for an item of the checklists in this answer.
    public static func handedOver(_ receipts: [PippaMCPWriteReceipt], in answer: String) -> Int {
        let items = MarkdownBlock.parse(answer).flatMap { block -> [String] in
            guard case .list(let items, _) = block else { return [] }
            return items.filter { $0.check != nil }.map { title($0.text) }
        }
        let names = Set(items).union(items.map(receiptName))
        return receipts.count { $0.action == "reminderAdd" && $0.outcome == "done" && $0.undo == nil && names.contains($0.name) }
    }

    /// What the receipt of `reminder_add` calls a reminder with this title and no date.
    public static func receiptName(_ title: String) -> String {
        PippaMCPWriteTools.singleLine(PippaMCPWriteTools.singleLine(title, max: 200), max: 80)
    }
}
