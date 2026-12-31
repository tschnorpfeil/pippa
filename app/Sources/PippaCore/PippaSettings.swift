import Foundation

/// Small settings file (settings.json) in the support folder.
public struct PippaSettings: Codable, Sendable, Equatable {
    /// Fixed port of the local server for Pi's models.json (`PiInstaller.stablePort`); chosen once. Stored under the
    /// old key so an existing setup keeps its port.
    public var serverPort: Int?
    /// On by default: short shown text documents go straight into Pi's message (`nil` = on).
    public var piInlineShortText: Bool?
    /// The model whose first download the person agreed to ("Set Up"): an interrupted download goes on by itself at
    /// the next start. `nil`: no consent kept.
    public var downloadConsent: String?
    /// The stronger model the person put off ("Not Now"): the start page no longer offers it, Settings still does.
    public var postponedModel: String?
    /// When notices may show (`nil` = as Pippa comes).
    public var proactivity: ProactivitySettings?
    /// The day on the start page and learned routines (`nil` = nothing chosen yet).
    public var today: TodaySettings?

    public var effectiveProactivity: ProactivitySettings { proactivity ?? ProactivitySettings() }

    enum CodingKeys: String, CodingKey {
        case serverPort = "llamaPort", piInlineShortText, downloadConsent, postponedModel, proactivity, today
    }

    public init(serverPort: Int? = nil, piInlineShortText: Bool? = nil, proactivity: ProactivitySettings? = nil) {
        self.serverPort = serverPort
        self.piInlineShortText = piInlineShortText
        self.proactivity = proactivity
    }

    /// Change only the kept download consent (load, change, save); nothing is written when it is already so.
    public static func saveDownloadConsent(_ key: String?, to base: URL) throws {
        var settings = load(from: base)
        guard settings.downloadConsent != key else { return }
        settings.downloadConsent = key
        try settings.save(to: base)
    }

    /// Change only the put-off model, in the same way.
    public static func savePostponedModel(_ key: String?, to base: URL) throws {
        var settings = load(from: base)
        guard settings.postponedModel != key else { return }
        settings.postponedModel = key
        try settings.save(to: base)
    }

    /// Missing or unreadable settings mean defaults; a file that exists but does not decode is logged.
    public static func load(from base: URL) -> PippaSettings {
        guard let data = try? Data(contentsOf: base.appendingPathComponent("settings.json")) else { return PippaSettings() }
        do { return try JSONDecoder().decode(PippaSettings.self, from: data) }
        catch { UserMessage.record(error, context: "settings-load"); return PippaSettings() }
    }

    public func save(to base: URL) throws {
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        let file = base.appendingPathComponent("settings.json")
        var data = try JSONEncoder().encode(self)
        // What older versions kept about routines stays until it is taken over (`TaskMigration`).
        // A file that cannot be read right now is not written over.
        if FileManager.default.fileExists(atPath: file.path), case let kept = try Data(contentsOf: file),
           let old = ((try? JSONSerialization.jsonObject(with: kept)) as? [String: Any])?["proactivity"] as? [String: Any],
           var new = try JSONSerialization.jsonObject(with: data) as? [String: Any] {
            new["proactivity"] = old.merging(new["proactivity"] as? [String: Any] ?? [:]) { $1 }
            data = try JSONSerialization.data(withJSONObject: new)
        }
        try data.write(to: file, options: .atomic)
    }
}
