import SwiftUI

/// What Pippa did on the way to the answer, as one row that keeps its height from the first moment to the last. While
/// she works: her mark, what she is doing right now (with a light sweeping across it), the seconds, and what she has
/// read so far. Afterwards: "Read 3 files and 1 mail · 24 s". A click opens the steps and her thinking.
struct WorkView: View {
    var message: ChatMessage
    var live: Bool
    /// The AI on this Mac is starting: the row says so, with an explanation behind the info button.
    var starting = false
    /// Words of the answer are coming in right now (not: there is text already).
    var writing = false
    var started: Date?
    /// Pi waits before it tries the online AI again: this replaces what she is doing and the seconds.
    var waiting: String?
    /// A question is open: she waits for the person, so nothing here moves or counts.
    var asks = false
    @Environment(\.expandsWork) private var expandsWork
    private let openState = State(initialValue: false)
    private let notesOpenState = State(initialValue: false)
    private let hoverState = State(initialValue: false)
    /// Opened while the answer came in: the thinking keeps its six lines when the answer ends, so nothing below jumps.
    /// Opening it again shows all of it.
    private let cappedState = State(initialValue: false)
    private let infoState = State(initialValue: false)

    private var open: Bool { openState.wrappedValue }
    private var thinking: String? {
        guard let text = message.thinking?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { return nil }
        return text
    }
    private var canOpen: Bool { !message.steps.isEmpty || thinking != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 0) {
                Button { toggle() } label: { header }
                    .buttonStyle(.plain)
                    // Not `.disabled`: macOS would dim words the person waits for ("Continuing in 42 s").
                    .allowsHitTesting(canOpen)
                    .accessibilityRemoveTraits(canOpen ? [] : .isButton)
                    .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering && canOpen } }
                    .onAppear { if expandsWork && canOpen { openState.wrappedValue = true } }
                if showsStarting { startingInfo.transition(.opacity) }
            }
            .animation(Theme.quick, value: showsStarting)
            // The steps fade in while this box grows and clips them: they never slide over the row above or the answer below.
            VStack(alignment: .leading, spacing: 0) {
                if open {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(WorkSummary.groups(message.steps)) { group in stepRow(group) }
                        if let thinking {
                            VStack(alignment: .leading, spacing: Space.xs) {
                                Button {
                                    withAnimation(notesOpenState.wrappedValue ? Theme.leave : Theme.arrive) {
                                        notesOpenState.wrappedValue.toggle()
                                    }
                                } label: {
                                    HStack(spacing: Space.xs) {
                                        Image(systemName: "chevron.right")
                                            .font(.system(size: 9, weight: .semibold))
                                            .rotationEffect(.degrees(notesOpenState.wrappedValue ? 90 : 0))
                                        Text(notesOpenState.wrappedValue ? T("Hide notes", table: "App") : T("Show notes", table: "App"))
                                    }
                                    .font(Typo.caption.weight(.medium))
                                    .foregroundStyle(Theme.ink3)
                                    .padding(.vertical, Space.xs)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                if notesOpenState.wrappedValue {
                                    Text(thinking)
                                        .font(Typo.footnote).foregroundStyle(Theme.ink3).lineSpacing(3)
                                        .textSelection(.enabled)
                                        .lineLimit(live || cappedState.wrappedValue ? 6 : nil)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .padding(.leading, Space.ml)
                                        .overlay(alignment: .leading) { Rectangle().fill(Theme.fill3).frame(width: 2) }
                                        .padding(.bottom, Space.xs)
                                        .transition(.opacity)
                                }
                            }
                            .padding(.top, message.steps.isEmpty ? Space.xs : Space.s)
                        }
                    }
                    .padding(.leading, 22).padding(.top, Space.xxs)
                    .transition(.opacity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .clipped()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Opening grows softly; closing is quick, because the conversation below moves up with it.
    private func toggle() {
        guard canOpen else { return }
        let opening = !open
        withAnimation(opening ? Theme.arrive : Theme.leave) {
            openState.wrappedValue = opening
            cappedState.wrappedValue = opening && live
        }
    }

    private var header: some View {
        HStack(spacing: 7) {
            if live {
                ZStack {
                    if asks {
                        PippaMark(size: 16, state: .offen).transition(.opacity)
                    } else if writing && !showsStarting && message.steps.allSatisfy(\.done) {
                        Scribble(size: 16, color: Theme.accent, moves: false).transition(.opacity)
                    } else {
                        PippaMark(size: 16, state: .arbeitet).transition(.opacity)
                    }
                }
                .frame(width: 16, height: 16)
                .animation(Theme.quick, value: writing)
                Text(nowLabel).foregroundStyle(writing ? Theme.ink2 : Theme.ink).lineLimit(1).truncationMode(.middle)
                    .help(nowLabel)
                    .shimmers(waiting == nil && !writing && !asks)
                    .contentTransition(.opacity)
                    .animation(Theme.quick, value: nowLabel)
                if let started, waiting == nil, !asks {
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        let seconds = Int(context.date.timeIntervalSince(started))
                        if seconds >= 4 {
                            Text(Self.time(Double(seconds))).monospacedDigit().foregroundStyle(Theme.ink3)
                        }
                    }
                    .fixedSize()
                }
                if let sources = message.sources, !sources.isEmpty { FoundSources(sources: sources) }
            } else {
                Text(WorkSummary.text(message)).foregroundStyle(hoverState.wrappedValue ? Theme.ink2 : Theme.ink3).lineLimit(1)
                    .monospacedDigit()
                if message.steps.contains(where: \.failed) {
                    Image(systemName: "exclamationmark.circle.fill").font(Typo.caption).foregroundStyle(Theme.need)
                        .accessibilityLabel(T("Did not work", table: "Answers"))
                }
            }
            if canOpen {
                Image(systemName: "chevron.right").font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink3)
                    .rotationEffect(.degrees(open ? 90 : 0))
                    .accessibilityHidden(true)
            }
        }
        .font(Typo.callout)
        // "Working" turns into "Worked for 18 s" as a crossfade, not a jump.
        .animation(Theme.quick, value: live)
        .padding(.horizontal, Space.m)
        .frame(height: 28)
        .background(hoverState.wrappedValue ? Theme.rowHover : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
        .contentShape(Rectangle())
        .padding(.leading, -Space.m)
    }

    /// Nothing has come from the AI yet and it is still starting.
    private var showsStarting: Bool { live && starting && !asks && message.steps.isEmpty && message.text.isEmpty && thinking == nil }

    /// What "starting" means, for those who want to know.
    private var startingInfo: some View {
        Button { infoState.wrappedValue.toggle() } label: {
            Image(systemName: "info.circle").font(Typo.callout).foregroundStyle(Theme.ink3)
                .frame(width: 24, height: 28).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(T("Why this takes a moment", table: "App"))
        .accessibilityLabel(T("Why this takes a moment", table: "App"))
        .popover(isPresented: infoState.projectedValue, arrowEdge: .bottom) {
            StartingExplanation()
        }
    }

    private func stepRow(_ group: WorkSummary.Group) -> some View {
        HStack(alignment: .top, spacing: Space.m) {
            Group {
                if !group.done && live {
                    if asks { Image(systemName: "questionmark").font(Typo.caption.weight(.bold)).foregroundStyle(Theme.accent) } else { SpinRing(size: 11, lineWidth: 1.5) }
                }
                else if group.failed { Image(systemName: "exclamationmark").font(Typo.caption.weight(.bold)).foregroundStyle(Theme.need) }
                else { Image(systemName: "checkmark").font(Typo.caption.weight(.semibold)).foregroundStyle(Theme.ink3) }
            }
            .frame(width: 14, height: 14)
            .padding(.top, 2)
            .contentTransition(.symbolEffect(.replace))
            .accessibilityLabel(!group.done && live ? asks ? T("Waiting for your answer", table: "Answers") : T("Running", table: "Answers") : group.failed ? T("Did not work", table: "Answers") : T("Done", table: "Answers"))
            Text(group.label)
                .foregroundStyle(group.done || !live ? Theme.ink3 : Theme.ink)
                .fixedSize(horizontal: false, vertical: true)
            if group.steps.count > 1 {
                Text(verbatim: "\(group.steps.count)×").monospacedDigit().foregroundStyle(Theme.ink3).fixedSize()
            }
            // Where the time goes: the running step counts up, a finished one of a second or more says how long it took.
            if !group.done && live {
                if !asks, let started = group.steps.last?.started { ElapsedSeconds(since: started).foregroundStyle(Theme.ink3) }
            } else if let duration = group.duration, duration >= 1 {
                Text(Self.time(duration)).monospacedDigit().foregroundStyle(Theme.ink3).fixedSize()
            }
        }
        .font(Typo.footnote)
        .padding(.vertical, 3)
        .frame(minHeight: 24, alignment: .leading)
        .accessibilityElement(children: .combine)
    }

    /// What she is doing right now: the running step, the AI starting, words coming in, else thinking. With the steps
    /// open the running one shows right below, so the row only says she is working.
    private var nowLabel: String {
        if asks { return T("Waiting for your answer", table: "Answers") }
        if let waiting { return waiting }
        if let step = message.steps.last(where: { !$0.done }) { return open ? T("Working…", table: "App") : step.label }
        if showsStarting { return T("Starting my AI…", table: "App") }
        return writing ? T("Writing…", table: "App") : T("Thinking…", table: "App")
    }

    /// "18 s", "2 min 5 s".
    nonisolated static func time(_ duration: TimeInterval) -> String {
        let seconds = max(1, Int(duration.rounded()))
        if seconds < 60 { return T("%lld s", table: "App", seconds) }
        return T("%lld min %lld s", table: "App", seconds / 60, seconds % 60)
    }
}

/// What she has read so far, one small sign after the other as she finds it; under the finished answer the same sources
/// have their names (`SourceChips`).
private struct FoundSources: View {
    var sources: [ChatSource]
    private static let shown = 5

    var body: some View {
        HStack(spacing: -4) {
            ForEach(sources.suffix(Self.shown), id: \.self) { source in
                Image(systemName: SourceChips.symbol(source.kind))
                    .font(.system(size: 9, weight: .medium)).foregroundStyle(Theme.ink2)
                    .frame(width: 18, height: 18)
                    .background(Theme.chatCard, in: Circle())
                    .overlay { Circle().strokeBorder(Theme.hairlineLifted, lineWidth: 1) }
                    .transition(Theme.reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.6)))
            }
            if sources.count > Self.shown {
                Text(verbatim: "+\(sources.count - Self.shown)").font(Typo.caption).monospacedDigit().foregroundStyle(Theme.ink3).padding(.leading, Space.m)
            }
        }
        .fixedSize()
        .animation(Theme.arrive, value: sources.count)
        .help(sources.map(\.name).joined(separator: "\n"))
        .accessibilityElement()
        .accessibilityLabel(T("Read %@", table: "Answers", sources.map(\.name).joined(separator: ", ")))
    }
}

/// Seconds since `since` ("8 s", "1 min 5 s"), ticking once a second; nothing in the first second, so quick steps stay
/// quiet. The digits change without rolling: that drew the window sixty times a second. The caller sets font and colour.
struct ElapsedSeconds: View {
    var since: Date

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let seconds = context.date.timeIntervalSince(since)
            if seconds >= 1 {
                Text(WorkView.time(seconds))
                    .monospacedDigit()
            }
        }
        .fixedSize()
    }
}

/// Behind the info button while the AI starts: what is happening, in four sentences.
struct StartingExplanation: View {
    var body: some View {
        Text(T("My AI runs on this Mac, not on the internet. Before the first answer I load it into memory, which is several gigabytes. That takes a few seconds, or up to a minute when your Mac is busy. After ten minutes without a question I free the memory again.", table: "App"))
            .font(Typo.footnote).foregroundStyle(Theme.ink).lineSpacing(3)
            .fixedSize(horizontal: false, vertical: true)
            .frame(width: 280, alignment: .leading)
            .padding(Space.xl)
    }
}
