import Foundation

/// For You, sorted the way a morning goes: what needs the person, what is prepared, and what comes back later.
public struct MorningPage: Sendable, Equatable {
    /// Something to decide or do: a letter, a due reminder, a moved appointment, a follow-up.
    public let needsYou: [ProactiveMatter]
    /// Ready to read: the brief, a preview, the result of a routine.
    public let prepared: [ProactiveMatter]

    public init(_ open: [ProactiveMatter]) {
        needsYou = open.filter(\.kind.needsPerson)
        prepared = open.filter { !$0.kind.needsPerson }
    }

    public var all: [ProactiveMatter] { needsYou + prepared }

    /// What is open now and what still sleeps. Something put off is open again the moment its time has come, whether or
    /// not the island may announce it.
    public static func sort(_ matters: [ProactiveMatter], muted: Set<ProactiveMatterKind>, now: Date) -> (open: [ProactiveMatter], later: [ProactiveMatter]) {
        let heard = matters.filter { !$0.state.isHumanClosed && !muted.contains($0.kind) }
        func sleeps(_ matter: ProactiveMatter) -> Bool { matter.state == .snoozed && (matter.snoozedUntil ?? .distantPast) > now }
        return (heard.filter { !sleeps($0) }.sorted { ($0.updatedAt, $0.createdAt) > ($1.updatedAt, $1.createdAt) },
                heard.filter(sleeps).sorted { ($0.snoozedUntil ?? .distantFuture) < ($1.snoozedUntil ?? .distantFuture) })
    }
}

extension ProactiveMatterKind {
    public var needsPerson: Bool {
        switch self {
        case .watchedFile, .reminderDue, .calendarChange, .followUp: true
        case .morningBrief, .routine: false
        }
    }
}
