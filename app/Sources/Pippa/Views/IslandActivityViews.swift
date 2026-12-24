import AppKit
import PippaCore
import SwiftUI

/// The next event in the open island. Alone: title, time and place, and where its button leads. Above something else: one line.
struct IslandEventCard: View {
    let upcoming: Island.Upcoming
    var slim = false
    var settle: (_ opensLink: Bool) -> Void

    static func when(_ minutes: Int) -> String {
        minutes == 0 ? T("now", table: "Island") : T("in %lld min", table: "Island", minutes)
    }

    private var title: String { upcoming.event.title.isEmpty ? T("Event", table: "Island") : upcoming.event.title }

    /// "10:00 – 10:30 · Room 3"
    private var details: String {
        let event = upcoming.event
        return [(event.start..<max(event.start, event.end)).formatted(date: .omitted, time: .shortened), event.place].compactMap { $0 }.joined(separator: " · ")
    }

    /// The button comes only with the name its link leads to, as on the start page: the shortest is cut in front, and where
    /// not even that fits, both stay away.
    var body: some View {
        ViewThatFits(in: .horizontal) {
            ForEach(upcoming.event.link?.shownHosts ?? [], id: \.self) { card($0) }
            card(nil)
        }
    }

    private func card(_ host: String?) -> some View {
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            HStack(alignment: slim ? .center : .top, spacing: 10) {
                Image(systemName: "calendar").font(.system(size: slim ? 11 : 14, weight: .semibold)).foregroundStyle(IslandStyle.accent)
                    .padding(.top, slim ? 0 : 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        // Can be cut, so it never decides whether a host fits.
                        Text(verbatim: title).font(slim ? IslandStyle.small : IslandStyle.title)
                            .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                            .lineLimit(slim ? 1 : 2).truncationMode(.tail).frame(idealWidth: 90, alignment: .leading)
                        Text(Self.when(upcoming.minutes)).font(IslandStyle.small).monospacedDigit()
                            .foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1)).fixedSize()
                            .contentTransition(.numericText())
                        if slim, let host { small(host) }
                    }
                    if !slim {
                        small(details).lineLimit(2).frame(idealWidth: 90, alignment: .leading)
                        if let host { small(host) }
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if slim, host != nil { open }
                IslandDismissButton(help: T("Put this event away", table: "Island")) { settle(false) }
            }
            if !slim, host != nil { open.padding(.leading, 24) }
        }
        .frame(minHeight: slim ? IslandStyle.controlHeight : nil)
    }

    private func small(_ text: String) -> some View { Text(verbatim: text).font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary)) }

    private var open: some View {
        let isCall = upcoming.event.isCall, label = isCall ? T("Join", table: "Today") : T("Open Link", table: "Today")
        return Button(label) { settle(true) }
            .buttonStyle(IslandButtonStyle(prominent: !slim && isCall))
            .accessibilityLabel(label + ", " + title)
            .help(T("Opens %@", table: "Today", upcoming.event.link?.host ?? ""))
    }
}

/// A finished document, to drag straight out of the island.
struct IslandFileRow: View {
    let file: URL

    var body: some View {
        HStack(spacing: 10) {
            NativeFileThumbnail(url: file, size: CGSize(width: 28, height: 34))
                .clipShape(RoundedRectangle(cornerRadius: 4, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: file.lastPathComponent).font(IslandStyle.detail).foregroundStyle(IslandStyle.white(IslandStyle.primary))
                    .lineLimit(1).truncationMode(.middle)
                Text(T("Drag out to share", table: "Island")).font(IslandStyle.caption).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
            }
            Spacer(minLength: 0)
            Button(T("Open", table: "App")) { NSWorkspace.shared.open(file) }.buttonStyle(IslandButtonStyle())
        }
        .padding(8)
        .background(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous).fill(IslandStyle.white(0.08)))
        .contentShape(RoundedRectangle(cornerRadius: IslandStyle.wellRadius, style: .continuous))
        .draggable(file)
    }
}

/// What the person may want next after an answer. The one place where the island gets them.
enum IslandNextSteps {
    /// Empty until `AnswerNextSteps` (the answers' own next steps, in `PippaCore`) is on this branch: then this one call
    /// returns the same steps as the conversation shows.
    @MainActor
    static func steps(for message: ChatMessage, in conversation: String) -> [String] { [] }
}
