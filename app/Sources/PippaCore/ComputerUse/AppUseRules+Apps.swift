import Foundation

// Apps Pippa never uses: by identifier, and for apps no list knows, by what their own bundle says they are.

extension AppUseRules {
    public enum Block: String, Sendable, Equatable, CaseIterable {
        case pippa, commands, settings, passwords, automation, remote, store, finder, messages, browser, unknown

        /// The same reason under the same name. One added there is refused here too.
        init(_ block: SelectionRules.Block) { self = Block(rawValue: block.rawValue) ?? .unknown }

        /// One sentence for the person.
        public func tell(_ app: String) -> String {
            switch self {
            case .pippa: L("Pippa never uses her own windows.", table: "Computer")
            case .commands: L("Pippa never uses %@, because commands run there.", table: "Computer", app)
            case .settings: L("Pippa never changes system settings or installs anything. Please do that yourself.", table: "Computer")
            case .passwords: L("Pippa never uses %@, because it keeps passwords.", table: "Computer", app)
            case .automation: L("Pippa never uses %@, because it can control the whole Mac.", table: "Computer", app)
            case .remote: L("Pippa never uses %@, because it shows another computer or phone, and she can’t tell what she would click there.", table: "Computer", app)
            case .store: L("Pippa never uses %@, because things are bought and installed there.", table: "Computer", app)
            case .finder: L("Pippa doesn’t use the Finder. She works with files directly, so she can undo it.", table: "Computer")
            case .messages: L("Pippa doesn’t use %@, because messages go out to other people there. She can write you a mail draft, or a text to copy.", table: "Computer", app)
            case .browser: L("Pippa doesn’t use %@. She opens web pages in her own browser.", table: "Computer", app)
            case .unknown: L("Pippa can’t tell which app %@ is, so she doesn’t use it.", table: "Computer", app)
            }
        }

        /// What the AI does instead.
        var next: String {
            switch self {
            case .finder: "Nothing was read or done. Use search_files, list_folder or move_files for files."
            case .messages: "Nothing was read or done. Use mail_draft for a mail, or write the text into your answer so the person can copy it."
            case .browser: "Nothing was read or done. Use browse for web pages."
            default: "Nothing was read or done. Repeat the sentence in tell. Do not try another app or tool for it."
            }
        }
    }

    /// On top of the apps whose text Pippa never reads either (`SelectionRules.blocked`: passwords, commands, other computers).
    /// Lower case. An entry that ends in a dot stands for everything below it.
    static let blocked: [(Block, [String])] = [
        // The Mac itself: settings, disks, processes, installing, moving in, cleaning up.
        (.settings, ["com.apple.systempreferences", "com.apple.systemsettings", "com.apple.installer", "com.apple.diskutility", "com.apple.migrateassistant",
                     "com.apple.bootcampassistant", "com.apple.directoryutility", "com.apple.activitymonitor", "com.apple.airport.", "com.apple.audio.",
                     "com.apple.wifi.", "com.apple.backup.", "com.apple.systemprofiler", "com.apple.console", "com.macpaw.", "net.freemacsoft.appcleaner",
                     "com.titanium.", "at.obdev.", "com.objective-see.", "com.bombich.", "com.blacey.superduper", "com.daisydiskapp.", "com.nektony.",
                     "com.alienator88.", "com.corecode.", "com.davidbures.cork"]),
        (.automation, ["com.apple.scripteditor2", "com.apple.scripteditor", "com.apple.automator", "com.apple.shortcuts", "com.apple.siri.", "com.apple.campo", "com.apple.apps.launcher", "com.stairways.keyboardmaestro.",
                       "org.hammerspoon.hammerspoon", "com.hegenberg.bettertouchtool", "com.runningwithcrayons.", "com.raycast.", "com.latenightsw."]),
        (.remote, ["com.docker.", "dev.kdrag0n."]),
        (.store, ["com.apple.appstore", "com.apple.games", "com.setapp.", "com.valvesoftware.", "com.epicgames.", "com.gog.", "net.battle.", "com.ubisoft.", "com.ea.", "io.itch.",
                  "dev.aerolite.applite"]),
        (.finder, ["com.apple.finder"]),
        // A message there would go out past the card of `mail_send`, which shows recipients and text. Before the browsers: Thunderbird.
        (.messages, ["com.apple.mail", "com.microsoft.outlook", "com.readdle.", "it.bloop.", "org.mozilla.thunderbird", "org.mozilla.betterbird", "com.mimestream.", "com.freron.mailmate",
                     "com.canarymail.", "io.canarymail.", "com.postbox-inc.", "com.superhuman.", "ch.protonmail.", "com.apple.mobilesms", "com.apple.facetime", "com.apple.mobilephone",
                     "net.whatsapp.", "org.whispersystems.", "ru.keepcoder.telegram", "org.telegram.", "com.tdesktop.telegram", "com.tinyspeck.", "com.microsoft.teams", "com.microsoft.teams2",
                     "com.hnc.discord", "com.hnc.discord.", "com.facebook.", "com.viber.", "com.skype.", "us.zoom.", "com.cisco.webex", "cisco-systems.spark", "ch.threema.", "com.wire", "com.wearezeta.",
                     "im.riot.", "io.element.", "chat.rocket", "com.mattermost.", "mattermost.", "com.automattic.beeper.", "com.tencent.xinwechat", "jp.naver.line.mac"]),
        (.browser, ["com.apple.safari", "com.apple.safaritechnologypreview", "com.apple.safari.", "com.google.chrome", "com.google.chrome.", "org.mozilla.",
                    "com.microsoft.edgemac", "com.microsoft.edgemac.", "com.brave.browser", "com.brave.browser.", "company.thebrowser.", "com.operasoftware.",
                    "com.vivaldi.", "org.chromium.", "com.duckduckgo.", "app.zen-browser.", "com.kagi.", "org.torproject.", "ai.perplexity.", "com.openai.atlas"]),
    ]

    /// Why Pippa never uses this app; `nil`: she may ask for it. The lists first, then what the bundle says it is.
    public static func block(_ app: AppUseApp) -> Block? {
        if app.pid == getpid() { return .pippa }
        let id = app.bundleID.lowercased()
        for (block, entries) in blocked where entries.contains(where: { $0.hasSuffix(".") ? id.hasPrefix($0) : id == $0 }) { return block }
        return SelectionRules.block(bundleID: id).map(Block.init) ?? app.declares
    }

    /// What an app no list knows says about itself. `path`: where it lies.
    public static func declared(_ bundle: SelectionRules.Bundle, path: String = "") -> Block? {
        if let block = SelectionRules.declared(bundle) { return Block(block) }
        // Apple's own tools for the Mac itself.
        if ["/System/Applications/Utilities/", "/System/Library/CoreServices/"].contains(where: path.hasPrefix) { return .settings }
        // An app that opens web addresses has to say so, and one that writes mails or messages too.
        let schemes = (bundle.info["CFBundleURLTypes"] as? [[String: Any]] ?? []).flatMap { $0["CFBundleURLSchemes"] as? [String] ?? [] }.map { $0.lowercased() }
        if schemes.contains("http") || schemes.contains("https") { return .browser }
        return bundle.info["LSApplicationCategoryType"] as? String == "public.app-category.social-networking" || !Set(schemes).isDisjoint(with: ["mailto", "sms", "tel", "xmpp"]) ? .messages : nil
    }
}
