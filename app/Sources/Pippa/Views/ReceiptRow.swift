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
            .accessibilityHidden(true)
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

    /// What is said aloud after Undo: that it is gone, or why it is still there.
    static func spokenUndo(_ receipt: PippaMCPWriteReceipt) -> String { undoNote(receipt) ?? title(receipt) }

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
    static func bringForward(_ integration: Integration) {
        guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1",
              let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: integration.bundleIdentifier) else { return }
        let config = NSWorkspace.OpenConfiguration()
        config.activates = true
        NSWorkspace.shared.openApplication(at: app, configuration: config)
    }
}

/// One change under the receipt of an answer: its name, what is unclear about it, and the way to look at it. Only what
/// needs the person has a button of its own; a click on any other line leads there, too.
private struct RunChangeRow: View {
    var change: RunChange
    private let hoverState = State(initialValue: false)

    var body: some View {
        if let open = change.open {
            if change.needsPerson {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                        text.frame(minWidth: 0, idealWidth: 220, maxWidth: .infinity, alignment: .leading)
                        ActionPill(title: open.title, action: open.run)
                    }
                    VStack(alignment: .leading, spacing: Space.s) {
                        text
                        ActionPill(title: open.title, action: open.run).padding(.leading, 16 + Space.m)
                    }
                }
            } else {
                Button(action: open.run) {
                    HStack(alignment: .firstTextBaseline, spacing: Space.s) {
                        text
                        Image(systemName: "arrow.up.forward").font(Typo.caption.weight(.semibold)).imageScale(.small).foregroundStyle(Theme.ink3)
                            .opacity(hoverState.wrappedValue ? 1 : 0)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .pointerStyle(.link)
                .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
                .help(open.title)
                .accessibilityHint(open.title)
            }
        } else { text }
    }

    private var text: some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: change.symbol).font(Typo.footnote).foregroundStyle(change.tint).frame(width: 16).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(change.name).font(Typo.callout).foregroundStyle(Theme.ink).lineLimit(2).truncationMode(.middle)
                if let words = change.words {
                    Text(words).font(Typo.footnote).foregroundStyle(change.needsPerson ? Theme.need : Theme.ink3).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

extension RunChange {
    var needsPerson: Bool { [.unclear, .failed, .left].contains(standing) }
    var tint: Color { needsPerson ? Theme.need : standing == .undone ? Theme.ink3 : Theme.ok }

    var symbol: String {
        if needsPerson { return "exclamationmark.triangle" }
        if standing == .undone { return "arrow.uturn.backward" }
        return switch place {
        case .calendar: "calendar.badge.plus"
        case .reminders: "checklist"
        case .mail: "envelope"
        case .file: "doc"
        case nil: "checkmark"
        }
    }

    /// The app that shows it, as people know it.
    private var app: String? {
        switch place {
        case .calendar: Integration.calendar.appName
        case .reminders: Integration.reminders.appName
        case .mail: Integration.mail.appName
        case .file: "Finder"
        case nil: nil
        }
    }

    /// `nil` for a change that is simply there.
    var words: String? {
        switch standing {
        case .unclear: app.map { T("Unclear. Please look in %@.", table: "App", $0) } ?? T("Unclear, please check", table: "App")
        case .failed: T("Couldn’t be undone", table: "App")
        case .left: T("Not undone: it was changed since, so it stays.", table: "App")
        case .done where mails > 0: mails == 1 ? T("1 mail moved", table: "App") : T("%lld mails moved", table: "App", mails)
        case .undone: T("Undone", table: "App")
        case .done: nil
        }
    }

    /// Where the person can look at it: the mail itself, the file in its folder, or the app. What was undone is gone.
    @MainActor var open: (title: String, run: () -> Void)? {
        guard standing != .undone else { return nil }
        return switch place {
        case .calendar: (T("Open Calendar", table: "App"), { ReceiptRow.bringForward(.calendar) })
        case .reminders: (T("Open Reminders", table: "App"), { ReceiptRow.bringForward(.reminders) })
        case .mail(let message): (T("Open Mail", table: "App"), { MailCardView.open(message: message) })
        case .file(let path): (T("Show in Finder", table: "App"), { NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)]) })
        case nil: nil
        }
    }
}

/// A receipt with nothing to press: a symbol and a line of text on the column's left edge, without a card around it.
private struct ReceiptLine<Content: View>: View {
    var symbol: String
    var tint: Color
    /// Not when an arrow stands right after the words.
    var wide = true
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
        .frame(maxWidth: wide ? Layout.cardMax : nil, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

/// The one receipt for everything an answer changed (the run journal, `RunSummary`): how many changes, how many Pippa
/// checked against the app or the file afterwards, and one Undo for all of them. After Undo it counts what was undone,
/// what stayed because it changed since, and what failed. A click on it lists the changes, unclear ones first.
struct RunReceiptRow: View {
    var summary: RunSummary
    var undoing = false
    /// `nil`: no Undo here (while the answer is still running).
    var undo: (() -> Void)? = nil
    private let changesState = State<[RunChange]>(initialValue: [])
    private let openState = State(initialValue: false)
    @Environment(\.expandsWork) private var expandsWork
    private var changes: [RunChange] { changesState.wrappedValue }
    private var open: Bool { openState.wrappedValue && !changes.isEmpty }
    private var attention: Bool { summary.unclear > 0 || summary.failed > 0 || summary.left > 0 || summary.appUnclear != nil }
    /// Only steps in other apps: nothing was read back, so no seal says so.
    private var onlySteps: Bool { summary.changes == 0 && summary.appSteps != nil }
    private var symbol: String {
        summary.undoFinished ? "arrow.uturn.backward" : attention ? "exclamationmark.triangle" : onlySteps ? "cursorarrow.motionlines" : "checkmark.seal"
    }
    private var tint: Color { attention ? Theme.need : summary.undoFinished || onlySteps ? Theme.ink2 : Theme.ok }

    var body: some View {
        Group {
            // Only rows Pippa can put back count; an answer without any shows no Undo.
            if let undo, summary.undoable > 0 {
                VStack(alignment: .leading, spacing: 0) {
                    head(undo)
                    if open { list.padding(.leading, 28 + Space.ml).padding(.bottom, Space.ml) }
                }
                .padding(.horizontal, Space.card)
                .frame(maxWidth: Layout.cardMax, alignment: .leading)
                .raised(Radius.card)
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    opener { ReceiptLine(symbol: symbol, tint: tint, wide: false) { labelText.fontWeight(.medium) } }
                    if open { list.padding(.leading, 16 + Space.s) }
                }
                .frame(maxWidth: Layout.cardMax, alignment: .leading)
            }
        }
        .task(id: summary) {
            changesState.wrappedValue = await PippaMCPService.runChanges(summary.run)
            if expandsWork { openState.wrappedValue = true }
        }
    }

    private func head(_ undo: @escaping () -> Void) -> some View {
        HStack(spacing: Space.ml) {
            opener {
                HStack(spacing: Space.ml) {
                    Image(systemName: symbol)
                        .font(Typo.footnote.weight(.semibold))
                        .foregroundStyle(tint)
                        .frame(width: 28, height: 28)
                        .background(attention ? Theme.needTint : summary.undoFinished || onlySteps ? Theme.fill2 : Theme.okTint,
                                    in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
                        .accessibilityHidden(true)
                    labelText
                        .font(Typo.callout.weight(.semibold)).fontDesign(.rounded)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: Space.m)
            if undoing { ProgressView().controlSize(.small) } else { ActionPill(title: T("Undo", table: "App"), action: undo) }
        }
        .padding(.vertical, Space.ml)
    }

    /// The words are the button, with an arrow after them; without changes to show they are only words.
    @ViewBuilder private func opener<Label: View>(@ViewBuilder _ label: () -> Label) -> some View {
        if changes.isEmpty { label() } else {
            Button { withAnimation(open ? Theme.leave : Theme.arrive) { openState.wrappedValue.toggle() } } label: {
                HStack(spacing: Space.s) {
                    label()
                    Image(systemName: "chevron.right").font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                        .rotationEffect(.degrees(open ? 90 : 0))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .pointerStyle(.link)
            .help(T("Show each change", table: "App"))
            .accessibilityLabel(Self.title(summary))
            .accessibilityHint(T("Show each change", table: "App"))
        }
    }

    private var list: some View {
        VStack(alignment: .leading, spacing: Space.s) { ForEach(changes) { RunChangeRow(change: $0) } }
            .transition(.opacity)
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
