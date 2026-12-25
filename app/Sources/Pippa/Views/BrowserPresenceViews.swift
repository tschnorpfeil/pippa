import AppKit
import PippaCore
import SwiftUI

/// Around the element Pippa uses, above the web view. A light edge beside the accent, so it stands out on any page.
/// Clicks go through it to the page.
struct BrowserFrame: View {
    @ObservedObject var model: BrowserPlaceModel

    var body: some View {
        GeometryReader { place in
            if let frame = model.place?.frame(in: place.size) {
                RoundedRectangle(cornerRadius: min(Radius.control, frame.height / 2), style: .continuous)
                    .strokeBorder(Theme.accentFill, lineWidth: 2.5)
                    .background {
                        RoundedRectangle(cornerRadius: min(Radius.control, frame.height / 2) + 1.5, style: .continuous)
                            .strokeBorder(Color.white.opacity(0.9), lineWidth: 1.5).padding(-1.5)
                    }
                    .shadow(color: .black.opacity(0.35), radius: 2)
                    .frame(width: frame.width, height: frame.height)
                    .offset(x: frame.minX, y: frame.minY)
                    .transition(.opacity)
            }
        }
        .animation(Theme.press, value: model.place == nil)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

/// The strip under the page. It is always there and always as tall, so the page's own size never tells it that Pippa is
/// at work. Free: ask about the page. While Pippa uses it: what she does, and the buttons to take it from her or stop.
struct BrowserLine: View {
    @ObservedObject var browser: WKBrowserSession
    @ObservedObject private var settings = SettingsModel.shared
    var ask: () -> Void

    static let height: CGFloat = 42

    private var isAsking: Bool { browser.moment?.phase == .asking }
    private var text: String {
        if browser.isPaused { return T("Pippa waits for you", table: "Browser") }
        // Between two steps there is room for what the page misses.
        if browser.isKeptBack, browser.moment?.phase == .thinking { return T("Loading is paused on this page", table: "Browser") }
        return browser.moment?.text ?? T("Pippa is using this page", table: "Browser")
    }

    var body: some View {
        strip
        .frame(height: Self.height)
        .frame(maxWidth: .infinity)
        .background(Theme.sideTint)
        // Without a page there is nothing in it: no empty bar.
        .overlay(alignment: .top) { if browser.hasPage || browser.isWorking || browser.isPaused { Rectangle().fill(Theme.hairline).frame(height: 1) } }
        .accessibilityElement(children: .contain)
    }

    /// The buttons keep their words and their place from step to step; in a narrow panel the line takes a second row.
    private var strip: some View {
        HStack(spacing: Space.m) {
            if browser.isWorking || browser.isPaused {
                Image(systemName: browser.isPaused ? "pause.fill" : isAsking ? "hand.raised.fill" : "cursorarrow.motionlines")
                    .font(Typo.caption.weight(.semibold))
                    .foregroundStyle(browser.isPaused || isAsking ? Theme.need : Theme.accent)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(text)
                    .font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink)
                    .lineLimit(2).truncationMode(.tail).multilineTextAlignment(.leading)
                    .frame(minWidth: 0, alignment: .leading)
                    .help(browser.isPaused ? T("Pippa waits while you use the page", table: "Browser") : text)
                    .accessibilityAddTraits(.updatesFrequently)
                Spacer(minLength: Space.xs)
                if browser.isPaused { ActionPill(title: T("Continue", table: "Browser"), primary: true, action: browser.giveBack) }
                else {
                    ActionPill(title: T("Take Over", table: "Browser"), action: browser.takeOver)
                        .fixedSize()
                        .help(T("Use the page yourself. Pippa waits until you choose Continue.", table: "Browser"))
                }
                ActionPill(title: T("Stop", table: "Browser")) { browser.onStop() }
                    .fixedSize()
                    .help(T("Stop the answer", table: "Browser"))
            } else {
                if browser.isKeptBack {
                    Text(T("Loading paused. Scroll or click.", table: "Browser"))
                        .font(Typo.footnote).foregroundStyle(Theme.ink2)
                        .lineLimit(2).multilineTextAlignment(.leading)
                        .help(T("After a click by Pippa this page may show things, but not load or send anything until you use it.", table: "Browser"))
                }
                Spacer(minLength: 0)
                if browser.hasPage {
                    let isLocked = settings.isRestrictedOnline
                    GhostButton(title: T("Ask About This Page", table: "Browser"), symbol: "text.bubble", action: ask)
                        .disabled(isLocked)
                        .opacity(isLocked ? 0.6 : 1)
                        .help(isLocked ? T("The online AI you chose can’t see this browser. Choose the AI on this Mac, or allow Mac access.", table: "Browser")
                              : T("Starts a question about the page in the message field", table: "Browser"))
                }
            }
        }
        .padding(.leading, Space.l).padding(.trailing, Space.m)
    }
}

// MARK: - A file from the page

struct BrowserFileBar: View {
    var file: BrowserFileOffer
    var folder: String
    var answer: (Bool) -> Void
    var close: () -> Void

    var body: some View {
        // Hers are asked about in the chat; until a name is known there is nothing to say.
        if !file.name.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Image(systemName: symbol).foregroundStyle(tint).frame(width: 18).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: Space.xxs) {
                    Text(title).font(Typo.footnote.weight(.medium)).foregroundStyle(Theme.ink).lineLimit(2).truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                    if let detail { Text(detail).font(Typo.caption).foregroundStyle(Theme.ink2).fixedSize(horizontal: false, vertical: true) }
                    // Below the words: a name and what it may do need the panel's whole width.
                    HStack(spacing: Space.m) { Spacer(minLength: 0); buttons }.padding(.top, Space.xs)
                }
            }
            .padding(.horizontal, Space.l).padding(.vertical, Space.m)
            .background(file.phase == .asking && file.isProgram ? Theme.needTint : Theme.fill)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
            .accessibilityElement(children: .contain)
        }
    }

    private var symbol: String {
        switch file.phase {
        case .asking: file.isProgram ? "exclamationmark.triangle.fill" : "arrow.down.doc"
        case .loading: "arrow.down.circle"
        case .saved: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle"
        }
    }
    private var tint: Color {
        switch file.phase {
        case .asking: file.isProgram ? Theme.need : Theme.accent
        case .loading: Theme.accent
        case .saved: Theme.ok
        case .failed: Theme.bad
        }
    }
    private var title: String {
        switch file.phase {
        case .asking: T("Save “%@”?", table: "Browser", file.name)
        case .loading: T("Loading “%@”", table: "Browser", file.name)
        case .saved: T("“%@” is saved", table: "Browser", file.name)
        case .failed: T("“%@” couldn’t be saved", table: "Browser", file.name)
        }
    }
    private var detail: String? {
        switch file.phase {
        case .asking:
            let origin = [file.site.isEmpty ? nil : T("From %@", table: "Browser", file.site), file.size].compactMap { $0 }.joined(separator: " · ")
            return file.isProgram ? origin + "\n" + T("This file can start something on your Mac. Only save it if you trust the website.", table: "Browser") : origin
        case .loading: return file.size
        case .saved: return T("It’s in %@ and in your message field.", table: "Browser", folder)
        case .failed: return T("Nothing was kept.", table: "Browser")
        }
    }

    @ViewBuilder private var buttons: some View {
        switch file.phase {
        case .asking:
            // What can start something on the Mac is not saved by the button that catches the eye.
            ActionPill(title: T("Don’t Save", table: "Browser"), primary: file.isProgram) { answer(false) }
            ActionPill(title: T("Save", table: "Browser"), primary: !file.isProgram) { answer(true) }
        case .loading:
            ProgressView().controlSize(.small)
            ActionPill(title: T("Cancel", table: "Browser"), action: close)
        case .saved(let url):
            ActionPill(title: T("Show in Finder", table: "Browser")) { NSWorkspace.shared.activateFileViewerSelecting([url]) }
            ActionPill(title: T("Close", table: "Browser"), action: close)
        case .failed:
            ActionPill(title: T("Close", table: "Browser"), action: close)
        }
    }
}

// MARK: - Find

struct BrowserFindBar: View {
    @ObservedObject var browser: WKBrowserSession
    var close: () -> Void
    private let wordState = State(initialValue: "")
    private let missingState = State(initialValue: false)
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: Space.xs) {
            Image(systemName: "magnifyingglass").font(Typo.caption).foregroundStyle(Theme.ink2).accessibilityHidden(true)
            TextField(T("Find in this page", table: "Browser"), text: wordState.projectedValue,
                      prompt: Text(T("Find in this page", table: "Browser")).foregroundStyle(Theme.ink3))
                .textFieldStyle(.plain).font(Typo.footnote).foregroundStyle(Theme.ink)
                .focused($focused)
                .onSubmit { find() }
                .onChange(of: wordState.wrappedValue) { missingState.wrappedValue = false }
            if missingState.wrappedValue { Text(T("Not found", table: "Browser")).font(Typo.caption).foregroundStyle(Theme.need).fixedSize() }
            GhostButton(title: T("Previous", table: "Browser"), symbol: "chevron.up", compact: true) { find(backwards: true) }
            GhostButton(title: T("Next", table: "Browser"), symbol: "chevron.down", compact: true) { find() }
            GhostButton(title: T("Close", table: "Browser"), symbol: "xmark", compact: true, action: close)
        }
        .padding(.leading, Space.l).padding(.trailing, Space.m)
        .frame(height: 34)
        .background(Theme.fill)
        .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1) }
        .onAppear { focused = true }
        .onExitCommand(perform: close)
    }

    private func find(backwards: Bool = false) {
        let word = wordState.wrappedValue
        guard !word.isEmpty else { return }
        Task {
            let found = await browser.find(word, backwards: backwards)
            missingState.wrappedValue = !found
            if !found { WKBrowserSession.announce(T("Not found", table: "Browser")) }
        }
    }
}

// MARK: - In the page's place

struct BrowserState {
    struct Action { var title: String, run: () -> Void }
    var symbol = "globe"
    var title: String
    var detail: String?
    var isLoading = false
    var isTrouble = false
    var action: Action?
}

/// Empty, loading, failed, offline or blocked: one calm picture in the middle of the page's place.
struct BrowserStateView: View {
    var state: BrowserState

    var body: some View {
        VStack(spacing: Space.m) {
            if state.isLoading { ProgressView().controlSize(.small).padding(.bottom, Space.xs) }
            else {
                Image(systemName: state.symbol).font(.system(size: 30, weight: .light))
                    .foregroundStyle(state.isTrouble ? Theme.need : Theme.ink3)
                    .padding(.bottom, Space.xs)
                    .accessibilityHidden(true)
            }
            Text(state.title).font(Typo.headline).foregroundStyle(Theme.ink)
            if let detail = state.detail { Text(detail).font(Typo.callout).foregroundStyle(Theme.ink2) }
            if let action = state.action { ActionPill(title: action.title, action: action.run).padding(.top, Space.m) }
        }
        .multilineTextAlignment(.center)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 300)
        .padding(Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityElement(children: .contain)
    }
}

// MARK: - Text only

/// The page's text, taken out of it and drawn by Pippa.
struct BrowserArticle: Equatable {
    enum Kind: String { case title, heading, subheading, text, item, quote, code, note, row }
    struct Block: Equatable { var kind: Kind, text: String }
    var title: String
    var blocks: [Block]
}

struct BrowserReaderView: View {
    var article: BrowserArticle

    var body: some View {
        if article.blocks.isEmpty {
            BrowserStateView(state: BrowserState(symbol: "text.page.slash", title: T("This page has very little text", table: "Browser")))
                .background(Theme.chatCard)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: Space.ml) {
                    if article.blocks.first?.kind != .title, !article.title.isEmpty { Text(article.title).font(Typo.title).foregroundStyle(Theme.ink) }
                    ForEach(Array(article.blocks.enumerated()), id: \.offset) { block($0.element) }
                }
                .textSelection(.enabled)
                .frame(maxWidth: 620, alignment: .leading)
                .padding(Space.xxl)
                .frame(maxWidth: .infinity)
            }
            .background(Theme.chatCard)
        }
    }

    @ViewBuilder private func block(_ block: BrowserArticle.Block) -> some View {
        switch block.kind {
        case .title: Text(block.text).font(Typo.title).foregroundStyle(Theme.ink).accessibilityAddTraits(.isHeader)
        case .heading: Text(block.text).font(Typo.heading(2)).foregroundStyle(Theme.ink).padding(.top, Space.m).accessibilityAddTraits(.isHeader)
        case .subheading: Text(block.text).font(Typo.headline).foregroundStyle(Theme.ink).padding(.top, Space.xs).accessibilityAddTraits(.isHeader)
        case .text: Text(block.text).font(Typo.body).lineSpacing(Typo.reading).foregroundStyle(Theme.ink)
        case .item:
            HStack(alignment: .firstTextBaseline, spacing: Space.m) {
                Text(verbatim: "•").foregroundStyle(Theme.ink3).accessibilityHidden(true)
                Text(block.text).lineSpacing(Typo.reading).foregroundStyle(Theme.ink)
            }
            .font(Typo.body)
        case .quote:
            Text(block.text).font(Typo.body).lineSpacing(Typo.reading).foregroundStyle(Theme.ink2)
                .padding(.leading, Space.l)
                .overlay(alignment: .leading) { Capsule().fill(Theme.hairlineLifted).frame(width: 3) }
        case .code: Text(block.text).font(Typo.code).foregroundStyle(Theme.ink).padding(Space.l).frame(maxWidth: .infinity, alignment: .leading)
                .background(Theme.chatInset, in: RoundedRectangle(cornerRadius: Radius.control, style: .continuous))
        case .note: Text(block.text).font(Typo.footnote).foregroundStyle(Theme.ink2)
        case .row: Text(block.text).font(Typo.callout).foregroundStyle(Theme.ink)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay(alignment: .bottom) { Rectangle().fill(Theme.hairline).frame(height: 1).offset(y: Space.xs) }
        }
    }
}
