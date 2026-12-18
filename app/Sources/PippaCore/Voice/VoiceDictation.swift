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

// MARK: - Audio level metering (pure)

/// Pure audio level mapping for on-device dictation meters: no audio session, no permissions.
public enum VoiceAudioMeter {
    private static let floorDB: Float = -50
    private static let ceilingDB: Float = -8

    /// Maps linear PCM RMS onto a perceptual `0...1` level (`-50 dB` floor to `-8 dB` ceiling).
    public static func normalizedLevel(rms: Float) -> Float {
        guard rms.isFinite, rms > 0 else { return 0 }
        let db = 20 * log10(rms)
        let normalized = (db - floorDB) / (ceilingDB - floorDB)
        return min(max(normalized, 0), 1)
    }
}

// MARK: - Transcriber seam

public protocol VoiceTranscribing: AnyObject, Sendable {
    /// Starts capture and returns the transcript updates. The stream finishes after `stop()` (once the final text
    /// has arrived) or `cancel()`, and throws a `VoiceDictationError` on failure.
    func start(locale: Locale) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error>
    /// Starts capture with an optional normalized audio-level callback (`0...1`, invoked off the main actor).
    func start(locale: Locale, onLevel: (@Sendable (Float) -> Void)?) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error>
    /// Ends input and lets the transcriber settle the remaining text. Idempotent.
    func stop() async
    /// Drops everything immediately. Idempotent.
    func cancel() async
}

public extension VoiceTranscribing {
    func start(locale: Locale, onLevel: (@Sendable (Float) -> Void)?) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        try await start(locale: locale)
    }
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
    /// Receives normalized live microphone levels (`0...1`) on the main actor while listening.
    public var onLevel: ((Float) -> Void)?

    private let transcriber: any VoiceTranscribing
    private let microphoneAccess: @Sendable () -> IntegrationAccess
    private let requestMicrophone: @Sendable () async -> Bool
    private var base = ""
    private var accumulator = VoiceTranscriptAccumulator()
    private var consumer: Task<Void, Never>?
    private var session = 0
    private var latestStart = 0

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
        latestStart = current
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
        let levelHandler = onLevel == nil ? nil : Self.makeLevelHandler(controller: self, session: current)
        do {
            stream = try await transcriber.start(locale: locale, onLevel: levelHandler)
        } catch {
            guard current == session else { return }
            fail(VoiceDictationError.from(error))
            return
        }
        // Cancelled or stopped while preparing: release whatever the transcriber started if no newer start took over.
        guard current == session, state == .preparing else {
            if latestStart == current { await transcriber.cancel() }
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
                await self.transcriber.cancel()
                guard self.session == current, self.state == .listening else { return }
                self.consumer = nil
                self.set(.idle)
            } catch {
                guard let self, self.session == current, self.state == .listening || self.state == .stopping else { return }
                await self.transcriber.cancel()
                guard self.session == current, self.state == .listening || self.state == .stopping else { return }
                self.consumer = nil
                self.fail(VoiceDictationError.from(error))
            }
        }
    }

    /// Ends input, waits for the settled text and returns the final draft.
    @discardableResult
    public func stop() async -> String {
        switch state {
        case .listening:
            let current = session
            let task = consumer
            set(.stopping)
            await transcriber.stop()
            await task?.value
            guard session == current, state == .stopping else { return draft }
            consumer = nil
            accumulator = accumulatorKeepingFinal()
            draft = accumulator.draft(base: base)
            set(.idle)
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
        let current = session
        let task = consumer
        consumer = nil
        set(.stopping)
        task?.cancel()
        await transcriber.cancel()
        await task?.value
        guard session == current else { return }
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

    /// Built outside `@MainActor` so the returned closure can safely run on the real-time audio tap thread in Swift 6.
    private nonisolated static func makeLevelHandler(controller: VoiceDictationController, session: Int) -> @Sendable (Float) -> Void {
        { [weak controller] level in
            Task { @MainActor [weak controller] in
                guard let controller, controller.session == session, controller.state == .listening else { return }
                controller.onLevel?(level)
            }
        }
    }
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
        try await start(locale: locale, onLevel: nil)
    }

    public func start(locale: Locale, onLevel: (@Sendable (Float) -> Void)?) async throws -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        guard !running else { throw VoiceDictationError.failed("already running") }
        if VoiceMicrophoneAccess.accessStatus() == .denied { throw VoiceDictationError.microphoneDenied }
        running = true
        generation += 1
        let current = generation
        do {
            return try await startCapture(locale: locale, generation: current, onLevel: onLevel)
        } catch {
            if generation == current { await teardown(cancel: true) }
            throw VoiceDictationError.from(error)
        }
    }

    private func startCapture(locale: Locale, generation current: Int,
                              onLevel: (@Sendable (Float) -> Void)?) async throws
        -> AsyncThrowingStream<VoiceTranscriptSegment, any Error> {
        let resolved = try await Self.resolveLocale(locale)
        try checkCurrent(current)
        let transcriber = DictationTranscriber(locale: resolved, preset: .progressiveLongDictation)
        try await Self.ensureAssets(for: transcriber, locale: resolved)
        try checkCurrent(current)
        guard let analyzerFormat = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [transcriber]) else {
            throw VoiceDictationError.audioUnavailable
        }
        try checkCurrent(current)
        let analyzer = SpeechAnalyzer(modules: [transcriber])
        self.analyzer = analyzer
        try await analyzer.prepareToAnalyze(in: analyzerFormat)
        try checkCurrent(current)

        let (output, outputContinuation) = AsyncThrowingStream<VoiceTranscriptSegment, any Error>.makeStream()
        self.outputContinuation = outputContinuation
        let results = transcriber.results
        resultsTask = Task { [weak self] in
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
            await self?.resultsEnded(generation: current)
        }

        let (input, inputContinuation) = AsyncStream<AnalyzerInput>.makeStream()
        self.inputContinuation = inputContinuation
        try await analyzer.start(inputSequence: input)
        try checkCurrent(current)

        let engine = AVAudioEngine()
        self.engine = engine
        try Self.installTap(on: engine, analyzerFormat: analyzerFormat, continuation: inputContinuation, onLevel: onLevel)
        engine.prepare()
        do { try engine.start() } catch { throw VoiceDictationError.audioUnavailable }
        return output
    }

    private func resultsEnded(generation current: Int) async {
        guard generation == current, running, !stopping else { return }
        let analyzer = self.analyzer
        await teardown(cancel: false)
        if let analyzer { await analyzer.cancelAndFinishNow() }
    }

    private func checkCurrent(_ current: Int) throws {
        guard current == generation, running else { throw VoiceDictationError.failed("cancelled") }
    }

    /// Nonisolated on purpose: the tap block runs on the audio thread and must not inherit actor isolation.
    private nonisolated static func installTap(on engine: AVAudioEngine, analyzerFormat: AVAudioFormat,
                                               continuation: AsyncStream<AnalyzerInput>.Continuation,
                                               onLevel: (@Sendable (Float) -> Void)?) throws {
        let node = engine.inputNode
        let inputFormat = node.outputFormat(forBus: 0)
        guard inputFormat.sampleRate > 0, inputFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inputFormat, to: analyzerFormat) else {
            throw VoiceDictationError.audioUnavailable
        }
        let feeder = VoiceBufferFeeder(converter: converter, format: analyzerFormat, continuation: continuation, onLevel: onLevel)
        node.installTap(onBus: 0, bufferSize: 4096, format: inputFormat) { buffer, _ in
            feeder.feed(buffer)
        }
    }

    public func stop() async {
        guard running, !stopping else { return }
        stopping = true
        let current = generation
        let analyzer = self.analyzer
        let task = self.resultsTask
        stopAudio()
        if let analyzer {
            do { try await analyzer.finalizeAndFinishThroughEndOfInput() } catch { await analyzer.cancelAndFinishNow() }
        }
        await task?.value
        guard generation == current else { return }
        await teardown(cancel: false)
    }

    public func cancel() async {
        guard running else { return }
        generation += 1
        await teardown(cancel: true)
    }

    /// Idempotent and re-entrancy-safe: detaches all actor state synchronously before awaiting analyzer cancellation.
    private func teardown(cancel: Bool) async {
        stopAudio()
        let analyzer = self.analyzer
        let task = self.resultsTask
        let output = self.outputContinuation
        self.analyzer = nil
        self.resultsTask = nil
        self.outputContinuation = nil
        stopping = false
        running = false
        if cancel { task?.cancel() }
        output?.finish()
        if cancel, let analyzer { await analyzer.cancelAndFinishNow() }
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
}

/// Converts tap buffers to the analyzer format. Used only from the serial audio tap thread.
private final class VoiceBufferFeeder: @unchecked Sendable {
    private let converter: AVAudioConverter
    private let format: AVAudioFormat
    private let continuation: AsyncStream<AnalyzerInput>.Continuation
    private let onLevel: (@Sendable (Float) -> Void)?
    private var lastLevelTime: CFAbsoluteTime = 0

    init(converter: AVAudioConverter, format: AVAudioFormat, continuation: AsyncStream<AnalyzerInput>.Continuation,
         onLevel: (@Sendable (Float) -> Void)?) {
        self.converter = converter
        self.format = format
        self.continuation = continuation
        self.onLevel = onLevel
    }

    func feed(_ buffer: AVAudioPCMBuffer) {
        guard buffer.frameLength > 0, buffer.format.sampleRate > 0 else { return }
        if let onLevel {
            let now = CFAbsoluteTimeGetCurrent()
            if now - lastLevelTime >= 0.042 {
                lastLevelTime = now
                onLevel(VoiceAudioMeter.normalizedLevel(rms: Self.channelZeroRMS(buffer)))
            }
        }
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

    private static func channelZeroRMS(_ buffer: AVAudioPCMBuffer) -> Float {
        let frameCount = Int(buffer.frameLength)
        guard frameCount > 0 else { return 0 }
        let strideStep = buffer.format.isInterleaved ? max(1, Int(buffer.format.channelCount)) : 1
        let sampleStep = 4 * strideStep
        let limit = frameCount * strideStep
        if let channel = buffer.floatChannelData?[0] {
            var sum: Float = 0
            var count = 0
            var index = 0
            while index < limit {
                let sample = channel[index]
                sum += sample * sample
                count += 1
                index += sampleStep
            }
            return count > 0 ? sqrt(sum / Float(count)) : 0
        }
        if let channel = buffer.int16ChannelData?[0] {
            var sum: Float = 0
            var count = 0
            var index = 0
            let scale: Float = 1 / Float(Int16.max)
            while index < limit {
                let sample = Float(channel[index]) * scale
                sum += sample * sample
                count += 1
                index += sampleStep
            }
            return count > 0 ? sqrt(sum / Float(count)) : 0
        }
        return 0
    }
}

#endif
