import AppKit
import PippaCore
import SwiftUI

/// The next event in the open island. Alone: title, time and place, and Join. Above something else: one line.
struct IslandEventCard: View {
    let upcoming: Island.Upcoming
    var slim = false
    var settle: (_ join: Bool) -> Void

    static func when(_ minutes: Int) -> String {
        minutes == 0 ? T("now", table: "Island") : T("in %lld min", table: "Island", minutes)
    }

    private var title: String { upcoming.event.title.isEmpty ? T("Event", table: "Island") : upcoming.event.title }

    /// "10:00 – 10:30 · Room 3"
    private var details: String {
        let event = upcoming.event
        return [(event.start..<max(event.start, event.end)).formatted(date: .omitted, time: .shortened), event.place].compactMap { $0 }.joined(separator: " · ")
    }

    var body: some View {
        let hasLink = upcoming.event.join != nil
        VStack(alignment: .leading, spacing: IslandStyle.buttonGap) {
            HStack(alignment: slim ? .center : .top, spacing: 10) {
                Image(systemName: "calendar").font(.system(size: slim ? 11 : 14, weight: .semibold)).foregroundStyle(IslandStyle.accent)
                    .padding(.top, slim ? 0 : 1).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text(verbatim: title).font(slim ? IslandStyle.small : IslandStyle.title)
                            .foregroundStyle(IslandStyle.white(IslandStyle.primary))
                            .lineLimit(slim ? 1 : 2).truncationMode(.tail)
                        Text(Self.when(upcoming.minutes)).font(IslandStyle.small).monospacedDigit()
                            .foregroundStyle(IslandStyle.white(IslandStyle.secondary + 0.1)).fixedSize()
                            .contentTransition(.numericText())
                    }
                    if !slim {
                        Text(verbatim: details).font(IslandStyle.small).foregroundStyle(IslandStyle.white(IslandStyle.secondary))
                            .lineLimit(2)
                    }
                }
                .accessibilityElement(children: .combine)
                Spacer(minLength: 0)
                if slim, hasLink { join }
                IslandDismissButton(help: T("Put this event away", table: "Island")) { settle(false) }
            }
            if !slim, hasLink { join.padding(.leading, 24) }
        }
        .frame(minHeight: slim ? IslandStyle.controlHeight : nil)
    }

    private var join: some View {
        Button(T("Join", table: "Island")) { settle(true) }
            .buttonStyle(IslandButtonStyle(prominent: !slim))
            .help(upcoming.event.join?.host() ?? "")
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
