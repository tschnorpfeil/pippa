import AppKit
import AVFoundation
import Combine
import PippaCore

/// Reads an answer aloud with the Mac's own voice, on this Mac only. One at a time, only after a click, and it stops
/// for everything that needs quiet or attention: dictation, a new question, another conversation, a closed window, and
/// when the answer is gone or no longer says what is being read.
@MainActor
final class ReadAloud: ObservableObject {
    static let shared = ReadAloud()

    /// The answer being read.
    @Published private(set) var message: UUID?
    /// Checks listen in here instead of the loudspeaker.
    var voice: any ReadingVoice = SystemReadingVoice()
    private var isThere: @MainActor () -> Bool = { true }
    private var dictation: AnyCancellable?
    private var closing: NSObjectProtocol?

    /// Starts reading `text`, or stops when it is being read. `isThere`: whether that text is still on screen (`recheck`).
    /// `false`: this Mac has no voice for its language.
    @discardableResult
    func toggle(_ id: UUID, text: String, while isThere: @escaping @MainActor () -> Bool) -> Bool {
        if message == id { stop(); return true }
        stop()
        let language = TextLanguage.code(of: text)
        let parts = AnswerExport.spoken(text, language: language)
        guard !parts.isEmpty else { return true }
        let reads = voice.read(parts, language: language) { [weak self] in
            if self?.message == id { self?.stop() }
        }
        guard reads else { return false }
        message = id
        self.isThere = isThere
        // The microphone would write down what the loudspeaker says.
        dictation = VoiceInputModel.shared.$state.sink { [weak self] state in if state == .preparing || state == .listening { self?.stop() } }
        // The window with the Stop button.
        if let window = NSApp.keyWindow {
            closing = NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: window, queue: nil) { [weak self] _ in
                MainActor.assumeIsolated { self?.stop() }
            }
        }
        return true
    }

    /// The conversations or the one shown have changed.
    func recheck() { if message != nil, !isThere() { stop() } }

    func stop() {
        guard message != nil else { return }
        message = nil
        isThere = { true }
        dictation = nil
        if let closing { NotificationCenter.default.removeObserver(closing) }
        closing = nil
        voice.stop()
    }
}

@MainActor
protocol ReadingVoice: AnyObject {
    /// `ended`: all parts were read. `false`: there is no voice for this language.
    func read(_ parts: [String], language: String?, ended: @escaping @MainActor () -> Void) -> Bool
    func stop()
}

/// The voice chosen in System Settings when the answer is in the Mac's language, otherwise the Mac's voice for that one.
@MainActor
final class SystemReadingVoice: NSObject, ReadingVoice, AVSpeechSynthesizerDelegate {
    private var synthesizer: AVSpeechSynthesizer?
    private var last: ObjectIdentifier?
    private var ended: (@MainActor () -> Void)?

    enum Choice: Equatable { case system, named(String), none }

    static func choice(for language: String?) -> Choice {
        guard let language else { return .system }
        func speaks(_ code: String) -> Bool { code.lowercased().split(separator: "-").first.map(String.init) == language.lowercased().split(separator: "-").first.map(String.init) }
        if speaks(AVSpeechSynthesisVoice.currentLanguageCode()) { return .system }
        let voices = AVSpeechSynthesisVoice.speechVoices().filter { speaks($0.language) }
        // The region the person uses, if they have named that language in System Settings.
        for wanted in Locale.preferredLanguages where speaks(wanted) {
            if let voice = AVSpeechSynthesisVoice(language: wanted) { return .named(voice.identifier) }
        }
        let usual = ["en": "en-US", "pt": "pt-PT", "zh": "zh-CN"][language] ?? "\(language)-\(language.uppercased())"
        return (AVSpeechSynthesisVoice(language: usual) ?? voices.max { $0.quality.rawValue < $1.quality.rawValue }).map { .named($0.identifier) } ?? .none
    }

    func read(_ parts: [String], language: String?, ended: @escaping @MainActor () -> Void) -> Bool {
        let choice = Self.choice(for: language)
        guard choice != .none else { return false }
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        self.synthesizer = synthesizer
        self.ended = ended
        for part in parts {
            let utterance = AVSpeechUtterance(string: part)
            if case .named(let identifier) = choice { utterance.voice = AVSpeechSynthesisVoice(identifier: identifier) }
            utterance.postUtteranceDelay = 0.15
            last = ObjectIdentifier(utterance)
            synthesizer.speak(utterance)
        }
        return true
    }

    func stop() {
        ended = nil
        last = nil
        synthesizer?.stopSpeaking(at: .immediate)
        synthesizer = nil
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        let id = ObjectIdentifier(utterance)
        Task { @MainActor in if id == self.last { self.ended?() } }
    }
}
