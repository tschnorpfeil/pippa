import Foundation

/// Categories of calm proactive matters that Pippa can prepare when opted in.
public enum ProactiveMatterKind: String, Codable, Sendable, Equatable, Hashable, CaseIterable {
    case morningBrief = "morning_brief"
    case watchedFile = "watched_file"
    case followUp = "follow_up"
    /// What a task prepared, or a question it brought back.
    case routine = "routine"
    /// New or moved appointments.
    case calendarChange = "calendar_change"
    /// Reminders that came due.
    case reminderDue = "reminder_due"
}

/// When Pippa may show a notice. What she does by herself is a task (docs/tasks.md); `dailyCap` is for suggestions nobody
/// ordered.
public struct ProactivitySettings: Codable, Sendable, Equatable {
    public static let validDailyCapRange = 1...2

    public var quietHoursEnabled: Bool
    public var quietStartHour: Int {
        didSet { quietStartHour = Self.clampHour(quietStartHour) }
    }
    public var quietEndHour: Int {
        didSet { quietEndHour = Self.clampHour(quietEndHour) }
    }
    public var dailyCap: Int {
        didSet { dailyCap = Self.clampDailyCap(dailyCap) }
    }
    public var mutedKinds: Set<ProactiveMatterKind>

    public init(
        quietHoursEnabled: Bool = true,
        quietStartHour: Int = 22,
        quietEndHour: Int = 8,
        dailyCap: Int = 2,
        mutedKinds: Set<ProactiveMatterKind> = []
    ) {
        self.quietHoursEnabled = quietHoursEnabled
        self.quietStartHour = Self.clampHour(quietStartHour)
        self.quietEndHour = Self.clampHour(quietEndHour)
        self.dailyCap = Self.clampDailyCap(dailyCap)
        self.mutedKinds = mutedKinds
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.quietHoursEnabled = try container.decodeIfPresent(Bool.self, forKey: .quietHoursEnabled) ?? true
        self.quietStartHour = Self.clampHour(try container.decodeIfPresent(Int.self, forKey: .quietStartHour) ?? 22)
        self.quietEndHour = Self.clampHour(try container.decodeIfPresent(Int.self, forKey: .quietEndHour) ?? 8)
        self.dailyCap = Self.clampDailyCap(try container.decodeIfPresent(Int.self, forKey: .dailyCap) ?? 2)
        // Unknown kinds (from a newer or older Pippa) are ignored instead of failing the whole settings file.
        let rawMuted = (try? container.decodeIfPresent([String].self, forKey: .mutedKinds)) ?? nil
        self.mutedKinds = Set((rawMuted ?? []).compactMap(ProactiveMatterKind.init(rawValue:)))
    }

    public func isMuted(_ kind: ProactiveMatterKind) -> Bool {
        mutedKinds.contains(kind)
    }

    public mutating func mute(_ kind: ProactiveMatterKind) {
        mutedKinds.insert(kind)
    }

    public mutating func unmute(_ kind: ProactiveMatterKind) {
        mutedKinds.remove(kind)
    }

    public static func clampDailyCap(_ value: Int) -> Int {
        min(max(value, validDailyCapRange.lowerBound), validDailyCapRange.upperBound)
    }

    public static func clampHour(_ value: Int) -> Int {
        min(max(value, 0), 23)
    }

    public static func clampMinute(_ value: Int) -> Int {
        min(max(value, 0), 59)
    }
}
