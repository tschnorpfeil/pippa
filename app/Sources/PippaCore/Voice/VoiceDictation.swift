import Foundation
#if canImport(AVFoundation)
import AVFoundation
#endif
#if canImport(Speech)
import Speech
#endif

// Voice dictation core: on-device only (SpeechAnalyzer + DictationTranscriber), no network, no model downloads
// beyond Apple's own speech assets. The pure parts (merging, accumulation, state, asset decision) are offline-testable;
// the live engine path sits behind `VoiceTranscribing` so the controller can be checked with `StubVoiceTranscriber`.

// MARK: - State and errors

public enum VoiceDictationError: Error, Sendable, Equatable {
    case microphoneDenied
    case unsupportedLocale
    case assetUnavailable
    case audioUnavailable
    case failed(String)

    /// Maps any thrown error onto the dictation vocabulary. Unknown errors keep their description for diagnostics.
    public static func from(_ error: any Error) -> VoiceDictationError {
        if let own = error as? VoiceDictationError { return own }
        return .failed(String(describing: error))
    }
}

public enum VoiceCaptureState: Sendable, Equatable {
    case idle
    case preparing
    case listening
    case stopping
    case denied
    case failed(VoiceDictationError)

    /// States from which a new dictation may start.
    public var canStart: Bool {
        switch self {
        case .idle, .denied, .failed: true
        case .preparing, .listening, .stopping: false
        }
    }
}

// MARK: - Transcript segments, accumulation, draft merging

public struct VoiceTranscriptSegment: Sendable, Equatable {
    public var text: String
    /// `false`: a volatile guess that the next update replaces. `true`: settled text that is kept.
    public var isFinal: Bool
    public init(text: String, isFinal: Bool) {
        self.text = text
        self.isFinal = isFinal
    }
}

public enum VoiceDraftMerger {
    private static let attachingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "…"]

    /// Appends spoken text to `base` with exactly one separating space. No space is added when `base` already ends in
    /// whitespace or a newline, or when the spoken text starts with closing punctuation.
    public static func join(_ base: String, _ addition: String) -> String {
        let spoken = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !spoken.isEmpty else { return base }
        guard let last = base.last else { return spoken }
        if last.isWhitespace || last.isNewline { return base + spoken }
        if let first = spoken.first, attachingPunctuation.contains(first) { return base + spoken }
        return base + " " + spoken
    }

    /// The text field content while dictating: what the user had typed, then settled speech, then the volatile guess.
    /// With nothing spoken the result is exactly `base`.
    public static func compose(base: String, finalized: String, volatile: String) -> String {
        join(base, join(finalized.trimmingCharacters(in: .whitespacesAndNewlines), volatile))
    }
}

public struct VoiceTranscriptAccumulator: Sendable, Equatable {
    public private(set) var finalized = ""
    public private(set) var volatile = ""

    public init() {}

    /// A volatile segment replaces the previous volatile one; a final segment is appended and clears the volatile one.
    public mutating func apply(_ segment: VoiceTranscriptSegment) {
        if segment.isFinal {
            finalized = VoiceDraftMerger.join(finalized, segment.text)
            volatile = ""
        } else {
            volatile = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    public var text: String { VoiceDraftMerger.join(finalized, volatile) }
    public var isEmpty: Bool { finalized.isEmpty && volatile.isEmpty }

    public func draft(base: String) -> String {
        VoiceDraftMerger.compose(base: base, finalized: finalized, volatile: volatile)
    }
}

// MARK: - Locale and asset decisions (pure)

public enum VoiceLocaleMatch {
    /// Case-insensitive BCP-47 comparison (`de-DE` == `de-de`, `de_DE` == `de-DE`).
    public static func bcp47(_ locale: Locale) -> String {
        locale.identifier(.bcp47).lowercased()
    }

    public static func contains(_ locales: [Locale], _ locale: Locale) -> Bool {
        let wanted = bcp47(locale)
        return locales.contains { bcp47($0) == wanted }
    }
}

/// Mirror of `AssetInventory.Status`, so the decision is testable without the Speech framework.
public enum VoiceAssetStatus: Sendable, Equatable {
    case unsupported, supported, downloading, installed
}

public enum VoiceAssetDecision: Sendable, Equatable {
    case ready
    case install

    /// `installedLocales` wins over `AssetInventory.status`: on macOS 26/27 the inventory can still report
    /// `.supported` while the locale is installed and transcription works. Only a locale that is neither in
    /// `installedLocales` nor reported `.installed` may trigger an installation request.
    public static func decide(isInstalledLocale: Bool, status: () async -> VoiceAssetStatus) async -> VoiceAssetDecision {
        if isInstalledLocale { return .ready }
        return await status() == .installed ? .ready : .install
    }
}

// MARK: - Microphone access

public enum VoiceMicrophoneAccess {
    #if canImport(AVFoundation)
    /// Read-only: never shows the TCC prompt.
    public static func accessStatus() -> IntegrationAccess {
        access(for: AVCaptureDevice.authorizationStatus(for: .audio))
    }

    public static func access(for status: AVAuthorizationStatus) -> IntegrationAccess {
        switch status {
        case .authorized: .granted
        case .notDetermined: .notDetermined
        case .denied, .restricted: .denied
        @unknown default: .denied
        }
    }

    /// Shows the system prompt if access was never decided. Call only after a user gesture.
    public static func requestAccess() async -> Bool {
        await AVCaptureDevice.requestAccess(for: .audio)
    }
    #else
    public static func accessStatus() -> IntegrationAccess { .unavailable("no microphone API") }
    public static func requestAccess() async -> Bool { false }
    #endif
}

// MARK: - Transcriber seam

public protocol VoiceTranscribing: AnyObject, Sendable {
    /// Starts capture and returns the transcript updates. The stream finishes after `stop()` (once the final text
    /// has arrived) or `cancel()`, and throws a `VoiceDictationError` on failure.
    func start(locale: Locale) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error>
    /// Ends input and lets the transcriber settle the remaining text. Idempotent.
    func stop() async
    /// Drops everything immediately. Idempotent.
    func cancel() async
}

/// Scripted transcriber for offline checks and previews.
public actor StubVoiceTranscriber: VoiceTranscribing {
    public enum Failure: Sendable, Equatable {
        case none
        case microphoneDenied
        case assetUnavailable
        case audioUnavailable
    }

    private let supportedLocales: [Locale]
    private let segments: [VoiceTranscriptSegment]
    private let failure: Failure
    private let finishAfterSegments: Bool
    private var continuation: AsyncThrowingStream<VoiceTranscriptSegment, any Error>.Continuation?

    public private(set) var startCount = 0
    public private(set) var stopCount = 0
    public private(set) var cancelCount = 0
    public private(set) var requestedLocales: [String] = []

    public var isRunning: Bool { continuation != nil }

    public struct Snapshot: Sendable, Equatable {
        public var starts: Int, stops: Int, cancels: Int, running: Bool
        public init(starts: Int, stops: Int, cancels: Int, running: Bool) {
            self.starts = starts; self.stops = stops; self.cancels = cancels; self.running = running
        }
    }

    /// One read of all counters, so callers on another actor await once.
    public var snapshot: Snapshot {
        Snapshot(starts: startCount, stops: stopCount, cancels: cancelCount, running: continuation != nil)
    }

    public init(supportedLocales: [Locale] = [Locale(identifier: "de-DE"), Locale(identifier: "en-US")],
                segments: [VoiceTranscriptSegment] = [], failure: Failure = .none, finishAfterSegments: Bool = false) {
        self.supportedLocales = supportedLocales
        self.segments = segments
        self.failure = failure
        self.finishAfterSegments = finishAfterSegments
    }

    public func start(locale: Locale) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        startCount += 1
        requestedLocales.append(VoiceLocaleMatch.bcp47(locale))
        switch failure {
        case .none: break
        case .microphoneDenied: throw VoiceDictationError.microphoneDenied
        case .assetUnavailable: throw VoiceDictationError.assetUnavailable
        case .audioUnavailable: throw VoiceDictationError.audioUnavailable
        }
        guard VoiceLocaleMatch.contains(supportedLocales, locale) else { throw VoiceDictationError.unsupportedLocale }
        guard continuation == nil else { throw VoiceDictationError.failed("already running") }
        let (stream, continuation) = AsyncThrowingStream<VoiceTranscriptSegment, any Error>.makeStream()
        segments.forEach { continuation.yield($0) }
        if finishAfterSegments { continuation.finish() } else { self.continuation = continuation }
        return stream
    }

    public func stop() async {
        stopCount += 1
        continuation?.finish()
        continuation = nil
    }

    public func cancel() async {
        cancelCount += 1
        continuation?.finish()
        continuation = nil
    }
}

// MARK: - Controller

/// Drives one dictation into a text draft. Not observable on its own (no macros); the UI listens via `onUpdate`.
@MainActor
public final class VoiceDictationController {
    public private(set) var state: VoiceCaptureState = .idle
    public private(set) var draft = ""
    public var onUpdate: ((VoiceCaptureState, String) -> Void)?

    private let transcriber: any VoiceTranscribing
    private let microphoneAccess: @Sendable () -> IntegrationAccess
    private let requestMicrophone: @Sendable () async -> Bool
    private var base = ""
    private var accumulator = VoiceTranscriptAccumulator()
    private var consumer: Task<Void, Never>?
    private var session = 0

    public init(transcriber: any VoiceTranscribing,
                microphoneAccess: @escaping @Sendable () -> IntegrationAccess = { VoiceMicrophoneAccess.accessStatus() },
                requestMicrophone: @escaping @Sendable () async -> Bool = { await VoiceMicrophoneAccess.requestAccess() }) {
        self.transcriber = transcriber
        self.microphoneAccess = microphoneAccess
        self.requestMicrophone = requestMicrophone
    }

    /// Starts dictating after `base` (the text already in the field).
    public func start(base: String, locale: Locale) async {
        guard state.canStart else { return }
        session += 1
        let current = session
        self.base = base
        accumulator = VoiceTranscriptAccumulator()
        draft = base
        set(.preparing)

        switch microphoneAccess() {
        case .granted: break
        case .notDetermined:
            let granted = await requestMicrophone()
            guard current == session, state == .preparing else { return }
            guard granted else { set(.denied); return }
        case .denied: set(.denied); return
        case .unavailable: set(.failed(.audioUnavailable)); return
        }

        let stream: AsyncThrowingStream<VoiceTranscriptSegment, any Error>
        do {
            stream = try await transcriber.start(locale: locale)
        } catch {
            guard current == session else { return }
            fail(VoiceDictationError.from(error))
            return
        }
        // Cancelled or stopped while preparing: release whatever the transcriber started.
        guard current == session, state == .preparing else {
            await transcriber.cancel()
            return
        }
        set(.listening)
        consumer = Task { [weak self] in
            do {
                for try await segment in stream {
                    guard let self, self.session == current else { return }
                    self.accumulator.apply(segment)
                    self.draft = self.accumulator.draft(base: self.base)
                    self.notify()
                }
                guard let self, self.session == current, self.state == .listening else { return }
                self.set(.idle)
            } catch {
                guard let self, self.session == current, self.state == .listening || self.state == .stopping else { return }
                await self.transcriber.cancel()
                self.fail(VoiceDictationError.from(error))
            }
        }
    }

    /// Ends input, waits for the settled text and returns the final draft.
    @discardableResult
    public func stop() async -> String {
        switch state {
        case .listening:
            set(.stopping)
            await transcriber.stop()
            await consumer?.value
            consumer = nil
            if state == .stopping {
                accumulator = accumulatorKeepingFinal()
                draft = accumulator.draft(base: base)
                set(.idle)
            }
        case .preparing:
            await cancel()
        case .idle, .stopping, .denied, .failed:
            break
        }
        return draft
    }

    /// Drops the spoken text and restores `base`.
    public func cancel() async {
        guard state == .preparing || state == .listening || state == .stopping else { return }
        session += 1
        set(.stopping)
        await transcriber.cancel()
        consumer?.cancel()
        await consumer?.value
        consumer = nil
        accumulator = VoiceTranscriptAccumulator()
        draft = base
        set(.idle)
    }

    /// After stop, an unsettled volatile tail is kept as spoken text rather than silently dropped.
    private func accumulatorKeepingFinal() -> VoiceTranscriptAccumulator {
        guard !accumulator.volatile.isEmpty else { return accumulator }
        var settled = accumulator
        settled.apply(.init(text: accumulator.volatile, isFinal: true))
        return settled
    }

    private func fail(_ error: VoiceDictationError) {
        set(error == .microphoneDenied ? .denied : .failed(error))
    }

    private func set(_ new: VoiceCaptureState) {
        state = new
        notify()
    }

    private func notify() { onUpdate?(state, draft) }
}

// MARK: - Live on-device path

#if canImport(Speech) && canImport(AVFoundation)

/// On-device dictation with `SpeechAnalyzer` + `DictationTranscriber` fed from `AVAudioEngine`.
/// Needs only microphone access (no `SFSpeechRecognizer` authorization).
public actor AppleDictationTranscriber: VoiceTranscribing {
    private var engine: AVAudioEngine?
    private var analyzer: SpeechAnalyzer?
    private var inputContinuation: AsyncStream<AnalyzerInput>.Continuation?
    private var outputContinuation: AsyncThrowingStream<VoiceTranscriptSegment, any Error>.Continuation?
    private var resultsTask: Task<Void, Never>?
    private var generation = 0
    private var running = false
    private var stopping = false

    public init() {}

    // MARK: Locale and assets

    public static func resolveLocale(_ locale: Locale) async throws -> Locale {
        guard let resolved = await DictationTranscriber.supportedLocale(equivalentTo: locale) else {
            throw VoiceDictationError.unsupportedLocale
        }
        return resolved
    }

    /// Checks `installedLocales` before `AssetInventory.status`, see `VoiceAssetDecision`.
    public static func ensureAssets(for transcriber: DictationTranscriber, locale: Locale) async throws {
        let installed = VoiceLocaleMatch.contains(await DictationTranscriber.installedLocales, locale)
        let decision = await VoiceAssetDecision.decide(isInstalledLocale: installed) {
            await assetStatus(for: transcriber)
        }
        guard decision == .install else { return }
        do {
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
                try await request.downloadAndInstall()
            }
        } catch {
            throw VoiceDictationError.assetUnavailable
        }
        let nowInstalled = VoiceLocaleMatch.contains(await DictationTranscriber.installedLocales, locale)
        if !nowInstalled, await assetStatus(for: transcriber) != .installed {
            throw VoiceDictationError.assetUnavailable
        }
    }

    private static func assetStatus(for transcriber: DictationTranscriber) async -> VoiceAssetStatus {
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .unsupported: .unsupported
        case .supported: .supported
        case .downloading: .downloading
        case .installed: .installed
        @unknown default: .unsupported
        }
    }

    // MARK: Live capture

    public func start(locale: Locale) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        guard !running else { throw VoiceDictationError.failed("already running") }
        if VoiceMicrophoneAccess.accessStatus() == .denied { throw VoiceDictationError.microphoneDenied }
        running = true
        generation += 1
        let current = generation
        do {
            return try await startCapture(locale: locale, generation: current)
        } catch {
            if generation == current { await teardown(cancel: true) }
            throw VoiceDictationError.from(error)
        }
    }

    private func startCapture(locale: Locale, generation current: Int) async throws
        -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        let resolved = try await Self.resolveLocale(locale)
        let transcriber = DictationTranscriber(locale: resolved, preset: .progressiveLongDictation)
        try await Self.ensureAssets(for: transcriber, locale: resolved)
        try checkCurrent(current)
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw VoiceDictationError.audioUnavailable
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
        try checkCurrent(current)

        let (output, outputContinuation) = AsyncThrowingStream<VoiceTranscriptSegment, any Error>.makeStream()
        self.outputContinuation = outputContinuation
        let results = transcriber.results
        resultsTask = Task {
            do {
                for try await result in results {
                    let text = String(result.text.characters)
                    outputContinuation.yield(VoiceTranscriptSegment(text: text, isFinal: result.isFinal))
                }
                outputContinuation.finish()
            } catch is CancellationError {
                outputContinuation.finish()
            } catch {
                outputContinuation.finish(throwing: VoiceDictationError.from(error))
            }
        }

        let (input, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.inputContinuation = inputContinuation
        try await analyzer.start(inputSequence: input)
        try checkCurrent(current)

        let engine = AVAudioEngine()
        self.engine = engine
        try Self.installTap(on: engine, analyzerFormat: analyzerFormat, continuation: inputContinuation)
        engine.prepare()
        do { try engine.start() } catch { throw VoiceDictationError.audioUnavailable }
        return output
    }

    private func checkCurrent(_ current: Int) throws {
        guard current == generation, running else { throw VoiceDictationError.failed("cancelled") }
    }

    /// Nonisolated on purpose: the tap block runs on the audio thread and must not inherit actor isolation.
    private nonisolated static func installTap(on engine: AVAudioEngine, analyzerFormat: AVAudioFormat,
                                               continuation: AsyncStream<AnalyzerInput>.Continuation) throws {
        let node = engine.inputNode
        let inputFormat = node.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat) else {
            throw VoiceDictationError.audioUnavailable
        }
        let feeder = VoiceBufferFeeder(converter: converter, format: analyzerFormat, continuation: continuation)
        node.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            feeder.feed(buffer)
        }
    }

    public func stop() async {
        guard running, !stopping else { return }
        stopping = true
        generation += 1
        stopAudio()
        if let analyzer {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await analyzer.cancelAndFinishNow() }
        }
        await resultsTask?.value
        await teardown(cancel: false)
    }

    public func cancel() async {
        guard running else { return }
        generation += 1
        await teardown(cancel: true)
    }

    /// Idempotent: every end (stop, cancel, error) passes through here.
    private func teardown(cancel: Bool) async {
        stopAudio()
        let analyzer = self.analyzer
        self.analyzer = nil
        if cancel, let analyzer { await analyzer.cancelAndFinishNow() }
        if cancel { resultsTask?.cancel() }
        resultsTask = nil
        outputContinuation?.finish()
        outputContinuation = nil
        stopping = false
        running = false
    }

    private func stopAudio() {
        if let engine {
            engine.inputNode.removeTap(onBus: 0)
            engine.stop()
        }
        engine = nil
        inputContinuation?.finish()
        inputContinuation = nil
    }

    // MARK: File transcription (live proof without microphone TCC)

    /// Transcribes an audio file through the same on-device `DictationTranscriber` path. Returns the settled text.
    public static func transcribeAudioFile(at url: URL, locale: Locale) async throws -> String {
        let resolved = try await resolveLocale(locale)
        let transcriber = DictationTranscriber(locale: resolved, preset: .progressiveLongDictation)
        try await ensureAssets(for: transcriber, locale: resolved)
        let file: AVAudioFile
        do { file = try AVAudioFile(forReading: url) } catch { throw VoiceDictationError.audioUnavailable }
        let results = transcriber.results
        let collector = Task { () throws -> String in
            var accumulator = VoiceTranscriptAccumulator()
            for try await result in results {
                accumulator.apply(.init(text: String(result.text.characters), isFinal: result.isFinal))
            }
            return accumulator.finalized
        }
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        do {
            if let end = try await analyzer.analyzeSequence(from: file) {
                try await analyzer.finalizeAndFinish(through: end)
            } else {
                await analyzer.cancelAndFinishNow()
            }
        } catch {
            await analyzer.cancelAndFinishNow()
            collector.cancel()
            throw VoiceDictationError.from(error)
        }
        do { return try await collector.value } catch { throw VoiceDictationError.from(error) }
    }
}

/// Converts tap buffers to the analyzer format. Used only from the serial audio tap thread.
private final class VoiceBufferFeeder: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation

    init(converter: AVAudioConverter, format: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation) {
        self.converter = converter
        self.format = format
        self.continuation = continuation
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        let ratio = format.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 1
        guard let converted = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: capacity) else { return }
        var delivered = false
        var error: NSError?
        let status = converter.convert(to: converted, error: &error) { _, inputStatus in
            if delivered {
                inputStatus.pointee = .noDataNow
                return nil
            }
            delivered = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, converted.frameLength > 0 else { return }
        continuation.yield(AnalyzerInput(buffer: converted))
    }
}

#endif
