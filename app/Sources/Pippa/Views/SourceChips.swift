import AppKit
import PippaCore
import SwiftUI

/// What the answer read, as chips; a click opens the file or the page. A web page can also open in Pippa's browser.
struct SourceChips: View {
    var sources: [ChatSource]
    private let shown = 3

    var body: some View {
        HStack(spacing: Space.s) {
            ForEach(sources.prefix(shown), id: \.self) { source in SourceChip(source: source) }
            if sources.count > shown {
                OverflowSourcesChip(sources: sources, overflowCount: sources.count - shown)
            }
        }
    }

    /// Long names shortened in the middle, so a chip keeps its own width.
    static func short(_ name: String, limit: Int = 30) -> String {
        guard name.count > limit else { return name }
        return name.prefix(limit / 2 - 1) + "…" + name.suffix(limit / 2 - 1)
    }

    static func symbol(_ kind: ChatSource.Kind) -> String {
        switch kind {
        case .file: "doc.text"
        case .mail: "envelope"
        case .web: "globe"
        }
    }

    static func open(_ source: ChatSource) {
        switch source.kind {
        case .file: NSWorkspace.shared.open(URL(fileURLWithPath: source.location))
        case .web: if let url = URL(string: source.location), ["http", "https"].contains(url.scheme) { NSWorkspace.shared.open(url) }
        case .mail:
            guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1",
                  let url = URL(string: source.location), url.scheme == "message" else { return }
            NSWorkspace.shared.open(url)
        }
    }

    /// A public web address of a source, which Pippa's own browser may open. Disabled in PIPPA_DEMO=1 (no real network).
    static func browsable(_ source: ChatSource) -> URL? {
        guard ProcessInfo.processInfo.environment["PIPPA_DEMO"] != "1",
              source.kind == .web, let url = URL(string: source.location), PippaMCPBrowserTool.isAllowedURL(url) else { return nil }
        return url
    }
}

private struct SourceChip: View {
    var source: ChatSource
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button { SourceChips.open(source) } label: {
            HStack(spacing: 5) {
                Image(systemName: SourceChips.symbol(source.kind)).font(Typo.caption)
                Text(SourceChips.short(source.name)).lineLimit(1).truncationMode(.middle)
            }
            // In a narrow window the chips give way (their names shorten further), not the buttons beside them.
            .fixedSize(horizontal: false, vertical: true)
            .font(Typo.caption).foregroundStyle(hoverState.wrappedValue ? Theme.ink : Theme.ink2)
            .padding(.horizontal, Space.m).frame(height: 24)
            .background(hoverState.wrappedValue ? Theme.rowHover : .clear, in: Capsule())
            .overlay(Capsule(style: .circular).inset(by: 0.5).stroke(Theme.hairline, lineWidth: 1))
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // Not `.disabled`, which dims the name of a source that has nothing to open.
        .allowsHitTesting(!source.location.isEmpty)
        .accessibilityRemoveTraits(source.location.isEmpty ? .isButton : [])
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering && !source.location.isEmpty } }
        .help(source.detail.map { "\(source.name) · \($0)" } ?? source.name)
        .contextMenu {
            if let url = SourceChips.browsable(source) {
                Button(T("Open in Pippa’s Browser", table: "Views")) {
                    let conversation = ChatModel.shared.currentID
                    Task { await WKBrowserSession.shared.openFromBridge(url, in: conversation) }
                }
            }
        }
    }
}

/// "+N" button opening a popover with every source the answer read.
private struct OverflowSourcesChip: View {
    var sources: [ChatSource]
    var overflowCount: Int
    private let openState = State(initialValue: false)
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button { openState.wrappedValue.toggle() } label: {
            Text(verbatim: "+\(overflowCount)")
                .font(Typo.caption.weight(.medium)).monospacedDigit()
                .foregroundStyle(hoverState.wrappedValue || openState.wrappedValue ? Theme.ink : Theme.ink2)
                .padding(.horizontal, Space.m).frame(height: 24)
                .background(hoverState.wrappedValue || openState.wrappedValue ? Theme.rowHover : .clear, in: Capsule())
                .overlay(Capsule(style: .circular).inset(by: 0.5).stroke(Theme.hairline, lineWidth: 1))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = hovering } }
        .help(T("Show all sources", table: "Views"))
        .accessibilityLabel(T("Show all %lld sources", table: "Views", sources.count))
        .popover(isPresented: openState.projectedValue, arrowEdge: .bottom) {
            SourcesPopover(sources: sources) { openState.wrappedValue = false }
        }
    }
}

private struct SourcesPopover: View {
    var sources: [ChatSource]
    var onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: Space.m) {
            Text(T("Sources", table: "Views"))
                .font(Typo.callout.weight(.semibold))
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(alignment: .leading, spacing: Space.xxs) {
                    ForEach(sources, id: \.self) { source in
                        SourcePopoverRow(source: source, onClose: onClose)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 280)
        }
        .padding(Space.l)
        .frame(width: 300, alignment: .leading)
    }
}

private struct SourcePopoverRow: View {
    var source: ChatSource
    var onClose: () -> Void
    private let hoverState = State(initialValue: false)

    private var canOpen: Bool { !source.location.isEmpty }

    var body: some View {
        Button {
            SourceChips.open(source)
            onClose()
        } label: {
            HStack(alignment: .top, spacing: Space.m) {
                Image(systemName: SourceChips.symbol(source.kind))
                    .font(Typo.footnote)
                    .foregroundStyle(Theme.ink3)
                    .frame(width: 16)
                    .padding(.top, 1)
                VStack(alignment: .leading, spacing: 1) {
                    Text(source.name)
                        .font(Typo.footnote)
                        .foregroundStyle(Theme.ink)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if let detail = source.detail, !detail.isEmpty {
                        Text(detail)
                            .font(Typo.caption)
                            .foregroundStyle(Theme.ink3)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
                if canOpen {
                    Image(systemName: "arrow.up.forward")
                        .font(Typo.caption.weight(.semibold)).imageScale(.small)
                        .foregroundStyle(Theme.ink3)
                        .padding(.top, 2)
                        .opacity(hoverState.wrappedValue ? 1 : 0)
                }
            }
            .padding(.horizontal, Space.s).padding(.vertical, Space.s)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(hoverState.wrappedValue ? Theme.rowHover : .clear,
                        in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .allowsHitTesting(canOpen)
        .accessibilityRemoveTraits(canOpen ? [] : .isButton)
        .onHover { hovering in withAnimation(Theme.quick) { hoverState.wrappedValue = canOpen && hovering } }
        .contextMenu {
            if let url = SourceChips.browsable(source) {
                Button(T("Open in Pippa’s Browser", table: "Views")) {
                    let conversation = ChatModel.shared.currentID
                    onClose()
                    Task { await WKBrowserSession.shared.openFromBridge(url, in: conversation) }
                }
            }
        }
    }
}
