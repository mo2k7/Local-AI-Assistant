#if os(macOS)
@preconcurrency import AVFoundation
import Foundation
@preconcurrency import Speech
import Testing
@testable import AIAgentApp

// Session 6 · Better hearing behind PushToTalk's seam. Fakes and offline buffers only: no test
// touches the microphone, asks for permission or downloads a model (Ruling 46).

@MainActor
private final class Recorder: SpeechRecognizing {
    let name: String
    var isAvailable = true
    var supportsOnDeviceRecognition = true
    var startError: Error?
    private(set) var calls: [String] = []
    private var onError: (@MainActor (String) -> Void)?
    private var onResult: (@MainActor (String, Bool) -> Void)?

    init(_ name: String) { self.name = name }

    func start(onResult: @escaping @MainActor (String, Bool) -> Void,
               onError: @escaping @MainActor (String) -> Void,
               onInterrupted: @escaping @MainActor (String) -> Void) throws {
        calls.append("start")
        if let startError { throw startError }
        self.onError = onError
        self.onResult = onResult
    }
    func finish() { calls.append("finish") }
    func cancel() { calls.append("cancel") }
    func fail(_ message: String) { onError?(message) }
    func emit(_ text: String, final: Bool) { onResult?(text, final) }
}

private struct Boom: Error {}

/// Test state the recognizer's callbacks change (they are Sendable).
private final class Box<Value>: @unchecked Sendable {
    var value: Value
    init(_ value: Value) { self.value = value }
}

@MainActor
private func start(_ recognizer: OnDeviceSpeechRecognizer, errors: @escaping @MainActor (String) -> Void = { _ in }) throws {
    try recognizer.start(onResult: { _, _ in }, onError: errors, onInterrupted: { _ in })
}

private func floatBuffer(rate: Double, channels: AVAudioChannelCount, frames: AVAudioFrameCount,
                         sample: (Int) -> Float) throws -> AVAudioPCMBuffer {
    let format = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate,
                                            channels: channels, interleaved: false))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
    buffer.frameLength = frames
    for channel in 0..<Int(channels) {
        for index in 0..<Int(frames) { buffer.floatChannelData![channel][index] = sample(index) }
    }
    return buffer
}

// MARK: - The request (dictation, on-device, the app's words)

@MainActor @Test func theDictationRequestStaysOnDeviceWithPunctuationAndTheAppsWords() throws {
    let request = AppleSpeechRecognizer.makeRequest()
    #expect(request.requiresOnDeviceRecognition, "audio never leaves this Mac")
    #expect(request.shouldReportPartialResults && request.addsPunctuation)
    #expect(request.taskHint == .dictation)
    #expect(request.contextualStrings == SpeechVocabulary.product)

    let custom = AppleSpeechRecognizer.makeRequest(contextualStrings: ["Quarterly report"])
    #expect(custom.contextualStrings == ["Quarterly report"] && custom.requiresOnDeviceRecognition)

    let format = try #require(AppleSpeechRecognizer.audioFormat(for: request))
    #expect(format.sampleRate > 0 && format.channelCount >= 1)
}

@Test func theVocabularyIsTheAppsWordsThenTheCallersCappedAndDeduplicated() {
    let words = SpeechVocabulary.merged(["  deep think ", "Budget 2027", "", "two\nlines",
                                         String(repeating: "x", count: 65), "budget 2027"])
    #expect(Array(words.prefix(SpeechVocabulary.product.count)) == SpeechVocabulary.product)
    #expect(words.dropFirst(SpeechVocabulary.product.count) == ["Budget 2027"],
            "a product word in other case, blanks, newlines, overlong and repeats are dropped")
    let many = SpeechVocabulary.merged((0..<300).map { "Folder \($0)" })
    #expect(many.count == SpeechVocabulary.maxEntries)
}

// MARK: - Audio: one format whatever the microphone

@Test func everyMicrophoneFormatBecomesTheRecognizersFormat() throws {
    let target = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                            channels: 1, interleaved: false))
    // A 48 kHz stereo mic, then (after a switch) a 24 kHz mono headset: both come out 16 kHz mono.
    for (rate, channels) in [(48_000.0, AVAudioChannelCount(2)), (24_000.0, AVAudioChannelCount(1))] {
        let source = try floatBuffer(rate: rate, channels: channels, frames: 4_800) { index in
            Float(sin(Double(index) * 2 * .pi * 440 / rate)) * 0.5
        }
        let converter = try #require(SpeechAudioConverter(from: source.format, to: target))
        var frames: AVAudioFrameCount = 0
        var heard = false
        for _ in 0..<10 {
            if let out = converter.convert(source) {
                #expect(out.format == target)
                frames += out.frameLength
                heard = heard || SilenceProbe.hasSignal(out)
            }
        }
        let expected = Double(4_800 * 10) * 16_000 / rate
        #expect(abs(Double(frames) - expected) < 0.05 * expected, "\(rate) Hz: \(frames) of ~\(expected)")
        #expect(heard, "the voice survives the conversion")
    }
}

@Test func theConvertingSinkHandsOnConvertedAudioAndWatchesForDeadSilence() async throws {
    let target = try #require(AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                            channels: 1, interleaved: false))
    final class Log: @unchecked Sendable {
        let lock = NSLock()
        var frames: AVAudioFrameCount = 0
        var silent = 0
        func add(_ count: AVAudioFrameCount) { lock.withLock { frames += count } }
        func flagSilent() { lock.withLock { silent += 1 } }
    }
    let log = Log()
    let zeros = try floatBuffer(rate: 48_000, channels: 1, frames: 4_800) { _ in 0 }
    let converter = try #require(SpeechAudioConverter(from: zeros.format, to: target))
    let probe = SilenceProbe(sampleRate: 16_000, window: 1.5) { log.flagSilent() }
    let sink = SpeechAudioCapture.convertingSink(converter, probe: probe) { log.add($0.frameLength) }
    for _ in 0..<20 { sink(zeros) }  // 2 s of exact digital zero
    #expect(log.lock.withLock { log.frames } > 0, "silence is still passed on")
    #expect(log.lock.withLock { log.silent } == 1, "reported once, after 1.5 s")
}

@Test func theSilenceProbeIgnoresARealMicrophone() throws {
    let silent = Box(0)
    let probe = SilenceProbe(sampleRate: 16_000, window: 0.5) { silent.value += 1 }
    let hum = try floatBuffer(rate: 16_000, channels: 1, frames: 1_600) { $0 == 800 ? 0.0001 : 0 }
    let zeros = try floatBuffer(rate: 16_000, channels: 1, frames: 1_600) { _ in 0 }
    probe.observe(hum)  // a noise floor: voice processing works
    for _ in 0..<20 { probe.observe(zeros) }
    #expect(silent.value == 0)

    let int16 = try #require(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000,
                                           channels: 1, interleaved: false))
    let quiet = try #require(AVAudioPCMBuffer(pcmFormat: int16, frameCapacity: 16))
    quiet.frameLength = 16
    for index in 0..<16 { quiet.int16ChannelData![0][index] = 0 }
    #expect(!SilenceProbe.hasSignal(quiet))
    quiet.int16ChannelData![0][3] = 1
    #expect(SilenceProbe.hasSignal(quiet))
}

// MARK: - SpeechTranscriber's words

@Test func theTranscriptIsTheFinalizedWordsThenTheCurrentGuess() {
    var transcript = SpeechTranscript()
    transcript.update("Book a", isFinal: false)
    #expect(transcript.text == "Book a")
    transcript.update("Book a table", isFinal: true)
    #expect(transcript.text == "Book a table")
    transcript.update(" for tw", isFinal: false)
    #expect(transcript.text == "Book a table for tw")
    transcript.update("for two.", isFinal: true)
    transcript.update("", isFinal: false)
    #expect(transcript.text == "Book a table for two.")
}

// MARK: - Which recognizer

@MainActor @Test func theAnalyzerIsUsedWhenReadyAndDictationOtherwise() throws {
    let dictation = Recorder("dictation")
    let analyzer = Recorder("analyzer")
    let ready = Box(false)
    let recognizer = OnDeviceSpeechRecognizer(fallback: dictation, analyzer: { ready.value ? analyzer : nil })

    try start(recognizer)
    #expect(!recognizer.usesAnalyzer && dictation.calls == ["start"], "not ready yet: dictation")
    recognizer.finish()
    #expect(dictation.calls == ["start", "finish"])

    ready.value = true
    try start(recognizer)
    #expect(recognizer.usesAnalyzer && analyzer.calls == ["start"])
    recognizer.finish()
    recognizer.cancel()
    #expect(analyzer.calls == ["start", "finish", "cancel"])
    #expect(dictation.calls == ["start", "finish", "cancel"], "a new start first cancels the old one")

    dictation.supportsOnDeviceRecognition = false
    #expect(recognizer.supportsOnDeviceRecognition, "the analyzer alone is enough")
    ready.value = false
    #expect(!recognizer.supportsOnDeviceRecognition)
}

@MainActor @Test func anAnalyzerThatFailsIsNotTriedAgain() throws {
    let dictation = Recorder("dictation")
    let analyzer = Recorder("analyzer")
    analyzer.startError = Boom()
    let recognizer = OnDeviceSpeechRecognizer(fallback: dictation, analyzer: { analyzer })
    try start(recognizer)
    #expect(!recognizer.usesAnalyzer && recognizer.analyzerFailed && dictation.calls == ["start"],
            "it couldn't start: the same utterance uses dictation")

    let flaky = Recorder("flaky")
    let second = OnDeviceSpeechRecognizer(fallback: Recorder("dictation"), analyzer: { flaky })
    let errors = Box<[String]>([])
    try start(second) { errors.value.append($0) }
    flaky.fail("model went away")
    #expect(errors.value == ["model went away"], "the error still reaches PushToTalk (nothing sent)")
    try start(second)
    #expect(!second.usesAnalyzer && flaky.calls.filter { $0 == "start" }.count == 1)
}

// MARK: - PushToTalk: drops are reported, the composer's longer final wait

@MainActor @Test func pushToTalkReportsADropButNeverACancel() {
    let now = Box<TimeInterval>(100)
    let held = Box(true)
    let drops = Box(0)
    let recognizer = Recorder("r")
    let ptt = PushToTalk(onPartial: { _ in }, onFinal: { _ in }, onDropped: { drops.value += 1 },
                         recognizer: recognizer, authorization: Granted(), microphone: Granted(),
                         now: { now.value }, isHeld: { _ in held.value }, isSuspended: { false },
                         pollInterval: nil, releaseTail: nil, finalTimeout: 6)
    ptt.begin(source: .button)
    ptt.cancel()  // the owner's Esc: no drop
    #expect(drops.value == 0)

    ptt.begin(source: .button)
    ptt.end()
    held.value = false
    now.value += 4
    ptt.tick()
    let waiting = ptt.isListening
    #expect(drops.value == 0 && waiting, "4 s: still waiting for the final words")
    now.value += 2.5
    ptt.tick()
    let stopped = !ptt.isListening
    #expect(drops.value == 1 && stopped, "past the 6 s final timeout")

    held.value = true
    ptt.begin(source: .key)
    recognizer.fail("no speech")
    #expect(drops.value == 2, "an error drops the utterance")

    ptt.begin(source: .key)
    recognizer.emit("  ", final: true)
    #expect(drops.value == 3, "empty final words are a drop too (computer use sends nothing)")
}

@MainActor
private final class Granted: SpeechAuthorizing, MicrophoneAuthorizing {
    var status: SpeechAuthorization { .authorized }
    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void) { completion(.authorized) }
}
#endif
