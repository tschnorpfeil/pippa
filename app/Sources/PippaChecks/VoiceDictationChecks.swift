import Foundation
import PippaCore
#if canImport(AVFoundation)
import AVFoundation
#endif

/// Records every update the controller publishes, to prove no state is skipped or left hanging.
@MainActor
private final class VoiceUpdateLog {
    var states: [VoiceCaptureState] = []
    var drafts: [String] = []
}

@MainActor
private func makeController(_ stub: StubVoiceTranscriber, access: IntegrationAccess = .granted,
                            grantOnRequest: Bool = true) -> (VoiceDictationController, VoiceUpdateLog) {
    let controller = VoiceDictationController(transcriber: stub, microphoneAccess: { access },
                                              requestMicrophone: { grantOnRequest })
    let log = VoiceUpdateLog()
    controller.onUpdate = { state, draft in
        log.states.append(state)
        log.drafts.append(draft)
    }
    return (controller, log)
}

private let german = Locale(identifier: "de-DE")

@MainActor
private func voiceHappyPath() async -> Bool {
    let stub = StubVoiceTranscriber(segments: [
        .init(text: "Termin", isFinal: false),
        .init(text: "Termin morgen", isFinal: false),
        .init(text: "Termin morgen um neun.", isFinal: true),
        .init(text: "Bitte", isFinal: false),
    ])
    let (controller, log) = makeController(stub)
    await controller.start(base: "Notiz:", locale: german)
    let listening = controller.state == .listening
    let final = await controller.stop()
    let counts = await stub.snapshot
    return listening
        && final == "Notiz: Termin morgen um neun. Bitte"
        && controller.state == .idle
        && log.drafts.contains("Notiz: Termin morgen")
        && log.states.first == .preparing && log.states.contains(.listening) && log.states.contains(.stopping)
        && log.states.last == .idle
        && counts == .init(starts: 1, stops: 1, cancels: 0, running: false)
}

@MainActor
private func voiceDenied() async -> Bool {
    let stub = StubVoiceTranscriber()
    let (controller, _) = makeController(stub, access: .denied)
    await controller.start(base: "x", locale: german)
    let starts = await stub.snapshot.starts
    let deniedByAccess = controller.state == .denied && starts == 0 && controller.draft == "x"

    let (prompted, _) = makeController(StubVoiceTranscriber(), access: .notDetermined, grantOnRequest: false)
    await prompted.start(base: "", locale: german)

    let throwing = StubVoiceTranscriber(failure: .microphoneDenied)
    let (thrown, _) = makeController(throwing)
    await thrown.start(base: "", locale: german)

    return deniedByAccess && prompted.state == .denied && thrown.state == .denied
}

@MainActor
private func voiceUnsupportedLocale() async -> Bool {
    let stub = StubVoiceTranscriber(supportedLocales: [german])
    let (controller, _) = makeController(stub)
    await controller.start(base: "Hallo", locale: Locale(identifier: "tlh"))
    let running = await stub.snapshot.running
    return controller.state == .failed(.unsupportedLocale) && controller.draft == "Hallo"
        && !running && controller.state.canStart
}

@MainActor
private func voiceAssetUnavailable() async -> Bool {
    let stub = StubVoiceTranscriber(failure: .assetUnavailable)
    let (controller, _) = makeController(stub)
    await controller.start(base: "", locale: german)
    let running = await stub.snapshot.running
    return controller.state == .failed(.assetUnavailable) && !running
}

@MainActor
private func voiceSilenceAndCancel() async -> Bool {
    // Silence: start then stop with zero words leaves exactly the base text.
    let silent = StubVoiceTranscriber()
    let (controller, _) = makeController(silent)
    await controller.start(base: "Entwurf\n", locale: german)
    let final = await controller.stop()
    let silentCounts = await silent.snapshot
    let silenceOK = final == "Entwurf\n" && controller.state == .idle
        && silentCounts == .init(starts: 1, stops: 1, cancels: 0, running: false)

    // Cancel drops spoken text, restores base, and the controller can start again.
    let spoken = StubVoiceTranscriber(segments: [.init(text: "verwerfen", isFinal: true)])
    let (cancelling, _) = makeController(spoken)
    await cancelling.start(base: "Bleibt", locale: german)
    await cancelling.cancel()
    let cancelCounts = await spoken.snapshot
    let cancelOK = cancelling.state == .idle && cancelling.draft == "Bleibt"
        && cancelCounts == .init(starts: 1, stops: 0, cancels: 1, running: false)
    await cancelling.start(base: "Neu", locale: german)
    let restartCounts = await spoken.snapshot
    let restartOK = cancelling.state == .listening && restartCounts.starts == 2 && restartCounts.running
    await cancelling.stop()

    // Double stop/cancel and stop while idle are no-ops.
    let idle = StubVoiceTranscriber()
    let (noop, _) = makeController(idle)
    let idleStop = await noop.stop()
    await noop.cancel()
    let idleCounts = await idle.snapshot
    let idleOK = idleStop == "" && noop.state == .idle && idleCounts == .init(starts: 0, stops: 0, cancels: 0, running: false)

    return silenceOK && cancelOK && restartOK && cancelling.state == .idle && idleOK
}

@MainActor
private func voiceStreamEndsByItself() async -> Bool {
    let stub = StubVoiceTranscriber(segments: [.init(text: "fertig", isFinal: true)], finishAfterSegments: true)
    let (controller, _) = makeController(stub)
    await controller.start(base: "", locale: german)
    for _ in 0..<100 where controller.state != .idle { await Task.yield() }
    let counts = await stub.snapshot
    return controller.state == .idle && controller.draft == "fertig"
        && counts.cancels == 1 && !counts.running
}

/// Transcriber that holds `stop()` until resumed, to verify an overlapping `cancel()` + restart is never clobbered.
private actor SuspendedStopTranscriber: VoiceTranscribing {
    private var stopGate: CheckedContinuation<Void, Never>?
    private var stopEntered: CheckedContinuation<Void, Never>?
    private var stopWaiting = false
    private var stopReleased = false
    private var continuation: AsyncThrowingStream<VoiceTranscriptSegment, any Error>.Continuation?
    private var generation = 0
    var starts = 0
    var cancels = 0

    func start(locale: Locale) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        starts += 1
        generation += 1
        let (stream, cont) = AsyncThrowingStream<VoiceTranscriptSegment, any Error>.makeStream()
        continuation = cont
        return stream
    }

    func stop() async {
        let current = generation
        let cont = continuation
        if !stopReleased {
            await withCheckedContinuation { gate in
                stopGate = gate
                stopWaiting = true
                stopEntered?.resume()
                stopEntered = nil
            }
        }
        cont?.finish()
        if generation == current { continuation = nil }
    }

    func cancel() async {
        cancels += 1
        generation += 1
        continuation?.finish()
        continuation = nil
    }

    func waitUntilStopEntered() async {
        guard !stopWaiting, !stopReleased else { return }
        await withCheckedContinuation { cont in stopEntered = cont }
    }

    func releaseStop() {
        stopReleased = true
        stopWaiting = false
        stopGate?.resume()
        stopGate = nil
        stopEntered?.resume()
        stopEntered = nil
    }
}

@MainActor
private func voiceStaleStopDoesNotClobberNewSession() async -> Bool {
    let transcriber = SuspendedStopTranscriber()
    let controller = VoiceDictationController(transcriber: transcriber, microphoneAccess: { .granted }, requestMicrophone: { true })
    await controller.start(base: "Alt", locale: german)
    let staleStop = Task { await controller.stop() }
    await transcriber.waitUntilStopEntered()
    await controller.cancel()
    await controller.start(base: "Neu", locale: german)
    await transcriber.releaseStop()
    _ = await staleStop.value
    for _ in 0..<10 { await Task.yield() }
    let stillListening = controller.state == .listening && controller.draft == "Neu"
    let cancelsBeforeEnd = await transcriber.cancels
    await controller.cancel()
    let starts = await transcriber.starts
    let cancelsAfterEnd = await transcriber.cancels
    return stillListening && cancelsBeforeEnd == 1 && cancelsAfterEnd == 2
        && controller.state == .idle && starts == 2
}

func runVoiceDictationChecks() async {
    check("Voice: compose keeps base and separates with one space") {
        VoiceDraftMerger.compose(base: "Hallo", finalized: "Welt", volatile: "") == "Hallo Welt"
            && VoiceDraftMerger.compose(base: "Hallo ", finalized: "Welt", volatile: "") == "Hallo Welt"
            && VoiceDraftMerger.compose(base: "Hallo\n", finalized: "Welt", volatile: "heute") == "Hallo\nWelt heute"
            && VoiceDraftMerger.compose(base: "", finalized: "  Welt ", volatile: "") == "Welt"
            && VoiceDraftMerger.compose(base: "Hallo", finalized: "", volatile: "Welt") == "Hallo Welt"
            && VoiceDraftMerger.compose(base: "Hallo", finalized: ", Welt", volatile: "") == "Hallo, Welt"
    }

    check("Voice: compose with nothing spoken returns base exactly") {
        ["", "Hallo", "Hallo ", "Zeile\n", "  "].allSatisfy {
            VoiceDraftMerger.compose(base: $0, finalized: "", volatile: "") == $0
                && VoiceDraftMerger.compose(base: $0, finalized: " ", volatile: "\n") == $0
        }
    }

    check("Voice: accumulator replaces volatile and accumulates final segments") {
        var acc = VoiceTranscriptAccumulator()
        acc.apply(.init(text: "Ich", isFinal: false))
        acc.apply(.init(text: "Ich gehe", isFinal: false))
        let firstVolatile = acc.text == "Ich gehe" && acc.finalized.isEmpty
        acc.apply(.init(text: "Ich gehe heim.", isFinal: true))
        let afterFinal = acc.finalized == "Ich gehe heim." && acc.volatile.isEmpty
        acc.apply(.init(text: " Morgen", isFinal: false))
        acc.apply(.init(text: " Morgen früh", isFinal: false))
        let secondVolatile = acc.text == "Ich gehe heim. Morgen früh"
        acc.apply(.init(text: " Morgen früh.", isFinal: true))
        return firstVolatile && afterFinal && secondVolatile
            && acc.finalized == "Ich gehe heim. Morgen früh." && acc.volatile.isEmpty
            && acc.draft(base: "Plan:") == "Plan: Ich gehe heim. Morgen früh."
            && VoiceTranscriptAccumulator().isEmpty && VoiceTranscriptAccumulator().draft(base: "b") == "b"
    }

    check("Voice: capture state and error vocabulary") {
        let states: [VoiceCaptureState] = [.idle, .preparing, .listening, .stopping, .denied, .failed(.failed("x"))]
        let errors: [VoiceDictationError] = [.microphoneDenied, .unsupportedLocale, .assetUnavailable, .audioUnavailable, .failed("boom")]
        return states.map(\.canStart) == [true, false, false, false, true, true]
            && Set(errors.map { String(describing: $0) }).count == errors.count
            && VoiceDictationError.from(VoiceDictationError.assetUnavailable) == .assetUnavailable
            && VoiceDictationError.from(CocoaError(.fileNoSuchFile)) != .assetUnavailable
    }

    #if canImport(AVFoundation)
    check("Voice: microphone status maps without prompting") {
        VoiceMicrophoneAccess.access(for: .authorized) == .granted
            && VoiceMicrophoneAccess.access(for: .notDetermined) == .notDetermined
            && VoiceMicrophoneAccess.access(for: .denied) == .denied
            && VoiceMicrophoneAccess.access(for: .restricted) == .denied
            && [.granted, .notDetermined, .denied].contains(VoiceMicrophoneAccess.accessStatus())
    }
    #endif

    check("Voice: locale match is case-insensitive BCP-47") {
        let installed = [Locale(identifier: "de-DE"), Locale(identifier: "en_US")]
        return VoiceLocaleMatch.contains(installed, Locale(identifier: "de_DE"))
            && VoiceLocaleMatch.contains(installed, Locale(identifier: "DE-de"))
            && VoiceLocaleMatch.contains(installed, Locale(identifier: "en-US"))
            && !VoiceLocaleMatch.contains(installed, Locale(identifier: "de-AT"))
    }

    await checkAsync("Voice: installedLocales wins before AssetInventory status") {
        // A locale already in installedLocales is ready even if the inventory says `.supported`, and the inventory is
        // not consulted at all.
        nonisolated(unsafe) var asked = 0
        let installed = await VoiceAssetDecision.decide(isInstalledLocale: true) { asked += 1; return .supported }
        let reportedInstalled = await VoiceAssetDecision.decide(isInstalledLocale: false) { .installed }
        let needsInstall = await VoiceAssetDecision.decide(isInstalledLocale: false) { .supported }
        let downloading = await VoiceAssetDecision.decide(isInstalledLocale: false) { .downloading }
        return installed == .ready && asked == 0 && reportedInstalled == .ready
            && needsInstall == .install && downloading == .install
    }

    await checkAsync("Voice: happy path streams partial and final text into the draft") { await voiceHappyPath() }
    await checkAsync("Voice: denied microphone ends in .denied without starting capture") { await voiceDenied() }
    await checkAsync("Voice: unsupported locale fails cleanly") { await voiceUnsupportedLocale() }
    await checkAsync("Voice: missing speech asset fails cleanly") { await voiceAssetUnavailable() }
    await checkAsync("Voice: silence, cancel and repeated stop leave no hanging state") { await voiceSilenceAndCancel() }
    await checkAsync("Voice: a stream that ends by itself tears down and returns to idle") { await voiceStreamEndsByItself() }
    await checkAsync("Voice: stale stop never clobbers a restarted session") { await voiceStaleStopDoesNotClobberNewSession() }

    check("Voice: microphone repair target opens the microphone privacy pane") {
        let target = PermissionRepairTarget.microphone
        let data = try JSONEncoder().encode(target)
        let decoded = try JSONDecoder().decode(PermissionRepairTarget.self, from: data)
        return target.settingsURL.absoluteString == "x-apple.systempreferences:com.apple.preference.security?Privacy_Microphone"
            && decoded == .microphone
            && String(data: data, encoding: .utf8) == "\"microphone\""
            && PermissionRepairTarget.allCases.contains(.microphone)
    }

    check("Voice: audio meter normalizes silence, speech, clipping, and non-finite samples cleanly") {
        let silent = VoiceAudioMeter.normalizedLevel(rms: 0)
        let quiet = VoiceAudioMeter.normalizedLevel(rms: 0.005)
        let speech = VoiceAudioMeter.normalizedLevel(rms: 0.08)
        let loud = VoiceAudioMeter.normalizedLevel(rms: 1.0)
        let nan = VoiceAudioMeter.normalizedLevel(rms: .nan)
        let neg = VoiceAudioMeter.normalizedLevel(rms: -0.5)
        return silent == 0 && nan == 0 && neg == 0
            && quiet > 0 && quiet < speech && speech < loud && loud <= 1
    }

    check("Memory store: parses, saves atomically with 0600 permissions, removes one fact, and clears cleanly") {
        let memoryURL = dir("personal-memory").appendingPathComponent("memory.md")
        try PersonalMemoryStore.save(["Prefers short answers", "Doctor is Dr. Weber"], to: memoryURL)
        let loaded = PersonalMemoryStore.load(from: memoryURL)
        let perms = (try? fm.attributesOfItem(atPath: memoryURL.path)[.posixPermissions] as? Int) ?? 0
        let afterRemove = try PersonalMemoryStore.remove(fact: "Prefers short answers", in: memoryURL)
        let afterMissing = try PersonalMemoryStore.remove(fact: "Nonexistent fact", in: memoryURL)
        try PersonalMemoryStore.clear(at: memoryURL)
        let afterClear = PersonalMemoryStore.load(from: memoryURL)
        return loaded == ["Prefers short answers", "Doctor is Dr. Weber"]
            && (perms & 0o777) == 0o600
            && afterRemove == ["Doctor is Dr. Weber"]
            && afterMissing == ["Doctor is Dr. Weber"]
            && afterClear.isEmpty && !fm.fileExists(atPath: memoryURL.path)
    }
}
