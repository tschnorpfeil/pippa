import PippaCore
import WebKit

/// What the person is asked before cookies, sign-ins and everything else websites stored in Pippa's browser is deleted.
enum BrowserDataQuestion: Equatable {
    /// The names WebKit groups stored data by, usually the registrable domain: one of them may cover more than the page shown.
    case sites([String])
    case all
    /// Something is still there.
    case failed

    var title: String {
        switch self {
        case .sites(let names): T("Delete cookies and sign-ins of %@?", table: "Browser", names.formatted(.list(type: .and)))
        case .all: T("Delete cookies and sign-ins of all websites?", table: "Browser")
        case .failed: T("Not everything was deleted", table: "Browser")
        }
    }

    var message: String {
        switch self {
        case .sites: T("Everything stored for it in Pippa’s browser is deleted, and you’ll be signed out there. Open pages load again, and what you typed in them is lost. You can’t undo this.", table: "Browser")
        case .all: T("Everything websites stored in Pippa’s browser is deleted, and you’ll be signed out of all of them. Open pages load again, and what you typed in them is lost. You can’t undo this.", table: "Browser")
        case .failed: T("Quit Pippa, open her again and try once more.", table: "Browser")
        }
    }
}

/// Deleting what websites stored. Only the person starts it, from the panel's menu and from Settings, each time after a
/// question: it is no `BrowserAction`, so no tool and no step of Pippa's leads here. The temporary browser of an online AI
/// has a store of its own that is never touched, and sign-ins to online AIs are Pi's, not the browser's.
extension WKBrowserSession {
    /// The question for the website that is open. `nil`: none is.
    func dataQuestion() async -> BrowserDataQuestion? {
        guard !isOnline, let host = currentURL.flatMap(PippaMCPBrowserTool.normalizedHost) else { return nil }
        let names = Set(await storedData().map(\.displayName).filter { Self.covers($0, host) })
        return .sites(names.isEmpty ? [host] : names.sorted())
    }

    /// After the person's yes. `false`: something is still stored.
    func delete(_ question: BrowserDataQuestion) async -> Bool {
        guard !isOnline, question != .failed else { return false }
        func isMeant(_ name: String) -> Bool { if case .sites(let names) = question { names.contains(name) } else { true } }
        func isOpen(_ tab: Tab) -> Bool {
            guard tab.webView != nil else { return false }
            guard case .sites(let names) = question else { return true }
            let hosts = [tab.webView?.url, tab.popupWebView?.url, tab.lastURL].compactMap { $0.flatMap(PippaMCPBrowserTool.normalizedHost) }
            return names.contains { name in hosts.contains { Self.covers(name, $0) } }
        }
        let open = tabs.values.filter(isOpen)
        for tab in open {
            // A step of Pippa's there ends as with Stop, and she waits until the person gives the page back.
            personsHand(in: tab)
            // The longer yes was for the page as it was.
            if let nowhere = URL(string: "about:blank") { onArrival?(nowhere, tab.key) }
        }
        for _ in 0..<40 where open.contains(where: { $0.modelActions > 0 }) { try? await Task.sleep(for: .milliseconds(50)) }
        var left: [WKWebsiteDataRecord] = []
        for _ in 0..<3 {
            // Pages first: one that is still there could write everything back.
            for tab in tabs.values where isOpen(tab) { close(tab) }
            await localStore.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), for: await storedData().filter { isMeant($0.displayName) })
            // What only memory holds is no sign-in, and another website's page that shows a part of this one fills it again.
            left = await storedData().filter { isMeant($0.displayName) && $0.dataTypes != [WKWebsiteDataTypeMemoryCache] }
            if left.isEmpty { break }
        }
        for tab in open where tabs[tab.key] === tab && tab.webView == nil { loadAgain(tab) }
        return left.isEmpty
    }

    private func storedData() async -> [WKWebsiteDataRecord] { await localStore.dataRecords(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes()) }

    /// Whether data WebKit keeps under `name` belongs to `host`: the name itself, or anything below it.
    static func covers(_ name: String, _ host: String) -> Bool {
        let name = name.lowercased()
        return host == name || host.hasSuffix("." + name)
    }

    private func close(_ tab: Tab) {
        let views = [tab.webView, tab.popupWebView].compactMap { $0 }
        evict(tab)
        // Its process with it: the panel still holds the page for a moment, and its scripts would go on.
        for view in views { end(view) }
    }

    /// The tab's address in a new view, as if the person had typed it.
    private func loadAgain(_ tab: Tab) {
        guard let url = tab.lastURL else { return }
        tab.manualNavigation = true
        let view = materialize(tab)
        tab.leaves = .other
        view.load(URLRequest(url: url))
        sync(tab)
    }
}
