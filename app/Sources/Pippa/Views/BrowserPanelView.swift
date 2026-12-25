import AppKit
import PippaCore
import SwiftUI
import WebKit

/// The Browser tab of the panel beside the chat: the page's bar, a strip of the conversations' tabs when there are
/// several, what needs an answer (a sign-in, a file, a search in the page), the page, and the line that says who uses it.
/// The page itself is the shown tab's web view in `WKBrowserSession`.
///
/// Colours come from `Theme` only. The system's own text styles and dividers blend with what lies behind this column;
/// they cannot be drawn into a picture, and over this panel's solid ground they gain nothing.
struct BrowserPanelView: View {
    @ObservedObject var browser: WKBrowserSession
    /// A public page the conversation read (`front_read`, a web source), offered while the panel is empty.
    var suggestion: URL?
    var conversation: String?
    /// A click on another tab: shows its conversation.
    var selectTab: (String) -> Void = { _ in }
    private let addressState = State(initialValue: "")
    private var enteredAddress: String {
        get { addressState.wrappedValue }
        nonmutating set { addressState.wrappedValue = newValue }
    }
    private let findState = State(initialValue: false)
    private let dataQuestionState = State<BrowserDataQuestion?>(initialValue: nil)
    @FocusState private var editingAddress: Bool

    var body: some View {
        VStack(spacing: 0) {
            bar
            if browser.tabItems.count > 1 { tabStrip }
            if let message = browser.handoffMessage { handoff(message) }
            if let host = browser.popupHost { popupHeader(host) }
            LoadingLine(progress: browser.progress, isLoading: browser.isLoading)
            if findState.wrappedValue, browser.hasPage { BrowserFindBar(browser: browser) { findState.wrappedValue = false } }
            if let file = browser.file { BrowserFileBar(file: file, folder: browser.filesFolderName, answer: browser.answerFile, close: browser.dismissFile) }
            if browser.isStuck { notice(T("This page isn’t answering.", table: "Browser"), T("End Page", table: "Browser"), browser.endPage) }
            else if let trouble = overPage { notice(trouble, browser.canTryAgain ? T("Try Again", table: "Browser") : nil, browser.reload) }
            ZStack {
                BrowserWebView(webView: browser.shownWebView)
                if let still = browser.still { Image(nsImage: still).frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity, alignment: .topLeading).accessibilityHidden(true) }
                BrowserFrame(model: browser.placeModel)
                if let state { BrowserStateView(state: state).background(Theme.chatInset) }
                if let article = browser.article, browser.hasPage { BrowserReaderView(article: article) }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .clipped()
            BrowserLine(browser: browser, ask: ask)
        }
        .animation(Theme.press, value: browser.file)
        .asksToDelete(dataQuestionState.projectedValue, in: browser)
        .onAppear { enteredAddress = Self.short(browser.currentURL) }
        .onChange(of: browser.currentURL) { _, url in
            if !editingAddress { enteredAddress = Self.short(url) }
        }
        // The whole address while the person edits or copies it.
        .onChange(of: editingAddress) { _, isEditing in
            let whole = browser.currentURL?.absoluteString ?? "", short = Self.short(browser.currentURL)
            if isEditing, enteredAddress == short { enteredAddress = whole } else if !isEditing, enteredAddress == whole { enteredAddress = short }
        }
        .onChange(of: browser.displayedKey) { findState.wrappedValue = false }
    }

    // MARK: The page's bar

    private var bar: some View {
        HStack(spacing: Space.xxs) {
            BarButton(symbol: "chevron.left", title: T("Back", table: "Views"), action: browser.goBack).disabled(!browser.canGoBack)
            BarButton(symbol: "chevron.right", title: T("Forward", table: "Browser"), action: browser.goForward).disabled(!browser.canGoForward)
            BarButton(symbol: browser.isLoading ? "xmark" : "arrow.clockwise",
                      title: browser.isLoading ? T("Stop loading", table: "Views") : T("Reload", table: "Views")) {
                browser.isLoading ? browser.stop() : browser.reload()
            }
            .disabled(browser.currentURL == nil && browser.restorableURL == nil)
            address.padding(.horizontal, Space.xs)
            menu
        }
        .padding(.horizontal, Space.m)
        .padding(.vertical, Space.s)
    }

    /// The person's address field works before any page or AI task is open.
    private var address: some View {
        HStack(spacing: Space.xs) {
            if browser.currentURL?.scheme == "https" {
                Image(systemName: "lock.fill").font(.system(size: 10)).accessibilityLabel(T("Secure connection", table: "Browser"))
            }
            TextField(T("Website address", table: "Views"), text: addressState.projectedValue, prompt: Text(T("Website address", table: "Views")).foregroundStyle(Theme.ink3))
                .textFieldStyle(.plain)
                .focused($editingAddress)
                // The field itself cuts a long address in the middle of a letter.
                .foregroundStyle(showsAddress ? .clear : Theme.ink)
                .overlay(alignment: .leading) {
                    if showsAddress {
                        let parts = Self.parts(enteredAddress)
                        HStack(spacing: 0) {
                            Text(verbatim: parts.site).truncationMode(.head).layoutPriority(1)
                            Text(verbatim: parts.page).foregroundStyle(Theme.ink2).truncationMode(.tail)
                        }
                        .lineLimit(1)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                    }
                }
                .accessibilityLabel(T("Website address", table: "Views"))
                .onSubmit {
                    editingAddress = false
                    Task { await browser.navigateManually(enteredAddress) }
                }
        }
        .font(Typo.footnote)
        .foregroundStyle(Theme.ink)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 5)
        .padding(.horizontal, Space.ml)
        .background(Theme.fill2, in: Capsule())
        .overlay { Capsule().strokeBorder(editingAddress ? Theme.accent : .clear, lineWidth: 1.5) }
        .help(browser.currentURL?.absoluteString ?? "")
    }

    /// Where the page comes from first: in a narrow field the site must not be cut away. An unencrypted page keeps its `http`.
    static func short(_ url: URL?) -> String {
        guard let url else { return "" }
        let text = url.absoluteString
        guard url.scheme == "https" else { return text }
        let rest = text.dropFirst("https://".count)
        return String(rest.hasPrefix("www.") ? rest.dropFirst(4) : rest).trimmingCharacters(in: CharacterSet(charactersIn: "/"))
    }

    /// Nobody is typing: the address is only read.
    private var showsAddress: Bool { !editingAddress && !enteredAddress.isEmpty && enteredAddress == Self.short(browser.currentURL) }

    /// The site, which always stays readable, and which page of it.
    static func parts(_ address: String) -> (site: String, page: String) {
        let start = address.range(of: "://")?.upperBound ?? address.startIndex
        let end = address[start...].firstIndex { "/?#".contains($0) } ?? address.endIndex
        return (String(address[..<end]), String(address[end...]))
    }

    private var menu: some View {
        Menu {
            Button(browser.article == nil ? T("Show Text Only", table: "Browser") : T("Show the Page", table: "Browser"), systemImage: "text.page") { browser.toggleReader() }
            Button(T("Find in Page…", table: "Browser"), systemImage: "magnifyingglass") { findState.wrappedValue = true; browser.closeReader() }
            Section(T("Size: %@", table: "Browser", Double(browser.zoom).formatted(.percent.precision(.fractionLength(0))))) {
                Button(T("Larger", table: "Browser"), systemImage: "plus.magnifyingglass") { browser.zoom(by: 1) }
                    .disabled(browser.zoom >= WKBrowserSession.zooms.last!)
                Button(T("Smaller", table: "Browser"), systemImage: "minus.magnifyingglass") { browser.zoom(by: -1) }
                    .disabled(browser.zoom <= WKBrowserSession.zooms.first!)
                Button(T("Actual Size", table: "Browser"), systemImage: "1.magnifyingglass") { browser.zoom(by: 0) }.disabled(browser.zoom == 1)
            }
            Section {
                Button(T("Open in Your Usual Browser", table: "Browser"), systemImage: "arrow.up.forward.app") { browser.openOutside() }
            }
            Section {
                Button(T("Delete Cookies and Sign-Ins…", table: "Browser"), systemImage: "trash") { Task { dataQuestionState.wrappedValue = await browser.dataQuestion() } }
            }
        } label: {
            Image(systemName: "ellipsis").font(Typo.footnote.weight(.semibold)).foregroundStyle(browser.hasPage ? Theme.ink2 : Theme.ink3)
                .frame(width: 26, height: 26).contentShape(Rectangle())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden)
        .fixedSize()
        .disabled(!browser.hasPage)
        .help(T("More for this page", table: "Browser"))
        .accessibilityLabel(T("More for this page", table: "Browser"))
    }

    /// One entry per conversation that has a page: its title, a dot while it waits for the person, and a close button.
    private var tabStrip: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: Space.xs) {
                ForEach(browser.tabItems) { item in
                    let shown = item.id == browser.displayedKey
                    HStack(spacing: Space.xs) {
                        if item.waiting {
                            Circle().fill(Theme.accent).frame(width: 6, height: 6)
                                .help(T("Waiting for you", table: "Views"))
                                .accessibilityLabel(T("Waiting for you", table: "Views"))
                        }
                        Button { if !shown { selectTab(item.id) } } label: {
                            Text(verbatim: item.title.isEmpty ? "…" : item.title).lineLimit(1).truncationMode(.middle)
                                .frame(maxWidth: 140, alignment: .leading)
                        }
                        .accessibilityAddTraits(shown ? .isSelected : [])
                        Button { browser.closeTab(item.id) } label: { Image(systemName: "xmark").font(.system(size: 8, weight: .semibold)) }
                            .help(T("Close tab", table: "Views"))
                            .accessibilityLabel(T("Close tab", table: "Views"))
                    }
                    .font(Typo.caption)
                    .foregroundStyle(shown ? Theme.ink : Theme.ink2)
                    .padding(.horizontal, Space.m)
                    .frame(height: 22)
                    .background(shown ? Theme.fill3 : .clear, in: Capsule())
                }
            }
            .buttonStyle(.plain)
            .padding(.horizontal, Space.l)
        }
        .padding(.bottom, Space.s)
    }

    // MARK: What needs the person

    private func handoff(_ message: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Image(systemName: "person.badge.key").accessibilityHidden(true)
            Text(message).font(Typo.callout).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.m)
            ActionPill(title: T("Done", table: "Views"), action: browser.finishHandoff)
        }
        .foregroundStyle(Theme.ink)
        .padding(Space.l)
        .background(Theme.accentTint)
    }

    /// A window the page opened (usually a sign-in), shown over the page until it closes itself or the person closes it.
    private func popupHeader(_ host: String) -> some View {
        HStack(spacing: Space.m) {
            Image(systemName: "macwindow.on.rectangle").accessibilityHidden(true)
            Text(host.isEmpty ? T("New window", table: "Views") : T("Window from %@", table: "Views", host))
                .font(Typo.footnote).lineLimit(1).truncationMode(.middle)
            Spacer(minLength: Space.m)
            BarButton(symbol: "xmark", title: T("Close this window and go back to the page", table: "Views"), action: browser.closePopup)
        }
        .foregroundStyle(Theme.ink2)
        .padding(.leading, Space.l).padding(.trailing, Space.m)
        .padding(.vertical, Space.xxs)
        .background(Theme.fill2)
    }

    /// Something went wrong, but there is still a page to look at.
    private func notice(_ trouble: String, _ title: String?, _ run: @escaping () -> Void) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: Space.m) {
            Text(trouble).font(Typo.footnote).foregroundStyle(Theme.need).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: Space.m)
            if let title { ActionPill(title: title, action: run) }
        }
        .padding(.horizontal, Space.l).padding(.vertical, Space.m)
        .background(Theme.needTint)
    }

    private var overPage: String? { browser.hasPage && browser.trouble != .stopped ? browser.navigationProblem : nil }

    // MARK: In the page's place

    private var state: BrowserState? {
        if browser.trouble == .stopped || !browser.hasPage && !browser.isLoading, let trouble = browser.trouble {
            return BrowserState(symbol: trouble.symbol, title: trouble.title, detail: trouble.detail, isTrouble: true,
                                action: browser.canTryAgain ? .init(title: T("Try Again", table: "Browser"), run: browser.reload) : nil)
        }
        if browser.hasPage { return nil }
        if browser.isLoading {
            let site = browser.currentURL.map(WKBrowserSession.site) ?? ""
            return BrowserState(title: site.isEmpty ? T("Loading the page", table: "Browser") : T("Loading %@", table: "Browser", site), isLoading: true)
        }
        // An evicted tab's own page first, else a page the conversation read.
        var action: BrowserState.Action?
        if let url = browser.restorableURL ?? suggestion, PippaMCPBrowserTool.normalizedHost(url) != nil {
            action = .init(title: T("Open %@ in Pippa", table: "Views", WKBrowserSession.site(url))) {
                if browser.restorableURL != nil { browser.reload() }
                else { Task { await browser.openFromBridge(url, in: conversation) } }
            }
        }
        return BrowserState(symbol: "globe", title: T("Open a website", table: "Views"),
                            detail: browser.navigationProblem ?? T("Enter a web address above.", table: "Views"), action: action)
    }

    private func ask() {
        guard let url = browser.currentURL else { return }
        ChatModel.shared.askAboutPage(WKBrowserSession.site(url))
    }
}

/// A symbol in the page's bar.
private struct BarButton: View {
    var symbol: String
    var title: String
    var action: () -> Void
    @Environment(\.isEnabled) private var enabled
    private let hoverState = State(initialValue: false)

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol).font(Typo.footnote.weight(.semibold))
                .foregroundStyle(enabled ? Theme.ink2 : Theme.ink3.opacity(0.55))
                .frame(width: 26, height: 26)
                .background(enabled && hoverState.wrappedValue ? Theme.rowHover : .clear, in: RoundedRectangle(cornerRadius: Radius.row, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in withAnimation(Theme.press) { hoverState.wrappedValue = hovering } }
        .help(title)
        .accessibilityLabel(title)
    }
}

/// The line under the bar; while a page loads, how much of it has arrived.
private struct LoadingLine: View {
    var progress: Double
    var isLoading: Bool

    var body: some View {
        Rectangle().fill(Theme.hairline).frame(height: 1)
            .overlay(alignment: .bottomLeading) {
                GeometryReader { place in
                    Rectangle().fill(Theme.accent)
                        .frame(width: place.size.width * max(0.06, min(1, progress)), height: 2)
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .opacity(isLoading ? 1 : 0)
                        .animation(Theme.stream, value: progress)
                }
                .frame(height: 2)
            }
            .accessibilityElement()
            .accessibilityLabel(isLoading ? T("Loading the page", table: "Browser") : "")
            .accessibilityValue(isLoading ? progress.formatted(.percent.precision(.fractionLength(0))) : "")
            .accessibilityHidden(!isLoading)
    }
}

/// Holds the shown tab's web view and swaps it when the conversation, or its popup, changes; SwiftUI only places it.
private struct BrowserWebView: NSViewRepresentable {
    let webView: WKWebView?
    func makeNSView(context: Context) -> NSView {
        let container = NSView()
        show(in: container)
        return container
    }
    func updateNSView(_ container: NSView, context: Context) { show(in: container) }

    private func show(in container: NSView) {
        if let webView, webView.superview === container, container.subviews.count == 1 { return }
        for view in container.subviews { view.removeFromSuperview() }
        guard let webView else { return }
        webView.removeFromSuperview()
        // A panel that is only just opening has no size yet: the page keeps the one it had until it has.
        if container.bounds.width > 1 { webView.frame = container.bounds }
        webView.autoresizingMask = [.width, .height]
        container.addSubview(webView)
    }
}
