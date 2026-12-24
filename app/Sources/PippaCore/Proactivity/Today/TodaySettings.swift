import Foundation

/// The person's choices about the start page, kept in `settings.json`.
public struct TodaySettings: Codable, Sendable, Equatable {
    /// `nil`: not decided yet. The start page then asks once, on the page itself, before any title shows.
    public var showsDay: Bool?
    /// Count repeated questions on this Mac and offer once to make a routine of them.
    public var learnsRoutines: Bool

    public init(showsDay: Bool? = nil, learnsRoutines: Bool = true) {
        self.showsDay = showsDay; self.learnsRoutines = learnsRoutines
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        showsDay = (try? container.decodeIfPresent(Bool.self, forKey: .showsDay)) ?? nil
        learnsRoutines = ((try? container.decodeIfPresent(Bool.self, forKey: .learnsRoutines)) ?? nil) ?? true
    }

    /// Whoever switched calm notices on already has titles on the start page; everyone else says yes there first, because
    /// a calendar on a shared screen tells more than its owner means to.
    public func showsDay(calmNotices: Bool) -> Bool { showsDay ?? calmNotices }

    /// Changes only these choices in `settings.json` (load, change, save).
    public func save(to base: URL) throws {
        var file = PippaSettings.load(from: base)
        file.today = self
        try file.save(to: base)
    }
}
