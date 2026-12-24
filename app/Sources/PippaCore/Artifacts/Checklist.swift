import Foundation

/// The items of a checklist in an answer, on their way to Reminders.
public enum Checklist {
    /// `items` (inline Markdown) as plain titles, each once and without those the answer's receipts already have in
    /// Reminders. One that was undone or never arrived may go again.
    public static func remaining(_ items: [String], receipts: [PippaMCPWriteReceipt]) -> [String] {
        var known = Set(receipts.filter { receipt in
            receipt.action == "reminderAdd" && receipt.outcome != "failed" && receipt.outcome != "cancelled"
                && receipt.undo != "removed" && receipt.undo != "gone"
        }.map(\.name))
        return items.compactMap { item in
            let title = InlineText.plain(item).split(whereSeparator: \.isWhitespace).joined(separator: " ")
            return !title.isEmpty && known.insert(receiptName(title)).inserted ? title : nil
        }
    }

    /// What the receipt of `reminder_add` calls a reminder with this title and no date.
    public static func receiptName(_ title: String) -> String {
        PippaMCPWriteTools.singleLine(PippaMCPWriteTools.singleLine(title, max: 200), max: 80)
    }
}
