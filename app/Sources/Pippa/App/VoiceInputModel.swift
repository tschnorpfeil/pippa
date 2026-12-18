import Combine
import CoreGraphics
import Foundation
import PippaCore

/// Lightweight 24 Hz microphone level publisher kept separate from `VoiceInputModel` so waveform updates only redraw
/// the leaf `IslandVoiceBars` view (never `IslandPanelView`, `Island.refresh()`, or `Composer`).
@MainActor
final class VoiceAudioLevels: ObservableObject {
    /// Five-band smoothed microphone level (`0.12...1`) for the dictation waveform; rests at `0.12` when idle.
    @Published fileprivate(set) var bars: [CGFloat] = Array(repeating: 0.12, count: 5)
}

/// Dictation into the question field, on this Mac only. It starts on a click and never on its own, writes the words
/// into `ChatModel.draft` as they come (editable, never sent by itself, never rewritten by an AI), and stops cleanly
/// when the person sends, switches conversations, presses Escape or closes the island. At rest nothing listens: the
/// controller opens the microphone only between `start` and `stop`/`cancel`.
@MainActor
final class VoiceInputModel: ObservableObject {
    static let shared = VoiceInputModel()

    @Published private(set) var state: VoiceCaptureState = .idle
    let meter = VoiceAudioLevels()

    private static let idleLevels: [CGFloat] = Array(repeating: 0.12, count: 5)
    private static let bandWeights: [CGFloat] = [0.58, 0.86, 1.0, 0.82, 0.54]
    private var meterPhase: Double = 0

    private let controller: VoiceDictationController
    private let locale: () -> Locale
    /// The draft the dictation writes into. Detached (nil) as soon as the draft belongs to something else: a sent
    /// message, another conversation, or the person's own typing. A late update of a dictation that is still winding
    /// down then never overwrites it.
    private weak var target: ChatModel?
    /// What this model last wrote into the draft: a different draft means the person typed meanwhile.
    private var written = ""
    /// Pending start task queued on MainActor, so a same-turn stop/cancel prevents it from opening the microphone.
    private var startTask: Task<Void, Never>?
    private var startID = 0

    convenience init() {
        self.init(controller: VoiceDictationController(transcriber: AppleDictationTranscriber()))
    }

    /// For checks and previews: any controller (for example one with `StubVoiceTranscriber`) and a fixed language.
    init(controller: VoiceDictationController, locale: @escaping () -> Locale = { VoiceInputModel.preferredLocale() }) {
        self.controller = controller
        self.locale = locale
        controller.onUpdate = { [weak self] state, draft in self?.update(state, draft) }
        controller.onLevel = { [weak self] level in self?.updateLevel(level) }
    }

    /// Preparing, listening or finishing: the microphone may be open or about to be.
    var isActive: Bool {
        if startTask != nil { return true }
        switch state {
        case .preparing, .listening, .stopping: return true
        case .idle, .denied, .failed: return false
        }
    }

    var isListening: Bool { state == .listening }

    /// The microphone button: starts dictating after what is already typed, or ends it and keeps the words.
    func toggle(into chat: ChatModel) {
        if startTask != nil {
            cancel()
            return
        }
        switch state {
        case .idle, .denied, .failed: start(into: chat)
        case .listening: stop()
        case .preparing: cancel()
        case .stopping: break
        }
    }

    private func start(into chat: ChatModel) {
        guard !isActive, controller.state.canStart else { return }
        target = chat
        written = chat.draft
        let base = chat.draft, locale = locale()
        startID += 1
        let id = startID
        startTask = Task { [weak self] in
            guard let self else { return }
            if self.startID == id { self.startTask = nil }
            guard !Task.isCancelled else { return }
            await self.controller.start(base: base, locale: locale)
        }
    }

    /// Ends listening and keeps the words in the field, editable. Nothing is sent.
    func stop() {
        guard isActive else { return }
        if cancelPendingStart() { return }
        Task { await controller.stop() }
    }

    /// Before the draft is sent or replaced: the microphone closes now, and whatever is in the field stays as it is.
    /// No later update of this dictation reaches the draft again.
    func stopForImmediateAction() {
        guard isActive else { return }
        target = nil
        if cancelPendingStart() { return }
        Task { await controller.stop() }
    }

    /// Drops what was dictated and puts back what was typed before.
    func cancel() {
        guard isActive else { return }
        if cancelPendingStart() { return }
        Task { await controller.cancel() }
    }

    /// Cancels a queued start task before `controller.start` has started.
    private func cancelPendingStart() -> Bool {
        guard let pending = startTask else { return false }
        pending.cancel()
        startTask = nil
        target = nil
        return true
    }

    /// Closes the note about a refused microphone or a failed dictation.
    func dismissError() {
        switch state {
        case .denied, .failed: state = .idle
        default: break
        }
    }

    private func updateLevel(_ raw: Float) {
        guard state == .listening else { return }
        let input = CGFloat(min(max(raw, 0), 1))
        meterPhase += 0.65
        var next = meter.bars
        for index in 0..<5 {
            let ripple = 0.88 + 0.12 * CGFloat(sin(meterPhase + Double(index) * 1.15))
            let target = min(1, max(0.12, 0.12 + input * Self.bandWeights[index] * ripple * 0.88))
            let current = next[index]
            let alpha: CGFloat = target > current ? 0.55 : 0.25
            next[index] = current + (target - current) * alpha
        }
        meter.bars = next
    }

    private func resetLevels() {
        meterPhase = 0
        if meter.bars != Self.idleLevels { meter.bars = Self.idleLevels }
    }

    private func update(_ new: VoiceCaptureState, _ draft: String) {
        if let chat = target {
            if chat.draft != written {
                // The person typed while listening: their text wins, the dictation ends without touching it.
                target = nil
                if new == .listening || new == .preparing { Task { await controller.stop() } }
            } else if chat.draft != draft {
                chat.draft = draft
                written = draft
            }
        }
        switch new {
        case .idle, .denied, .failed: target = nil
        case .preparing, .listening, .stopping: break
        }
        if new != .listening { resetLevels() }
        if state != new { state = new }
    }

    /// Dictation in the language Pippa speaks: the person's own region when it matches (de-AT, en-GB), otherwise the
    /// main one; any other language follows the system.
    nonisolated static func preferredLocale(appLanguage: String? = Bundle.module.preferredLocalizations.first,
                                            current: Locale = .current) -> Locale {
        switch appLanguage {
        case "de": current.language.languageCode?.identifier == "de" ? current : Locale(identifier: "de-DE")
        case "en": current.language.languageCode?.identifier == "en" ? current : Locale(identifier: "en-US")
        default: current
        }
    }

    /// The words for a failed dictation, in plain language.
    static func message(_ error: VoiceDictationError) -> String {
        switch error {
        case .microphoneDenied: T("Pippa may not use the microphone.", table: "App")
        case .unsupportedLocale: T("Dictation isn't available in this language on this Mac.", table: "App")
        case .assetUnavailable: T("The speech files for dictation couldn't be loaded. Try again later.", table: "App")
        case .audioUnavailable: T("No microphone found. Check the input in System Settings → Sound.", table: "App")
        case .failed: T("Dictation stopped unexpectedly. Try again.", table: "App")
        }
    }
}
