import Foundation
import PippaCore

// The review's lifecycle (issue #193, P5): cancel, closing the sheet, switching conversations and failed sends keep the
// person's edits in the conversation they belong to; a draft typed meanwhile is never overwritten; nothing is resent by
// itself. Synthetic data only.

func runShareDeskChecks() {
    let openai = ShareDestination(PiModelSelection(providerID: "openai", modelID: "gpt-fixture", providerName: "OpenAI"))
    let anthropic = ShareDestination(PiModelSelection(providerID: "anthropic", modelID: "claude-fixture", providerName: "Anthropic"))
    let rules = SourceSharing()
    let lease = URL(fileURLWithPath: "/Users/fixture/Documents/Lease.pdf")
    let scan = URL(fileURLWithPath: "/Users/fixture/Pictures/Scan.jpg")
    let mail = SharePiece(sources: [.mail], title: "Email “Rent”", text: "MAIL-MARKER-7 pay by Friday")
    let doc = SharePiece(sources: [.documents], title: "Lease.pdf", text: "DOC-MARKER-8 notice period")
    let typed = ShareComposer(text: "Is the notice right?", files: [lease])

    /// A review open in conversation "a", with the lease read and the person's edits made.
    func edited() -> ShareDesk {
        var desk = ShareDesk()
        let unread = desk.open(in: "a", destination: openai, handoff: false, composer: typed, fresh: [], rules: rules)
        guard unread == [lease], let id = desk.open?.id else { return desk }
        desk.add([doc], files: [lease], to: id, rules: rules)
        desk.update { plan in
            plan.question = "Is the notice period right? EDITED-Q"
            plan.pieces[0].text = "DOC-MARKER-8 EDITED-EXCERPT"
        }
        return desk
    }

    check("Review lifecycle: reopening during extraction keeps a single read and drops a removed file") {
        var desk = ShareDesk()
        let initial = ShareComposer(text: "Read", files: [lease])
        desk.open(in: "a", destination: openai, handoff: false, composer: initial, fresh: [], rules: rules)
        guard let id = desk.open?.id else { return false }
        _ = desk.cancel(current: "a", composer: initial)
        let secondRead = desk.open(in: "a", destination: openai, handoff: false, composer: initial, fresh: [], rules: rules)
        _ = desk.cancel(current: "a", composer: initial)
        desk.open(in: "a", destination: openai, handoff: false, composer: ShareComposer(text: "Read"), fresh: [], rules: rules)
        desk.add([SharePiece(sources: [.documents], title: "Lease", text: "Removed")], files: [lease], to: id, rules: rules)
        return secondRead.isEmpty && desk.open?.loading == false && desk.open?.plan.pieces.isEmpty == true
    }
    check("Review lifecycle: Cancel keeps every edit; the edited words go back into the unchanged composer; reopening resumes them") {
        var desk = edited()
        let id = desk.open?.id
        let back = desk.cancel(current: "a", composer: typed)
        let unread = desk.open(in: "a", destination: openai, handoff: false, composer: back ?? typed, fresh: [], rules: rules)
        guard let review = desk.open else { return false }
        return back?.text == "Is the notice period right? EDITED-Q" && back?.files == [lease] && unread.isEmpty
            && review.id == id && review.plan.question == "Is the notice period right? EDITED-Q"
            && review.plan.pieces.map(\.text) == ["DOC-MARKER-8 EDITED-EXCERPT"] && desk.parked.isEmpty && !review.loading
    }
    check("Review lifecycle: a removed file takes its part along, a new one is read; parts are offered under today's rules") {
        var desk = edited()
        guard let id = desk.open?.id else { return false }
        desk.add([mail], to: id, rules: rules)
        _ = desk.cancel(current: "a", composer: typed)
        var stricter = rules; stricter.mail = .localOnly
        let unread = desk.open(in: "a", destination: openai, handoff: false, composer: ShareComposer(text: typed.text, files: [scan]),
                               fresh: [], rules: stricter)
        guard let review = desk.open else { return false }
        return unread == [scan] && review.loading && review.plan.pieces.isEmpty && review.plan.withheld.map(\.title) == [mail.title]
            && review.plan.withheld.allSatisfy { $0.text.isEmpty } && review.files == [scan]
    }
    check("Review lifecycle: switching conversations parks the review with its own; Send there never lands in the other") {
        var desk = edited()
        desk.select("b")
        let elsewhere = desk.approve(current: "b", destination: openai, composer: ShareComposer(), rules: rules)
        let parkedHere = desk.parked(in: "a", handoff: false)
        var reopened = desk
        reopened.open(in: "a", destination: openai, handoff: false, composer: ShareComposer(), fresh: [], rules: rules, explicit: true)
        // A review that is still open while the shown conversation changed underneath (Island) is parked, not sent.
        var raced = edited()
        let racedOutcome = raced.approve(current: "b", destination: openai, composer: typed, rules: rules)
        guard case .send(let approval, let sent, let clear) = reopened.approve(current: "a", destination: openai, composer: typed, rules: rules)
        else { return false }
        return desk.open == nil && elsewhere == .nothing && parkedHere?.conversation == "a"
            && racedOutcome == .parked && raced.open == nil && raced.parked(in: "a", handoff: false) != nil
            && sent.conversation == "a" && clear && approval.message.contains("EDITED-EXCERPT") && approval.question.hasSuffix("EDITED-Q")
    }
    check("Review lifecycle: Send leaves a draft typed meanwhile alone; a changed recipient keeps the review open, nothing sent") {
        var desk = edited()
        guard case .send(_, _, let clear) = desk.approve(current: "a", destination: openai, composer: ShareComposer(text: "NEW-DRAFT"), rules: rules)
        else { return false }
        var changed = edited()
        let outcome = changed.approve(current: "a", destination: anthropic, composer: typed, rules: rules)
        var gone = edited()
        let local = gone.approve(current: "a", destination: nil, composer: typed, rules: rules)
        return !clear && outcome == .destinationChanged && changed.open != nil && local == .destinationChanged && gone.open != nil
    }
    check("Review lifecycle: a failed send is parked with its edits and the reason; never resent; words back only into an empty composer") {
        var desk = edited()
        guard case .send(_, let sent, _) = desk.approve(current: "a", destination: openai, composer: typed, rules: rules) else { return false }
        var busy = desk
        let intoBusy = busy.failed(sent, problem: "Provider error 500", current: "a", composer: ShareComposer(text: "TYPED-DURING-ANSWER"))
        var elsewhere = desk
        let intoOther = elsewhere.failed(sent, problem: "Provider error 500", current: "b", composer: ShareComposer())
        let intoEmpty = desk.failed(sent, problem: "Provider error 500", current: "a", composer: ShareComposer())
        let parked = busy.parked(in: "a", handoff: false)
        let resent = desk.approve(current: "a", destination: openai, composer: intoEmpty ?? ShareComposer(), rules: rules)
        return intoBusy == nil && intoOther == nil && intoEmpty == typed && parked?.problem == "Provider error 500"
            && parked?.plan.pieces.first?.text == "DOC-MARKER-8 EDITED-EXCERPT" && busy.open == nil
            && elsewhere.parked(in: "a", handoff: false) != nil && elsewhere.parked(in: "b", handoff: false) == nil
            && resent == .nothing && desk.open == nil
    }
    check("Review lifecycle: a read that finishes after Cancel joins the parked review, never another conversation's") {
        var desk = ShareDesk()
        desk.open(in: "a", destination: openai, handoff: true, composer: ShareComposer(text: "Q"), fresh: [], rules: rules)
        desk.reading()
        guard let id = desk.open?.id else { return false }
        _ = desk.cancel(current: "a", composer: ShareComposer(text: "Q"))
        desk.open(in: "b", destination: openai, handoff: true, composer: ShareComposer(text: "Other"), fresh: [], rules: rules)
        desk.add([mail], to: id, rules: rules)
        let parked = desk.parked(in: "a", handoff: true)
        return desk.open?.plan.pieces.isEmpty == true && parked?.plan.pieces.map(\.title) == [mail.title] && parked?.loading == false
    }
    check("Review lifecycle: a new question typed after Cancel replaces the old words; a single question and the online route park apart") {
        var desk = edited()
        _ = desk.cancel(current: "a", composer: typed)
        desk.open(in: "a", destination: openai, handoff: true, composer: ShareComposer(text: "Handoff Q"), fresh: [], rules: rules)
        _ = desk.cancel(current: "a", composer: ShareComposer(text: "Handoff Q"))
        desk.open(in: "a", destination: anthropic, handoff: false, composer: ShareComposer(text: "Something else", files: [lease]),
                  fresh: [], rules: rules)
        let review = desk.open
        desk.forget("a")
        return review?.plan.question == "Something else" && review?.plan.destination == anthropic
            && review?.plan.pieces.first?.text == "DOC-MARKER-8 EDITED-EXCERPT"
            && desk.open == nil && desk.parked.isEmpty
    }
    // A deleted conversation and Undo. The read that ran meanwhile may end while it is gone, after Undo, or after the
    // same file is being read again.
    for (name, ends) in [("while it was deleted", 0), ("after Undo", 1), ("after the file is read again", 2)] {
        check("Review lifecycle: after Delete and Undo Send works again, with the person's edits and each file once, when the read ended \(name)") {
            var desk = edited()
            guard let id = desk.open?.id else { return false }
            let photo = SharePiece(sources: [.documents], title: "Scan.jpg", text: "SCAN-MARKER-9")
            let words = desk.cancel(current: "a", composer: typed)?.text ?? "", both = ShareComposer(text: words, files: [lease, scan])
            guard desk.open(in: "a", destination: openai, handoff: false, composer: both, fresh: [], rules: rules) == [scan] else { return false }
            func ended() { desk.add([photo], files: [scan], to: id, rules: rules) }
            let taken = desk.take("a")
            if ends == 0 { ended() }
            desk.put(back: taken)
            if ends == 1 { ended() }
            let again = desk.open(in: "a", destination: openai, handoff: false, composer: both, fresh: [], rules: rules, explicit: true)
            if ends == 2 { ended() }
            let waits = desk.open?.loading == true
            // The new read finds the same file: a copy of its own.
            if !again.isEmpty { desk.add([SharePiece(sources: [.documents], title: "Scan.jpg", text: "SCAN-MARKER-9")], files: again, to: id, rules: rules) }
            let texts = desk.open?.plan.pieces.map(\.text) ?? []
            guard case .send(let approval, _, _) = desk.approve(current: "a", destination: openai, composer: both, rules: rules) else {
                print("    Send does nothing; loading \(desk.open?.loading ?? false), read again \(again.count)")
                return false
            }
            return texts == ["DOC-MARKER-8 EDITED-EXCERPT", "SCAN-MARKER-9"] && approval.question.hasSuffix("EDITED-Q") && waits == (ends == 0) && again == (ends == 1 ? [] : [scan])
        }
    }
    check("Review lifecycle: a file that is read again after Undo holds Send back until its own part is there") {
        var desk = ShareDesk()
        let one = ShareComposer(text: "Q", files: [lease]), two = ShareComposer(text: "Q", files: [lease, scan])
        guard desk.open(in: "a", destination: openai, handoff: false, composer: one, fresh: [], rules: rules) == [lease], let id = desk.open?.id else { return false }
        desk.put(back: desk.take("a"))
        guard desk.open(in: "a", destination: openai, handoff: false, composer: two, fresh: [], rules: rules) == [lease, scan] else { return false }
        desk.add([doc], files: [lease], to: id, rules: rules) // the read from before
        guard desk.open?.loading == true, desk.approve(current: "a", destination: openai, composer: two, rules: rules) == .nothing else { return false }
        desk.add([SharePiece(sources: [.documents], title: "Lease.pdf", text: "DOC-MARKER-8 notice period"), SharePiece(sources: [.documents], title: "Scan.jpg", text: "S")], files: [lease, scan], to: id, rules: rules)
        return desk.open?.loading == false && desk.open?.plan.pieces.map(\.title) == ["Lease.pdf", "Scan.jpg"]
    }
    check("Review lifecycle: a file the rules keep on this Mac is listed once, also when it was read twice") {
        var desk = ShareDesk(), strict = rules
        strict.documents = .localOnly
        desk.open(in: "a", destination: openai, handoff: false, composer: typed, fresh: [], rules: strict)
        guard let id = desk.open?.id else { return false }
        desk.put(back: desk.take("a"))
        desk.open(in: "a", destination: openai, handoff: false, composer: typed, fresh: [], rules: strict)
        for _ in 1...2 { desk.add([SharePiece(sources: [.documents], title: "Lease.pdf", text: "")], files: [lease], to: id, rules: strict) }
        return desk.open?.plan.withheld.map(\.title) == ["Lease.pdf"] && desk.open?.plan.pieces.isEmpty == true && desk.open?.loading == false
    }
}
