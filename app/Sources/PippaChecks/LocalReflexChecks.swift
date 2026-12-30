import Foundation
import PippaCore
#if canImport(FoundationModels)
import FoundationModels
#endif

/// Minimal conformer that only knows `isAvailable`, to prove the default `availability` keeps old models working.
private struct LegacyReflex: LocalReflexModel {
    let isAvailable: Bool
    func conversationTitle(for prompt: String, language: String) async -> String? { nil }
}

/// Offline checks for the Tier-0 local reflex layer (`LocalReflex.swift`).
func runLocalReflexChecks() async {
    await checkAsync("LocalReflex: happy-path title generation returns clean title") {
        let stub = StubReflexModel(available: true) { _, language in
            language.hasPrefix("de") ? "Frist für Widerspruch" : "Lease Notice Period"
        }
        let en = await stub.conversationTitle(for: "Find my lease and tell me the notice period", language: "en")
        let de = await stub.conversationTitle(for: "Welche Frist gilt für den Widerspruch?", language: "de")
        return stub.isAvailable
            && en == "Lease Notice Period"
            && de == "Frist für Widerspruch"
            && stub.receivedLanguages == ["en", "de"]
    }

    await checkAsync("LocalReflex: unavailable model returns nil without invoking generator") {
        let stub = StubReflexModel(available: false) { _, _ in "Should Not Run" }
        let result = await stub.conversationTitle(for: "Check my calendar this week", language: "en")
        return !stub.isAvailable && result == nil && stub.callCount == 0
    }

    await checkAsync("LocalReflex: refusal and empty outputs sanitize to nil while legitimate policy titles stay") {
        let badOutputs = [
            "",
            "   \n\t  ",
            "...",
            "---",
            "I'm sorry, I cannot assist with that request.",
            "I cannot generate a title for this prompt.",
            "This request may contain sensitive content.",
            "As an AI, I cannot help with that.",
            "Es tut mir leid, ich kann dabei nicht helfen.",
            "Ich kann keinen Titel für diesen Inhalt erstellen.",
            "Untitled",
            "No title",
            "Kein Titel",
        ]
        for raw in badOutputs {
            if LocalReflexTitleSanitizer.sanitize(raw) != nil { return false }
        }
        let stub = StubReflexModel(available: true, title: "I'm sorry, I cannot assist with that.")
        let refused = await stub.conversationTitle(for: "Health insurance letter", language: "en")
        let legitimate = LocalReflexTitleSanitizer.sanitize("Insurance Policy Renewal")
        return refused == nil && legitimate == "Insurance Policy Renewal"
    }

    await checkAsync("LocalReflex: markdown, quotes, and newlines are stripped and titles cap at 60 chars") {
        let formatted = "\n  ### **\"Lease `Notice` Period\"**  \nHere is a short title for you."
        let cleaned = LocalReflexTitleSanitizer.sanitize(formatted)

        let germanQuotes = "  „Frist für *Widerspruch*“\nZweite Zeile"
        let cleanedDE = LocalReflexTitleSanitizer.sanitize(germanQuotes)

        let longWords = "Quarterly financial review and tax deduction summary for rental property management expenses"
        let cappedWords = LocalReflexTitleSanitizer.sanitize(longWords)

        let longSingleToken = String(repeating: "x", count: 95)
        let cappedToken = LocalReflexTitleSanitizer.sanitize(longSingleToken)

        let stub = StubReflexModel(available: true, title: "  # `\"Calendar Check\"`\nExtra line ")
        let fromStub = await stub.conversationTitle(for: "What is on my calendar?", language: "en")

        return cleaned == "Lease Notice Period"
            && cleanedDE == "Frist für Widerspruch"
            && fromStub == "Calendar Check"
            && (cappedWords?.count ?? 99) <= LocalReflexTitleSanitizer.maxTitleLength
            && cappedWords?.isEmpty == false
            && cappedWords?.contains("\n") == false
            && cappedToken?.count == LocalReflexTitleSanitizer.maxTitleLength
    }

    await checkAsync("LocalReflex: overlong prompt (>2000 chars) is truncated before passing to model") {
        let hugePrompt = String(repeating: "a", count: 2500) + " tail-that-must-not-pass"
        let stub = StubReflexModel(available: true) { prompt, _ in
            prompt.count <= LocalReflexTitleSanitizer.maxInputLength ? "Long Document Summary" : "Too Long"
        }
        let title = await stub.conversationTitle(for: hugePrompt, language: "en")
        let passed = stub.receivedPrompts.first
        return title == "Long Document Summary"
            && passed?.count == LocalReflexTitleSanitizer.maxInputLength
            && passed?.contains("tail-that-must-not-pass") == false
    }

    await checkAsync("LocalReflex: timeout and thrown errors return nil cleanly") {
        enum SampleError: Error { case guardrail }
        let failing = StubReflexModel(available: true) { _, _ in throw SampleError.guardrail }
        let failedResult = await failing.conversationTitle(for: "Summarize this letter", language: "en")

        let slow = StubReflexModel(available: true, timeout: .milliseconds(80)) { _, _ in
            try await Task.sleep(for: .seconds(5))
            return "Late Title"
        }
        let timedOut = await slow.conversationTitle(for: "Slow request", language: "en")
        return failedResult == nil && timedOut == nil
    }

    check("LocalReflex: manual-rename guard never overwrites user-renamed conversations") {
        let unchanged = ConversationTitlePolicy.shouldApplyRefinedTitle(
            current: "Find my lease and tell me the notice period",
            initial: "Find my lease and tell me the notice period",
            refined: "Lease Notice Period"
        )
        let renamedByUser = ConversationTitlePolicy.shouldApplyRefinedTitle(
            current: "Apartment Lease 2026",
            initial: "Find my lease and tell me the notice period",
            refined: "Lease Notice Period"
        )
        let emptyRefined = ConversationTitlePolicy.shouldApplyRefinedTitle(
            current: "Find my lease",
            initial: "Find my lease",
            refined: "   "
        )
        let refusedRefined = ConversationTitlePolicy.shouldApplyRefinedTitle(
            current: "Find my lease",
            initial: "Find my lease",
            refined: "I'm sorry, I cannot assist with that."
        )
        let identical = ConversationTitlePolicy.shouldApplyRefinedTitle(
            current: "Lease Notice Period",
            initial: "Lease Notice Period",
            refined: "Lease Notice Period"
        )
        return unchanged && !renamedByUser && !emptyRefined && !refusedRefined && !identical
    }

    await checkAsync("LocalReflex: AppleFoundationReflex honors PIPPA_NO_SYSTEM_MODEL in checks") {
        let reflex = AppleFoundationReflex(timeout: .milliseconds(200))
        let result = await reflex.conversationTitle(for: "Check my calendar", language: "en")
        return !reflex.isAvailable && result == nil
    }

    await checkAsync("LocalReflex: AppleFoundationReflex reports disabledByEnvironment and triage stays nil") {
        let reflex = AppleFoundationReflex(timeout: .milliseconds(200))
        let input = LocalReflexTriageInput(fileName: "Rechnung.pdf", fileExtension: "pdf", excerpt: "Bitte zahlen bis 12.12.")
        let result = await reflex.triage(input, timeout: .milliseconds(200))
        let ignoringEnv: any LocalReflexModel = AppleFoundationReflex(timeout: .milliseconds(200), respectDisableEnv: false)
        let bogusLocale = ignoringEnv.availability(for: "xx_XX")
        let bogusOK = ignoringEnv.availability == .available ? bogusLocale == .unsupportedLocale : bogusLocale != .disabledByEnvironment
        return reflex.availability == .disabledByEnvironment
            && reflex.availability(for: "de") == .disabledByEnvironment
            && !reflex.isAvailable
            && result == nil
            && ignoringEnv.availability != .disabledByEnvironment
            && ignoringEnv.isAvailable == (ignoringEnv.availability == .available)
            && bogusOK
    }

    check("LocalReflex: availability resolution keeps environment, OS, system and locale reasons apart") {
        let resolve = LocalReflexAvailability.resolve
        let systemReasons: [LocalReflexAvailability] = [.deviceNotEligible, .appleIntelligenceNotEnabled, .modelNotReady, .unavailable]
        let systemKept = systemReasons.allSatisfy {
            resolve(false, true, $0, true) == $0 && resolve(false, true, $0, false) == $0
        }
        return resolve(true, true, .available, true) == .disabledByEnvironment
            && resolve(true, false, .deviceNotEligible, false) == .disabledByEnvironment
            && resolve(false, false, .available, true) == .unsupportedOS
            && resolve(false, true, .available, false) == .unsupportedLocale
            && resolve(false, true, .available, true) == .available
            && systemKept
            && LocalReflexAvailability.allCases.filter(\.isAvailable) == [.available]
    }

    #if canImport(FoundationModels)
    check("LocalReflex: system availability maps every Apple reason to its own case") {
        typealias Reason = SystemLanguageModel.Availability.UnavailableReason
        return AppleFoundationReflex.systemState(.available) == .available
            && AppleFoundationReflex.systemState(.unavailable(Reason.deviceNotEligible)) == .deviceNotEligible
            && AppleFoundationReflex.systemState(.unavailable(Reason.appleIntelligenceNotEnabled)) == .appleIntelligenceNotEnabled
            && AppleFoundationReflex.systemState(.unavailable(Reason.modelNotReady)) == .modelNotReady
    }
    #endif

    await checkAsync("LocalReflex: explicit stub availability blocks titles and triage without invoking handlers") {
        let input = LocalReflexTriageInput(fileName: "Mahnung.pdf", fileExtension: "pdf", excerpt: "Zahlung fällig")
        let blocked: [LocalReflexAvailability] = LocalReflexAvailability.allCases.filter { $0 != .available }
        for reason in blocked {
            let titleStub = StubReflexModel(availability: reason) { _, _ in "Should Not Run" }
            let triageStub = StubReflexModel(availability: reason, triageResult: LocalReflexTriageResult(actionable: true))
            let title = await titleStub.conversationTitle(for: "Check my lease", language: "en")
            let verdict = await triageStub.triage(input, timeout: .seconds(1))
            guard titleStub.availability == reason, !titleStub.isAvailable, title == nil, titleStub.callCount == 0,
                  verdict == nil, triageStub.triageCallCount == 0 else { return false }
        }
        let overridesFlag = StubReflexModel(available: true, availability: .modelNotReady, title: "X")
        let legacyOn = LegacyReflex(isAvailable: true)
        let legacyOff = LegacyReflex(isAvailable: false)
        let legacyTriage = await legacyOn.triage(input)
        return !overridesFlag.isAvailable
            && StubReflexModel(available: false, title: nil).availability == .unavailable
            && StubReflexModel(title: nil).availability == .available
            && legacyOn.availability == .available
            && legacyOff.availability == .unavailable
            && legacyTriage == nil
    }

    await checkAsync("LocalReflex: triage timeout and refusal-style errors return nil cleanly") {
        enum Refusal: Error { case refused }
        let input = LocalReflexTriageInput(fileName: "Brief.pdf", fileExtension: "pdf", excerpt: "Frist 1. Januar")
        let slow = StubReflexModel(availability: .available, timeout: .milliseconds(80)) { _ in
            try await Task.sleep(for: .seconds(5))
            return LocalReflexTriageResult(actionable: true)
        }
        let refusing = StubReflexModel(availability: .available) { (_: LocalReflexTriageInput) in throw Refusal.refused }
        let timedOut = await slow.triage(input, timeout: .seconds(4))
        let refused = await refusing.triage(input, timeout: .seconds(4))
        return timedOut == nil && refused == nil && slow.triageCallCount == 1 && refusing.triageCallCount == 1
    }

    check("LocalReflex: input budget derives conservatively from context size and is hard-capped") {
        let limit = LocalReflexInputBudget.characterLimit
        return limit(0) == 2000
            && limit(-1) == 2000
            && limit(2048) == 2000
            && limit(4096) == 2000
            && limit(6144) == 3000
            && limit(8192) == 4000
            && limit(1_000_000) == LocalReflexInputBudget.maximumCharacters
            && LocalReflexInputBudget.fallbackContextSize == 4096
    }

    check("LocalReflex: oversized reflex input is cut to the budget while short input passes unchanged") {
        let oversized = String(repeating: "b", count: 5000) + " tail-that-must-not-pass"
        let small = LocalReflexInputBudget.truncate(oversized, contextSize: 4096)
        let large = LocalReflexInputBudget.truncate(oversized, contextSize: 32768)
        let short = "  Kurzer Brief mit Frist  "
        let untouched = LocalReflexInputBudget.truncate(short, contextSize: 4096)
        return small.count == 2000
            && large.count == 4000
            && !small.contains("tail-that-must-not-pass")
            && !large.contains("tail-that-must-not-pass")
            && untouched == "Kurzer Brief mit Frist"
    }
}
