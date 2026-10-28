#if os(macOS)
@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech

// Session 6 · Better hearing, still on this Mac only (Ruling 58's on-device rule holds:
// audio never leaves the Mac, there is no server fallback, and nothing is downloaded).
//
// - The best recognizer this Mac already has: SpeechAnalyzer's SpeechTranscriber (macOS 26+)
//   when its model for the owner's language is installed, else Apple's on-device dictation
//   (SFSpeechRecognizer with the dictation task hint). An analyzer that fails once is not used
//   again by that recognizer.
// - The app's own words (Deep Think, Plan mode, Touch ID, …) as contextual strings.
// - Voice processing on the microphone (noise suppression, automatic gain) when the input
//   allows it, ducking other audio as little as macOS allows; any failure falls back to the
//   plain microphone, and so does a voice-processed input that only ever hears digital silence.
// - A device change mid-utterance (AirPods connecting, a mic unplugged) moves capture to the
//   new input instead of ending the utterance: every buffer is converted to one fixed format,
//   so the recognizer never sees the switch.
//
// `PushToTalk`'s rules (hold to talk, the safety poll, the timeouts, a partial never promoted
// to a final) are unchanged: this is only what sits behind its `SpeechRecognizing` seam.

// MARK: - Vocabulary

/// Words the recognizer should expect. They go only to the on-device recognizer.
enum SpeechVocabulary {
    static let product: [String] = [
        "AI Agent", "Deep Think", "Plan mode", "Teacher mode", "Direct mode", "Touch ID", "Gemini",
        "Run Board", "Mission Control", "Inbox", "Skills", "Always Allow", "Without Asking",
        "Read Only", "Read and Change", "Full Access", "workspace", "Finder", "Terminal",
    ]
    /// Apple suggests at most 100 phrases.
    static let maxEntries = 100
    static let maxLength = 64

    /// The product words, then `extra`, trimmed, one line each, de-duplicated ignoring case.
    static func merged(_ extra: [String]) -> [String] {
        var seen = Set<String>()
        var words: [String] = []
        for word in product + extra {
            let trimmed = word.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, trimmed.count <= maxLength,
                  !trimmed.contains(where: \.isNewline),
                  seen.insert(trimmed.lowercased()).inserted else { continue }
            words.append(trimmed)
            if words.count == maxEntries { break }
        }
        return words
    }
}

// MARK: - Audio

/// Converts microphone buffers (any rate, any channel count) to one fixed format. Used only on
/// the tap's thread, one buffer at a time.
final class SpeechAudioConverter: @unchecked Sendable {
    let target: AVAudioFormat
    private let converter: AVAudioConverter

    init?(from source: AVAudioFormat, to target: AVAudioFormat) {
        guard AudioTapInstaller.isUsable(sampleRate: source.sampleRate, channelCount: source.channelCount),
              let converter = AVAudioConverter(from: source, to: target) else { return nil }
        converter.downmix = true
        self.converter = converter
        self.target = target
    }

    func convert(_ buffer: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard buffer.frameLength > 0 else { return nil }
        let ratio = target.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount((Double(buffer.frameLength) * ratio).rounded(.up)) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: target, frameCapacity: capacity) else { return nil }
        let supplied = SuppliedOnce()
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, inputStatus in
            if supplied.done {
                inputStatus.pointee = .noDataNow  // keeps the resampler's state for the next buffer
                return nil
            }
            supplied.done = true
            inputStatus.pointee = .haveData
            return buffer
        }
        guard status != .error, output.frameLength > 0 else { return nil }
        return output
    }

    private final class SuppliedOnce: @unchecked Sendable { var done = false }
}

/// Watches the first audio of a voice-processed input: if it is exact digital zero for
/// `window` seconds, voice processing isn't working on this device (a real microphone always
/// has a noise floor). Used only on the tap's thread.
final class SilenceProbe: @unchecked Sendable {
    private let framesNeeded: Double
    private var frames: Double = 0
    private var heardSomething = false
    private var reported = false
    private let onSilent: @Sendable () -> Void

    init(sampleRate: Double, window: Double = 1.5, onSilent: @escaping @Sendable () -> Void) {
        framesNeeded = sampleRate * window
        self.onSilent = onSilent
    }

    func observe(_ buffer: AVAudioPCMBuffer) {
        guard !heardSomething, !reported else { return }
        if Self.hasSignal(buffer) {
            heardSomething = true
            return
        }
        frames += Double(buffer.frameLength)
        if frames >= framesNeeded {
            reported = true
            onSilent()
        }
    }

    static func hasSignal(_ buffer: AVAudioPCMBuffer) -> Bool {
        let count = Int(buffer.frameLength)
        if let channels = buffer.floatChannelData {
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for index in 0..<count where samples[index] != 0 { return true }
            }
            return false
        }
        if let channels = buffer.int16ChannelData {
            for channel in 0..<Int(buffer.format.channelCount) {
                let samples = channels[channel]
                for index in 0..<count where samples[index] != 0 { return true }
            }
            return false
        }
        return true  // a format we can't read: never second-guess it
    }
}

/// The microphone for one utterance. Buffers arrive converted to `target` on the tap's thread.
@MainActor
final class SpeechAudioCapture {
    /// Device changes followed in one utterance before giving up (a flapping route).
    static let maxRestarts = 3

    private let target: AVAudioFormat
    private let sink: @Sendable (AVAudioPCMBuffer) -> Void
    private let onLost: @MainActor (String) -> Void
    private let wantsVoiceProcessing: Bool
    private var engine: AVAudioEngine?
    private var configObserver: NSObjectProtocol?
    /// Bumped on every start and stop, so a late notification or probe from an old engine is ignored.
    private var generation = 0
    private(set) var restarts = 0
    private(set) var usesVoiceProcessing = false

    init(target: AVAudioFormat, voiceProcessing: Bool = true,
         sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void,
         onLost: @escaping @MainActor (String) -> Void) {
        self.target = target
        self.wantsVoiceProcessing = voiceProcessing
        self.sink = sink
        self.onLost = onLost
    }

    func start() throws {
        try startEngine(voiceProcessing: wantsVoiceProcessing)
    }

    /// Stops capturing at once (the mic is off when this returns).
    func stop() {
        generation += 1
        teardown()
    }

    private func startEngine(voiceProcessing: Bool) throws {
        generation += 1
        let current = generation
        let engine = AVAudioEngine()
        let input = engine.inputNode
        var processed = voiceProcessing && Self.enableVoiceProcessing(on: input)
        var format = input.outputFormat(forBus: 0)
        var converter = SpeechAudioConverter(from: format, to: target)
        if processed, converter == nil {
            // A voice-processed format we can't convert: use the plain microphone.
            try? input.setVoiceProcessingEnabled(false)
            processed = false
            format = input.outputFormat(forBus: 0)
            converter = SpeechAudioConverter(from: format, to: target)
        }
        guard let converter else { throw Self.error("No microphone available") }
        let probe = processed ? SilenceProbe(sampleRate: target.sampleRate, onSilent: Self.hop { [weak self] in
            self?.voiceProcessingIsSilent(generation: current)
        }) : nil
        try AudioTapInstaller.install(on: input, bufferSize: 1024, format: format,
                                      sink: Self.convertingSink(converter, probe: probe, into: sink))
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            if processed { return try startEngine(voiceProcessing: false) }
            throw Self.error("the microphone couldn't start (\(error.localizedDescription))")
        }
        self.engine = engine
        usesVoiceProcessing = processed
        configObserver = Self.observeConfigurationChange(of: engine, Self.hop { [weak self] in
            self?.configurationChanged(generation: current)
        })
    }

    /// The input changed under us (the engine has stopped): capture again from the new input.
    private func configurationChanged(generation current: Int) {
        guard current == generation, engine != nil else { return }
        restart(reason: "audio device changed")
    }

    private func voiceProcessingIsSilent(generation current: Int) {
        guard current == generation, engine != nil else { return }
        restart(reason: "voice processing heard nothing")
    }

    private func restart(reason: String) {
        teardown()
        restarts += 1
        guard restarts <= Self.maxRestarts else { return onLost(reason) }
        // After a change, the plain microphone: voice processing may be what changed the route.
        do { try startEngine(voiceProcessing: false) } catch { onLost(reason) }
    }

    private func teardown() {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
        guard let engine else { return }
        if engine.isRunning { engine.stop() }
        engine.inputNode.removeTap(onBus: 0)
        self.engine = nil
    }

    private static func enableVoiceProcessing(on input: AVAudioInputNode) -> Bool {
        do {
            try input.setVoiceProcessingEnabled(true)
        } catch {
            return false
        }
        input.voiceProcessingOtherAudioDuckingConfiguration =
            AVAudioVoiceProcessingOtherAudioDuckingConfiguration(enableAdvancedDucking: false, duckingLevel: .min)
        input.isVoiceProcessingAGCEnabled = true
        return input.isVoiceProcessingEnabled
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "PushToTalk", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// A main-actor action wrapped as a `@Sendable` call from any thread (fix C1).
    nonisolated static func hop(_ action: @escaping @MainActor () -> Void) -> @Sendable () -> Void {
        { @Sendable in Task { @MainActor in action() } }
    }

    /// The tap's sink: convert, check for dead silence, hand on. Built nonisolated (fix C1).
    nonisolated static func convertingSink(
        _ converter: SpeechAudioConverter, probe: SilenceProbe?,
        into sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { @Sendable buffer in
            guard let converted = converter.convert(buffer) else { return }
            probe?.observe(converted)
            sink(converted)
        }
    }

    nonisolated static func observeConfigurationChange(
        of engine: AVAudioEngine, _ changed: @escaping @Sendable () -> Void
    ) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { @Sendable _ in changed() }
    }
}

// MARK: - Transcript (SpeechTranscriber)

/// One utterance's words from SpeechTranscriber: the finalized stretches in order, then the
/// current guess for the rest.
struct SpeechTranscript: Equatable {
    private(set) var finalized = ""
    private(set) var volatile = ""

    var text: String { Self.join(finalized, volatile) }

    mutating func update(_ words: String, isFinal: Bool) {
        if isFinal {
            finalized = Self.join(finalized, words)
            volatile = ""
        } else {
            volatile = words
        }
    }

    private static func join(_ first: String, _ second: String) -> String {
        [first, second]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

// MARK: - SpeechAnalyzer (macOS 26+)

@available(macOS 26, *)
@MainActor
final class AnalyzerSpeechRecognizer: SpeechRecognizing {
    /// This Mac can transcribe `locale` with an installed model, in `format`.
    struct Ready: @unchecked Sendable {
        let locale: Locale
        let format: AVAudioFormat
    }

    private let ready: Ready
    private let vocabulary: @MainActor () -> [String]
    /// Bumped per utterance and on cancel, so nothing from an old utterance is delivered.
    private var utterance = 0
    private var capture: SpeechAudioCapture?
    private var input: AsyncStream<AnalyzerInput>.Continuation?
    private var analyzer: SpeechAnalyzer?
    private var driver: Task<Void, Never>?
    private var reader: Task<Void, Never>?

    init(ready: Ready, vocabulary: @escaping @MainActor () -> [String] = { [] }) {
        self.ready = ready
        self.vocabulary = vocabulary
    }

    var isAvailable: Bool { true }
    var supportsOnDeviceRecognition: Bool { true }

    /// The installed model for `locale`, or nil (nothing is downloaded).
    nonisolated static func readiness(for locale: Locale) async -> Ready? {
        guard SpeechTranscriber.isAvailable,
              let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return nil }
        let probe = makeTranscriber(supported)
        guard await AssetInventory.status(forModules: [probe]) == .installed,
              let format = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [probe])
        else { return nil }
        return Ready(locale: supported, format: format)
    }

    nonisolated static func makeTranscriber(_ locale: Locale) -> SpeechTranscriber {
        SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [.volatileResults],
                          attributeOptions: [])
    }

    func start(
        onResult: @escaping @MainActor (String, Bool) -> Void,
        onError: @escaping @MainActor (String) -> Void,
        onInterrupted: @escaping @MainActor (String) -> Void
    ) throws {
        cancel()
        utterance += 1
        let current = utterance
        let transcriber = Self.makeTranscriber(ready.locale)
        let analyzer = SpeechAnalyzer(modules: [transcriber],
                                      options: .init(priority: .userInitiated, modelRetention: .lingering))
        let (stream, continuation) = AsyncStream.makeStream(of: AnalyzerInput.self)
        let capture = SpeechAudioCapture(
            target: ready.format, sink: Self.inputSink(continuation),
            onLost: { [weak self] reason in
                guard self?.utterance == current else { return }
                onInterrupted(reason)
            })
        try capture.start()
        self.capture = capture
        self.input = continuation
        self.analyzer = analyzer

        let context = AnalysisContext()
        context.contextualStrings[.general] = SpeechVocabulary.merged(vocabulary())
        reader = Task { @MainActor [weak self] in
            var transcript = SpeechTranscript()
            do {
                for try await result in transcriber.results {
                    guard self?.utterance == current else { return }
                    transcript.update(String(result.text.characters), isFinal: result.isFinal)
                    onResult(transcript.text, false)
                }
                guard self?.utterance == current else { return }
                onResult(transcript.text, true)  // the analyzer finished: these are the final words
            } catch {
                guard self?.utterance == current else { return }
                onError(error.localizedDescription)
            }
        }
        driver = Task { @MainActor [weak self] in
            do {
                try await analyzer.setContext(context)
                _ = try await analyzer.analyzeSequence(stream)  // until `finish()` ends the input
                try await analyzer.finalizeAndFinishThroughEndOfInput()
            } catch {
                guard self?.utterance == current, !Task.isCancelled else { return }
                onError(error.localizedDescription)
            }
        }
    }

    /// The mic stops now; the analyzer finalizes what it heard and the final words follow.
    func finish() {
        capture?.stop()
        capture = nil
        input?.finish()
        input = nil
    }

    func cancel() {
        utterance += 1
        capture?.stop()
        capture = nil
        input?.finish()
        input = nil
        driver?.cancel()
        reader?.cancel()
        driver = nil
        reader = nil
        if let analyzer {
            Task { await analyzer.cancelAndFinishNow() }
        }
        analyzer = nil
    }

    nonisolated static func inputSink(
        _ continuation: AsyncStream<AnalyzerInput>.Continuation
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        { @Sendable buffer in continuation.yield(AnalyzerInput(buffer: buffer)) }
    }
}

/// Whether SpeechAnalyzer can be used, checked once per process in the background (an asset
/// status query; nothing is downloaded). Until the answer is in, dictation is used.
@MainActor
enum SpeechAnalyzerReadiness {
    private static var checking: Task<Void, Never>?
    /// `AnalyzerSpeechRecognizer.Ready` once known (typed `Any` for macOS 14 builds).
    private(set) static var ready: Any?

    static func prepare(locale: Locale = .current) {
        guard checking == nil else { return }
        guard #available(macOS 26, *) else { return }
        checking = Task { @MainActor in
            SpeechAnalyzerReadiness.ready = await AnalyzerSpeechRecognizer.readiness(for: locale)
        }
    }

    static func makeAnalyzer(vocabulary: @escaping @MainActor () -> [String]) -> (any SpeechRecognizing)? {
        guard #available(macOS 26, *), let ready = ready as? AnalyzerSpeechRecognizer.Ready else { return nil }
        return AnalyzerSpeechRecognizer(ready: ready, vocabulary: vocabulary)
    }
}

// MARK: - The recognizer PushToTalk uses

/// SpeechAnalyzer when its model is installed, else on-device dictation. An analyzer that
/// can't start, or fails mid-utterance, is not tried again by this recognizer.
@MainActor
final class OnDeviceSpeechRecognizer: SpeechRecognizing {
    private let fallback: any SpeechRecognizing
    private let analyzer: @MainActor () -> (any SpeechRecognizing)?
    private var active: (any SpeechRecognizing)?
    private(set) var analyzerFailed = false
    /// The current (or last) utterance went to SpeechAnalyzer.
    private(set) var usesAnalyzer = false

    init(locale: Locale = .current, vocabulary: @escaping @MainActor () -> [String] = { [] }) {
        SpeechAnalyzerReadiness.prepare(locale: locale)
        fallback = AppleSpeechRecognizer(locale: locale, vocabulary: vocabulary)
        analyzer = { SpeechAnalyzerReadiness.makeAnalyzer(vocabulary: vocabulary) }
    }

    /// Tests: explicit recognizers.
    init(fallback: any SpeechRecognizing, analyzer: @escaping @MainActor () -> (any SpeechRecognizing)?) {
        self.fallback = fallback
        self.analyzer = analyzer
    }

    private func usableAnalyzer() -> (any SpeechRecognizing)? {
        analyzerFailed ? nil : analyzer()
    }

    var isAvailable: Bool { usableAnalyzer() != nil || fallback.isAvailable }
    var supportsOnDeviceRecognition: Bool {
        usableAnalyzer() != nil || fallback.supportsOnDeviceRecognition
    }

    func start(
        onResult: @escaping @MainActor (String, Bool) -> Void,
        onError: @escaping @MainActor (String) -> Void,
        onInterrupted: @escaping @MainActor (String) -> Void
    ) throws {
        cancel()
        if let analyzer = usableAnalyzer() {
            do {
                try analyzer.start(onResult: onResult, onError: { [weak self] message in
                    self?.analyzerFailed = true  // the next utterance uses dictation
                    onError(message)
                }, onInterrupted: onInterrupted)
                active = analyzer
                usesAnalyzer = true
                return
            } catch {
                analyzerFailed = true
            }
        }
        try fallback.start(onResult: onResult, onError: onError, onInterrupted: onInterrupted)
        active = fallback
        usesAnalyzer = false
    }

    func finish() { active?.finish() }

    func cancel() {
        active?.cancel()
        active = nil
    }
}
#endif
