import AppKit
import PippaCore
import SwiftUI

/// Before anything from the Mac goes to an online AI: who receives it, the person's words, and each part Pippa read
/// here with where it came from, editable and each one can be left out. Parts whose app/category is set to "Only on this
/// Mac" are named, never shown or sent. Nothing is sent until Send; Cancel or closing keeps every edit with the
/// conversation it was opened in (`ShareDesk`), and the composer offers to continue it.
struct ShareReviewSheet: View {
    @ObservedObject var chat: ChatModel

    var body: some View {
        if let review = chat.review {
            let service = serviceName(review.plan.destination)
            VStack(alignment: .leading, spacing: Space.l) {
                VStack(alignment: .leading, spacing: Space.xs) {
                    Label(T("Send to %@", table: "App", service), systemImage: "cloud").font(Typo.headline)
                    SettingsNote(T("Only your message and the selected items go to %@. You can edit both before sending.", table: "App", service))
                }
                ScrollView {
                    VStack(alignment: .leading, spacing: Space.l) {
                        question(review)
                        // What stays here and active reads come first, so neither is hidden below the fold.
                        if !review.plan.withheld.isEmpty { withheld(review.plan.withheld) }
                        if review.loading {
                            HStack(spacing: Space.m) { ProgressView().controlSize(.small); Text(T("Reading on this Mac…", table: "App")) }
                                .font(Typo.footnote).foregroundStyle(Theme.ink2)
                        }
                        ForEach(review.plan.pieces) { piece in part(piece) }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(minHeight: 220, maxHeight: 460)
                if !review.plan.destination.isVerified {
                    Text(T("Pippa couldn’t verify the connection to %@. Check it in AI settings, then try again.", table: "App", service))
                        .font(Typo.footnote).foregroundStyle(Theme.need)
                } else if let problem = review.problem {
                    Text(problem).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: Space.xl) {
                    Button(T("Sharing Settings…", table: "App")) { SettingsWindow.shared.show(.ai) }.pippa(.quiet).fixedSize()
                    Spacer()
                    Button(T("Cancel", table: "App")) { chat.dismissReview() }.keyboardShortcut(.cancelAction).pippa(.secondary)
                    Button(T("Send to %@", table: "App", service)) { chat.approveReview() }
                        .keyboardShortcut(.defaultAction).pippa(.primary)
                        .disabled(!review.plan.destination.isVerified || review.loading || !review.plan.canSend || chat.isAnswering)
                }
            }
            .font(Typo.callout).foregroundStyle(Theme.ink)
            .padding(Space.x3).frame(width: 600)
            .background(Color(nsColor: Theme.chatTint))
        }
    }

    private func serviceName(_ destination: ShareDestination) -> String {
        let parts = destination.key.split(separator: "|", maxSplits: 2)
        if parts.count >= 2, parts[0] == "pi" {
            return OnlineServiceNames.displayName(for: String(parts[1]), fallback: destination.provider)
        }
        return OnlineServiceNames.displayName(for: destination.provider, fallback: destination.provider)
    }

    private func question(_ review: ShareReview) -> some View {
        VStack(alignment: .leading, spacing: Space.s) {
            Text(T("Your message", table: "App")).font(Typo.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
            editor(Binding(get: { chat.review?.plan.question ?? "" }, set: { text in chat.updateReview { $0.question = text } }),
                   label: T("Your message", table: "App"), height: 60)
        }
    }

    private func part(_ piece: SharePiece) -> some View {
        let binding = { (key: WritableKeyPath<SharePiece, String>) in
            Binding(get: { chat.review?.plan.pieces.first { $0.id == piece.id }?[keyPath: key] ?? "" },
                    set: { text in chat.updateReview { plan in
                        if let index = plan.pieces.firstIndex(where: { $0.id == piece.id }) { plan.pieces[index][keyPath: key] = text }
                    } })
        }
        let included = Binding(get: { chat.review?.plan.pieces.first { $0.id == piece.id }?.included ?? false },
                               set: { on in chat.updateReview { plan in
                                   if let index = plan.pieces.firstIndex(where: { $0.id == piece.id }) { plan.pieces[index].included = on }
                               } })
        return VStack(alignment: .leading, spacing: Space.s) {
            Toggle(isOn: included) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(piece.title).font(Typo.footnote.weight(.semibold)).lineLimit(1).truncationMode(.middle)
                    Text(Self.origin(piece)).font(Typo.caption).foregroundStyle(Theme.ink3)
                }
            }
            .toggleStyle(.checkbox)
            if included.wrappedValue { editor(binding(\.text), label: piece.title, height: 140) }
        }
    }

    private func withheld(_ pieces: [SharePiece]) -> some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            Label(T("Stays on this Mac", table: "App"), systemImage: "lock").font(Typo.footnote.weight(.semibold)).foregroundStyle(Theme.ink2)
            ForEach(pieces) { piece in
                Text(piece.title + " · " + Self.origin(piece)).font(Typo.caption).foregroundStyle(Theme.ink3).lineLimit(2)
            }
            Text(T("To include an app or file type, set it to “Ask before sharing” in Sharing Settings and add it again.", table: "App"))
                .font(Typo.caption).foregroundStyle(Theme.ink3)
        }
    }

    private func editor(_ text: Binding<String>, label: String, height: CGFloat) -> some View {
        TextEditor(text: text)
            .font(Typo.footnote).scrollContentBackground(.hidden)
            .padding(Space.s)
            .frame(height: height)
            .background(Theme.chatCard, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .overlay { RoundedRectangle(cornerRadius: Radius.row, style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1) }
            .accessibilityLabel(label)
    }

    /// Where an item was read: "From Mail", "From Calendar and Mail", or an earlier conversation.
    static func origin(_ piece: SharePiece) -> String {
        if piece.unknownOrigin { return T("Read in an earlier conversation", table: "App") }
        if piece.sources.isEmpty { return T("Nothing read from your Mac", table: "App") }
        return T("From %@", table: "App", piece.sources.sorted().map(\.displayName).formatted(appList))
    }

    /// "Mail and Calendar" in the app's language, not the system region's.
    static var appList: ListFormatStyle<StringStyle, [String]> {
        .list(type: .and).locale(Locale(identifier: Bundle.module.preferredLocalizations.first ?? "en"))
    }
}
