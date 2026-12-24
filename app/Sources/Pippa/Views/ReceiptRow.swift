import AppKit
import PippaCore
import SwiftUI

/// What a writing tool did: added to Calendar, a reminder, a Mail draft. Done ones open the app; an added event or
/// reminder can be undone once, and only if nobody changed it since (`PippaMCPHost.undo`).
struct ReceiptRow: View {
    var receipt: PippaMCPWriteReceipt
    var undoing = false
    /// `nil`: no Undo here (the context panel, or while the answer is still running).
    var undo: (() -> Void)? = nil
    private var removed: Bool { receipt.undo == "removed" }
    private var done: Bool { receipt.outcome == "done" && !removed }

    private var canUndo: Bool { undo != nil && receipt.canUndo }
    private var canOpen: Bool { !removed && Self.openAction(receipt) != nil && Self.openLabel(receipt) != nil }

    var body: some View {
        if canUndo || canOpen { card } else { line }
    }

    private var card: some View {
        // Beside a wide panel the buttons go below, so the text keeps its lines.
        ViewThatFits(in: .horizontal) {
            HStack(spacing: Space.ml) {
                badge
                // Ideal: what the text needs at least before the buttons may stay beside it.
                text.frame(minWidth: 0, idealWidth: 170, maxWidth: .infinity, alignment: .leading)
                buttons
            }
            VStack(alignment: .leading, spacing: Space.m) {
                HStack(spacing: Space.ml) { badge; text }
                HStack(spacing: Space.m) { buttons }
            }
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .raised(Radius.card)
    }

    /// Nothing to press: what happened, as a line of the answer.
    private var line: some View {
        let title = Text(Self.title(receipt)).fontWeight(.medium).foregroundStyle(Theme.ink)
        let name = Text(receipt.name).foregroundStyle(Theme.ink2).strikethrough(removed, color: Theme.ink3)
        // A tool without a title of its own is called by its name alone.
        let titleOnly = receipt.name.isEmpty || receipt.name == Self.title(receipt)
        return ReceiptLine(symbol: Self.symbol(receipt), tint: removed ? Theme.ink2 : done ? Theme.ok : Theme.need) {
            titleOnly ? title : Text("\(title)\(Text(verbatim: " · ").foregroundStyle(Theme.ink3))\(name)")
            if let note = Self.undoNote(receipt) { Text(note).foregroundStyle(Theme.need) }
        }
    }

    private var badge: some View {
        Image(systemName: removed ? "arrow.uturn.backward" : Self.symbol(receipt))
            .font(Typo.footnote.weight(.semibold))
            .foregroundStyle(removed ? Theme.ink2 : done ? Theme.ok : Theme.need)
            .frame(width: 28, height: 28)
            .background(removed ? Theme.fill2 : done ? Theme.okTint : Theme.needTint,
                        in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
    }

    private var text: some View {
        VStack(alignment: .leading, spacing: 1) {
            Text(Self.title(receipt)).font(Typo.callout.weight(.semibold)).fontDesign(.rounded).foregroundStyle(Theme.ink)
            if !receipt.name.isEmpty {
                Text(receipt.name).font(Typo.footnote).foregroundStyle(Theme.ink2).lineLimit(2)
                    .strikethrough(removed, color: Theme.ink3)
            }
            if let note = Self.undoNote(receipt) {
                Text(note).font(Typo.footnote).foregroundStyle(Theme.need).lineLimit(2)
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        if let undo, receipt.canUndo {
            if undoing { ProgressView().controlSize(.small) } else { ActionPill(title: T("Undo", table: "App"), action: undo) }
        }
        if !removed, let open = Self.openAction(receipt), let label = Self.openLabel(receipt) {
            ActionPill(title: label, action: open)
        }
    }

    static func symbol(_ receipt: PippaMCPWriteReceipt) -> String {
        if receipt.undo == "removed" { return "arrow.uturn.backward" }
        switch receipt.action {
        case "calendarAdd": return "calendar.badge.plus"
        case "reminderAdd": return "checklist"
        case "mailDraft": return "envelope"
        case "mailSend": return "paperplane"
        default: return "checkmark"
        }
    }

    static func title(_ receipt: PippaMCPWriteReceipt) -> String {
        let done = receipt.outcome == "done"
        if receipt.undo == "removed" {
            switch receipt.action {
            case "calendarAdd": return T("Removed from Calendar", table: "App")
            case "reminderAdd": return T("Reminder removed", table: "App")
            default: break
            }
        }
        // Checked against the app and it did not match, or the save was cut off: never "not added".
        if receipt.outcome == "unclear", ["calendarAdd", "reminderAdd", "mailDraft", "mailSend"].contains(receipt.action) { return T("Unclear, please check", table: "App") }
        switch receipt.action {
        case "calendarAdd": return done ? T("Added to Calendar", table: "App") : T("Not added to Calendar", table: "App")
        case "reminderAdd": return done ? T("Reminder added", table: "App") : T("No reminder added", table: "App")
        case "mailDraft": return done ? T("Draft in Mail, not sent", table: "App") : T("No Mail draft", table: "App")
        case "mailSend": return done ? T("Mail sent", table: "App") : T("Mail not sent", table: "App")
        default: return receipt.name
        }
    }

    /// Why an Undo did not remove anything; the entry stays as it is.
    static func undoNote(_ receipt: PippaMCPWriteReceipt) -> String? {
        switch receipt.undo {
        case "gone": T("Not undone: it was already deleted.", table: "App")
        case "changed": T("Not undone: it was changed since, so it stays.", table: "App")
        case "failed": T("Couldn’t undo it. You can delete it in the app.", table: "App")
        default: nil
        }
    }

    private static func openLabel(_ receipt: PippaMCPWriteReceipt) -> String? {
        switch receipt.action {
        case "calendarAdd": return T("Open Calendar", table: "App")
        case "reminderAdd": return T("Open Reminders", table: "App")
        case "mailDraft", "mailSend": return T("Open Mail", table: "App")
        default: return nil
        }
    }

    /// Brings the app with what was added to the front; `nil` when nothing was added.
    static func openAction(_ receipt: PippaMCPWriteReceipt) -> (() -> Void)? {
        guard receipt.outcome == "done" else { return nil }
        switch receipt.action {
        case "mailDraft", "mailSend": return { Task { await PippaMCPService.showMail() } }
        case "calendarAdd": return { bringForward(.calendar) }
        case "reminderAdd": return { bringForward(.reminders) }
        default: return nil
        }
    }

    /// Indices of receipts already represented one-to-one by a card on the same message.
    static func coveredIndices(receipts: [PippaMCPWriteReceipt], cards: [ResultCard]) -> Set<Int> {
        ResultCard.coveredReceiptIndices(receipts: receipts, cards: cards)
    }

    /// With PIPPA_DEMO=1 nothing (no real apps).
    private static func bringForward(_ integration: Integration) {
        guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1",
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: integration.bundleIdentifier) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: config)
    }
}

/// A receipt with nothing to press: a symbol and a line of text on the column's left edge, without a card around it.
private struct ReceiptLine<Content: View>: View {
    var symbol: String
    var tint: Color
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.s) {
            Image(systemName: symbol).font(Typo.footnote.weight(.semibold)).foregroundStyle(tint)
                .frame(minWidth: 16, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) { content }
                .font(Typo.callout)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(.vertical, Space.xs)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The one receipt for everything an answer changed (the run journal, `RunSummary`): how many changes, how many Pippa
/// checked against the app or the file afterwards, and one Undo for all of them. After Undo it counts what was undone,
/// what stayed because it changed since, and what failed.
struct RunReceiptRow: View {
    var summary: RunSummary
    var undoing = false
    /// `nil`: no Undo here (while the answer is still running).
    var undo: (() -> Void)? = nil
    private var attention: Bool { summary.unclear > 0 || summary.failed > 0 || summary.left > 0 || summary.appUnclear != nil }
    /// Only steps in other apps: nothing was read back, so no seal says so.
    private var onlySteps: Bool { summary.changes == 0 && summary.appSteps != nil }
    private var symbol: String {
        summary.undoFinished ? "arrow.uturn.backward" : attention ? "exclamationmark.triangle" : onlySteps ? "cursorarrow.motionlines" : "checkmark.seal"
    }
    private var tint: Color { attention ? Theme.need : summary.undoFinished || onlySteps ? Theme.ink2 : Theme.ok }

    var body: some View {
        // Only rows Pippa can put back count; an answer without any shows no Undo.
        if let undo, summary.undoable > 0 {
            card(undo)
        } else {
            ReceiptLine(symbol: symbol, tint: tint) { labelText.fontWeight(.medium) }
        }
    }

    private func card(_ undo: @escaping () -> Void) -> some View {
        HStack(spacing: Space.ml) {
            Image(systemName: symbol)
                .font(Typo.footnote.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 28, height: 28)
                .background(attention ? Theme.needTint : summary.undoFinished || onlySteps ? Theme.fill2 : Theme.okTint,
                            in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
            labelText
                .font(Typo.callout.weight(.semibold)).fontDesign(.rounded)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.m)
            if undoing { ProgressView().controlSize(.small) } else { ActionPill(title: T("Undo", table: "App"), action: undo) }
        }
        .padding(.horizontal, Space.card).padding(.vertical, Space.ml)
        .frame(maxWidth: Layout.cardMax, alignment: .leading)
        .raised(Radius.card)
    }

    private var labelText: Text {
        let parts = Self.parts(summary)
        if let unclear = parts.unclear {
            if parts.primary.isEmpty {
                return Text(unclear).foregroundStyle(Theme.need)
            }
            let primaryText = Text(parts.primary).foregroundStyle(Theme.ink)
            let separatorText = Text(verbatim: " · ").foregroundStyle(Theme.ink3)
            let unclearText = Text(unclear).foregroundStyle(Theme.need)
            return Text("\(primaryText)\(separatorText)\(unclearText)")
        }
        return Text(parts.primary).foregroundStyle(Theme.ink)
    }

    /// Plain-language summary: "3 changes saved", "18 emails moved", or with "· 1 needs checking" only when unclear > 0.
    static func title(_ s: RunSummary) -> String {
        let parts = Self.parts(s)
        if let unclear = parts.unclear {
            return parts.primary.isEmpty ? unclear : parts.primary + " · " + unclear
        }
        return parts.primary
    }

    private static func parts(_ s: RunSummary) -> (primary: String, unclear: String?) {
        // Steps in other apps are named apart: nothing says they were saved, and Undo does not reach them.
        if let split = AppUseWords.receipt(s, others: parts) { return split }
        var undoParts: [String] = []
        if s.undoTried {
            if s.undone > 0 { undoParts.append(s.undone == 1 ? T("1 change undone", table: "App") : T("%lld changes undone", table: "App", s.undone)) }
            if s.left > 0 { undoParts.append(s.left == 1 ? T("1 left because it changed since", table: "App") : T("%lld left because they changed since", table: "App", s.left)) }
            if s.failed > 0 { undoParts.append(s.failed == 1 ? T("1 couldn’t be undone", table: "App") : T("%lld couldn’t be undone", table: "App", s.failed)) }
            if s.undoFinished {
                let unclear = s.unclear > 0 ? needsCheckingLabel(s.unclear) : nil
                return (undoParts.joined(separator: ", "), unclear)
            }
        }
        // Only email moves: count only emails confirmed in the target as moved; unclear ones stay separate in Theme.need.
        if s.mailMoves == s.changes {
            if s.unclear > 0 {
                let moved = s.checked
                if moved == 0 {
                    let unclear = s.unclear == 1 ? T("1 mail needs checking", table: "App") : T("%lld mails need checking", table: "App", s.unclear)
                    return (undoParts.joined(separator: ", "), unclear)
                }
                let base = moved == 1 ? T("1 mail moved", table: "App") : T("%lld mails moved", table: "App", moved)
                return (([base] + undoParts).joined(separator: ", "), needsCheckingLabel(s.unclear))
            }
            let base = s.changes == 1 ? T("1 mail moved", table: "App") : T("%lld mails moved", table: "App", s.changes)
            return (([base] + undoParts).joined(separator: ", "), nil)
        }
        if s.unclear > 0 {
            let saved = s.checked
            if saved == 0 {
                let unclear = s.unclear == 1 ? T("1 change needs checking", table: "App") : T("%lld changes need checking", table: "App", s.unclear)
                return (undoParts.joined(separator: ", "), unclear)
            }
            let base = saved == 1 ? T("1 change saved", table: "App") : T("%lld changes saved", table: "App", saved)
            return (([base] + undoParts).joined(separator: ", "), needsCheckingLabel(s.unclear))
        }
        let base = s.changes == 1 ? T("1 change saved", table: "App") : T("%lld changes saved", table: "App", s.changes)
        return (([base] + undoParts).joined(separator: ", "), nil)
    }

    private static func needsCheckingLabel(_ count: Int) -> String {
        count == 1 ? T("1 needs checking", table: "App") : T("%lld need checking", table: "App", count)
    }
}
