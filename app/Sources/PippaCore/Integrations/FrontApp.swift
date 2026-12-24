import AppKit
import ApplicationServices
import CryptoKit
import Foundation

// "Pippa knows the app in front." When the person calls Pippa, the app they were in is remembered before Pippa
// takes the focus (FrontmostTracker in the app). Only a label goes into Pi's message: app name and window title,
// 10 to 20 tokens (`FrontApp.label`), once per conversation and again only when the chip changes (`FrontLabelMemo`). The content comes only when the question is about it ("was steht hier?",
// "fass das zusammen"): Pippa reads it itself when the question points at it (`FrontQuestion`), otherwise Pi can ask with
// `front_read` (PippaMCPTools.swift).
// The person sees the label as a chip above the input field and can remove it with one click; without the chip,
// neither the label nor the content goes anywhere, also not with the online model.

/// The app the person was in when they called Pippa.
public struct FrontApp: Sendable, Equatable {
    public var name: String
    public var bundleID: String
    public var pid: pid_t
    /// Window or tab title, if Pippa could see it without asking (`FrontAppProbe.title`).
    public var title: String?

    public init(name: String, bundleID: String, pid: pid_t, title: String? = nil) {
        self.name = name; self.bundleID = bundleID; self.pid = pid; self.title = title
    }

    /// Titles longer than this are cut (a label, not content).
    public static let titleLimit = 80

    /// The title on one line, cut to `titleLimit`; `nil` if empty or only the app name.
    public var shortTitle: String? {
        let one = (title ?? "").split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        guard !one.isEmpty, one != name else { return nil }
        return one.count > Self.titleLimit ? String(one.prefix(Self.titleLimit - 1)) + "…" : one
    }

    /// The line before the question in Pi's message. A hint, not content: `front_read` reads the content.
    public func label(german: Bool) -> String {
        let title = shortTitle.map { german ? " – „\($0)“" : " – “\($0)”" } ?? ""
        return (german ? "[Im Vordergrund: " : "[In front: ") + name + title + "]"
    }

    public static let safari = "com.apple.Safari"
    public static let chrome = "com.google.Chrome"
}

/// What `front_read` found.
public struct FrontContent: Sendable, Equatable {
    public enum Kind: String, Sendable { case page, document }
    public var kind: Kind
    public var title: String
    /// Web address (browser tab).
    public var url: String?
    /// Path of the front document, if the app names one.
    public var file: URL?
    /// The text; empty if the app did not hand it out (Chrome without JavaScript from Apple Events, a scanned PDF).
    public var text: String
    /// `true` when the reader stopped early (node, depth, character or time limit).
    public var clipped: Bool
    public init(kind: Kind, title: String, url: String? = nil, file: URL? = nil, text: String, clipped: Bool = false) {
        self.kind = kind; self.title = title; self.url = url; self.file = file; self.text = text; self.clipped = clipped
    }
}

/// One open tab in Safari (1-based window and tab indices, matching AppleScript).
public struct SafariTab: Sendable, Equatable {
    public var windowIndex: Int
    public var tabIndex: Int
    public var title: String
    public var url: String
    public var active: Bool

    public init(windowIndex: Int, tabIndex: Int, title: String, url: String, active: Bool = false) {
        self.windowIndex = windowIndex
        self.tabIndex = tabIndex
        self.title = title
        self.url = url
        self.active = active
    }

    public var id: String { Self.id(url: url, title: title) }

    /// Safari has no id for a tab, and its place changes with every tab before it. The address and the title together say
    /// which page it is (an online bank has one address for all of them). Only the number of new messages at the start of
    /// a title ("(3) Inbox") may change meanwhile. Short, because the model copies it: half for the address, half for the title.
    public static func id(url: String, title: String) -> String {
        func short(_ text: String) -> String { String(SHA256.hash(data: Data(text.utf8)).hexString.prefix(8)) }
        return short(url) + short(title.replacing(/^\s*\(\d+\+?\)/, with: "").split(whereSeparator: \.isWhitespace).joined(separator: " "))
    }
    /// Whether this tab is at the address `id` was made from, whatever it shows there now.
    func isAtAddress(of id: String) -> Bool { self.id.prefix(8) == id.prefix(8) }

    /// Each tab with the id that opens it. Of several that look alike each says which of how many it is ("…-1of2"):
    /// once one of them is closed nobody can tell which, and none passes for another.
    public static func listed(_ tabs: [SafariTab]) -> [(id: String, tab: SafariTab)] {
        let count = Dictionary(grouping: tabs, by: \.id).mapValues(\.count)
        var seen: [String: Int] = [:]
        return tabs.map { tab in
            guard let all = count[tab.id], all > 1 else { return (tab.id, tab) }
            seen[tab.id, default: 0] += 1
            return ("\(tab.id)-\(seen[tab.id] ?? 1)of\(all)", tab)
        }
    }
}

/// Reading the app in front, for Pippa's MCP server. The real one asks the apps via Apple Events; checks use a stand-in.
public protocol FrontAppReading: Sendable {
    /// May Pippa ask this app? `ask: true` shows the system prompt.
    func frontAccess(_ app: FrontApp, ask: Bool) async -> IntegrationAccess
    /// `nil`: the app shows nothing Pippa can read (no window, not scriptable).
    func readFront(_ app: FrontApp) async throws -> FrontContent?
    /// The second way in, when Apple Events bring nothing (FrontAppAccessibility.swift). `nil`: none.
    var accessibility: (any AccessibilityFrontReading)? { get }
    /// All open Safari tabs across windows (via Apple Events, no JavaScript).
    func listSafariTabs() async throws -> [SafariTab]
    /// Native text of one specific Safari tab (`window` and `tab` are 1-based; `nil` if out of range).
    func readSafariTab(window: Int, tab: Int) async throws -> FrontContent?
}

public extension FrontAppReading {
    var accessibility: (any AccessibilityFrontReading)? { nil }
    func listSafariTabs() async throws -> [SafariTab] { [] }
    func readSafariTab(window: Int, tab: Int) async throws -> FrontContent? { nil }
}

/// The chip of the running answer: set by the app for one answer (PiRPCChat+Shown.swift), read by `front_read`.
/// `nil`: no chip (none, or removed by the person), so `front_read` reads nothing.
public final class FrontAppStage: @unchecked Sendable {
    public static let shared = FrontAppStage()
    private let lock = NSLock()
    private var app: FrontApp?
    public init() {}
    public var current: FrontApp? {
        get { lock.withLock { app } }
        set { lock.withLock { app = newValue } }
    }
}

// MARK: - Real

/// Safari, Chrome and every app with a front document (TextEdit, Preview, Pages …), via Apple Events in Pippa's process.
/// Other apps: the window's visible text via Accessibility (`accessibility`), only when Apple Events bring nothing.
public struct SystemFrontApp: FrontAppReading {
    public let accessibility: (any AccessibilityFrontReading)?
    public init(accessibility: (any AccessibilityFrontReading)? = SystemAccessibilityFrontReader()) {
        self.accessibility = accessibility
    }

    /// Apps without a scripting dictionary (Electron apps and the like) are not asked for Automation at all: the
    /// prompt would bring nothing, so `.unavailable` sends `front_read` straight to Accessibility.
    public func frontAccess(_ app: FrontApp, ask: Bool) async -> IntegrationAccess {
        guard FrontAppScript.isScriptable(bundleID: app.bundleID) else {
            return .unavailable(L("%@ can’t be read with Apple Events.", table: "Core", app.name))
        }
        return await AppleEvents.permission(bundle: app.bundleID, appName: app.name, ask: ask)
    }

    public func readFront(_ app: FrontApp) async throws -> FrontContent? {
        switch app.bundleID {
        case FrontApp.safari: return try await FrontAppScript.page(FrontAppScript.safari, app: app)
        case FrontApp.chrome: return try await FrontAppScript.page(FrontAppScript.chrome, app: app)
        default: return try await FrontAppScript.document(app)
        }
    }

    public func listSafariTabs() async throws -> [SafariTab] {
        try await FrontAppScript.safariTabs()
    }

    public func readSafariTab(window: Int, tab: Int) async throws -> FrontContent? {
        guard window >= 1, tab >= 1 else { return nil }
        return try await FrontAppScript.safariTabPage(window: window, tab: tab)
    }
}

/// Invented data only (PIPPA_DEMO=1, checks): never touches real apps.
public final class DemoFrontApp: FrontAppReading, @unchecked Sendable {
    public static var defaultSafariTabs: [SafariTab] {
        [
            SafariTab(windowIndex: 1, tabIndex: 1, title: "Mietkaution – Beispielseite", url: "https://beispiel.example/kaution", active: true),
            SafariTab(windowIndex: 1, tabIndex: 2, title: "Bahnverbindung Köln – München", url: "https://beispiel.example/bahn", active: false),
            SafariTab(windowIndex: 2, tabIndex: 1, title: "Stromtarif Vergleich 2026", url: "https://beispiel.example/strom", active: true),
        ]
    }

    public static var defaultSafariTabContents: [String: FrontContent] {
        [
            "1:1": FrontContent(kind: .page, title: "Mietkaution – Beispielseite", url: "https://beispiel.example/kaution",
                                text: "Die Kaution darf höchstens drei Nettokaltmieten betragen (Beispieltext)."),
            "1:2": FrontContent(kind: .page, title: "Bahnverbindung Köln – München", url: "https://beispiel.example/bahn",
                                text: "ICE 515 ab Köln Hbf 08:55, an München Hbf 13:26, Gleis 6 (Beispieltext)."),
            "2:1": FrontContent(kind: .page, title: "Stromtarif Vergleich 2026", url: "https://beispiel.example/strom",
                                text: "Arbeitspreis 31,4 ct/kWh, Grundpreis 14,90 € pro Monat (Beispieltext)."),
        ]
    }

    public var access: IntegrationAccess
    public var content: FrontContent?
    /// No Accessibility fallback unless a check sets one.
    public var accessibility: (any AccessibilityFrontReading)?
    public var safariTabs: [SafariTab]
    public var safariTabContents: [String: FrontContent]
    public init(access: IntegrationAccess = .granted,
                content: FrontContent? = FrontContent(kind: .page, title: "Mietkaution – Beispielseite", url: "https://beispiel.example/kaution",
                                                      text: "Die Kaution darf höchstens drei Nettokaltmieten betragen (Beispieltext)."),
                accessibility: (any AccessibilityFrontReading)? = nil,
                safariTabs: [SafariTab] = DemoFrontApp.defaultSafariTabs,
                safariTabContents: [String: FrontContent] = DemoFrontApp.defaultSafariTabContents) {
        self.access = access; self.content = content; self.accessibility = accessibility
        self.safariTabs = safariTabs; self.safariTabContents = safariTabContents
    }
    public func frontAccess(_ app: FrontApp, ask: Bool) async -> IntegrationAccess {
        if access == .notDetermined && ask { access = .granted }
        return access
    }
    public func readFront(_ app: FrontApp) async throws -> FrontContent? { content }
    public func listSafariTabs() async throws -> [SafariTab] { safariTabs }
    public func readSafariTab(window: Int, tab: Int) async throws -> FrontContent? {
        guard window >= 1, tab >= 1 else { return nil }
        if let found = safariTabContents["\(window):\(tab)"] { return found }
        guard let info = safariTabs.first(where: { $0.windowIndex == window && $0.tabIndex == tab }) else { return nil }
        return FrontContent(kind: .page, title: info.title, url: info.url.isEmpty ? nil : info.url, text: "")
    }
}

/// Read only: the front tab's title, address and text; the front document's path. Never changes anything.
enum FrontAppScript {
    /// Does the app take Apple Events scripts (`NSAppleScriptEnabled` or a scripting dictionary)? Unknown apps: yes,
    /// so nothing changes for them.
    static func isScriptable(bundleID: String) -> Bool {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID),
              let info = Bundle(url: url)?.infoDictionary else { return true }
        if info["OSAScriptingDefinition"] != nil { return true }
        switch info["NSAppleScriptEnabled"] {
        case let flag as Bool: return flag
        case let text as String: return ["yes", "true", "1"].contains(text.lowercased())
        case let number as NSNumber: return number.boolValue
        default: return false
        }
    }

    static let safari = """
    on frontTitle()
        tell application id "com.apple.Safari"
            if (count of documents) is 0 then return ""
            return name of front document
        end tell
    end frontTitle

    on frontPage()
        tell application id "com.apple.Safari"
            if (count of documents) is 0 then return {}
            set d to front document
            set theURL to ""
            try
                set theURL to (URL of d) as text
            end try
            set theText to ""
            try
                set theText to text of d
            end try
            return {name of d, theURL, theText}
        end tell
    end frontPage

    on listTabs()
        tell application id "com.apple.Safari"
            set out to {}
            set winCount to count of windows
            repeat with w from 1 to winCount
                try
                    set win to window w
                    set curIdx to 0
                    try
                        set curIdx to index of current tab of win
                    end try
                    set tabList to tabs of win
                    set tabCount to count of tabList
                    repeat with t from 1 to tabCount
                        set theTab to item t of tabList
                        set theName to ""
                        try
                            set v to name of theTab
                            if v is not missing value then set theName to v as text
                        end try
                        set theURL to ""
                        try
                            set v to URL of theTab
                            if v is not missing value then set theURL to v as text
                        end try
                        set isActive to (t is curIdx)
                        set end of out to {w, t, theName, theURL, isActive}
                    end repeat
                end try
            end repeat
            return out
        end tell
    end listTabs

    on tabPage(winIdx, tabIdx)
        tell application id "com.apple.Safari"
            if winIdx < 1 or winIdx > (count of windows) then return {}
            set win to window winIdx
            set tabCount to 0
            try
                set tabCount to count of tabs of win
            end try
            if tabIdx < 1 or tabIdx > tabCount then return {}
            set theTab to tab tabIdx of win
            set theName to ""
            try
                set v to name of theTab
                if v is not missing value then set theName to v as text
            end try
            set theURL to ""
            try
                set v to URL of theTab
                if v is not missing value then set theURL to v as text
            end try
            set theText to ""
            try
                set v to text of theTab
                if v is not missing value then set theText to v as text
            end try
            -- The tabs can move between these questions: then the text is another tab's.
            set theLast to ""
            try
                set v to URL of theTab
                if v is not missing value then set theLast to v as text
            end try
            if theLast is not theURL then return {}
            return {theName, theURL, theText}
        end tell
    end tabPage
    """

    /// The page text needs Chrome's "Allow JavaScript from Apple Events"; without it title and address only.
    static let chrome = """
    on frontTitle()
        tell application id "com.google.Chrome"
            if (count of windows) is 0 then return ""
            return title of active tab of front window
        end tell
    end frontTitle

    on frontPage()
        tell application id "com.google.Chrome"
            if (count of windows) is 0 then return {}
            set t to active tab of front window
            set theText to ""
            try
                set theText to execute t javascript "document.body.innerText"
            end try
            return {title of t, (URL of t) as text, theText}
        end tell
    end frontPage
    """

    /// Any app with documents (Cocoa standard suite): raw codes, so it compiles without the app's dictionary.
    /// `ppth` = path (TextEdit, Preview), `file` = file (Pages, Numbers, Keynote).
    static let documentSource = """
    on frontFile(appID)
        tell application id appID
            set theName to ""
            try
                set theName to (name of «class docu» 1) as text
            end try
            try
                set p to «property ppth» of «class docu» 1
                if p is not missing value then return {theName, p as text}
            end try
            try
                set f to «property file» of «class docu» 1
                if f is not missing value then return {theName, POSIX path of f}
            end try
            return {theName, ""}
        end tell
    end frontFile
    """

    static func page(_ source: String, app: FrontApp) async throws -> FrontContent? {
        let parts = try await AppleEvents.perform { () throws -> [String] in
            let reply = try AppleEvents.call(source, handler: "frontPage", appName: app.name)
            return AppleEvents.strings(reply)
        }
        guard parts.count >= 3 else { return nil }
        return FrontContent(kind: .page, title: parts[0], url: parts[1].isEmpty ? nil : parts[1], text: parts[2])
    }

    static func safariTabs() async throws -> [SafariTab] {
        try await AppleEvents.perform { () throws -> [SafariTab] in
            let reply = try AppleEvents.call(safari, handler: "listTabs", appName: "Safari")
            return ScriptValue(reply).items.compactMap { row -> SafariTab? in
                let f = row.items
                guard f.count >= 5, let w = f[0].number, let t = f[1].number else { return nil }
                return SafariTab(windowIndex: w, tabIndex: t, title: f[2].text ?? "", url: f[3].text ?? "", active: f[4].flag ?? false)
            }
        }
    }

    static func safariTabPage(window: Int, tab: Int) async throws -> FrontContent? {
        let parts = try await AppleEvents.perform { () throws -> [String] in
            let reply = try AppleEvents.call(safari, handler: "tabPage",
                                             [NSAppleEventDescriptor(int32: Int32(window)), NSAppleEventDescriptor(int32: Int32(tab))],
                                             appName: "Safari")
            return AppleEvents.strings(reply)
        }
        guard parts.count >= 3 else { return nil }
        return FrontContent(kind: .page, title: parts[0], url: parts[1].isEmpty ? nil : parts[1], text: parts[2])
    }

    /// The front document's file, read with Pippa's text reader (text layer only; scans go to `read_document`).
    static func document(_ app: FrontApp) async throws -> FrontContent? {
        let parts = try await AppleEvents.perform { () throws -> [String] in
            let reply = try AppleEvents.call(documentSource, handler: "frontFile", [NSAppleEventDescriptor(string: app.bundleID)], appName: app.name)
            return AppleEvents.strings(reply)
        }
        guard parts.count >= 2, !parts[1].isEmpty else { return nil }
        let url = URL(fileURLWithPath: parts[1])
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let text = await Task.detached(priority: .userInitiated) {
            TextReader.read(url, options: .init(maxPages: 5, ocr: false)).fullText.trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
        return FrontContent(kind: .document, title: parts[0].isEmpty ? url.lastPathComponent : parts[0], file: url, text: text)
    }
}
