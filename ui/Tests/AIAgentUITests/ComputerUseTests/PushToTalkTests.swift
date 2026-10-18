#if os(macOS)
import AppKit
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Push-to-talk (Task 13a). Fake recognizer and authorization only: no test
// touches the microphone, asks for permission, or shows any window.

@MainActor
private final class FakeRecognizer: SpeechRecognizing {
    var isAvailable = true
    var supportsOnDeviceRecognition = true
    var startError: Error?
    private(set) var starts = 0
    private(set) var finishes = 0
    private(set) var cancels = 0
    private var onResult: (@MainActor (String, Bool) -> Void)?
    private var onError: (@MainActor (String) -> Void)?

    func start(onResult: @escaping @MainActor (String, Bool) -> Void,
               onError: @escaping @MainActor (String) -> Void) throws {
        if let startError { throw startError }
        starts += 1
        self.onResult = onResult
        self.onError = onError
    }
    func finish() { finishes += 1 }
    func cancel() { cancels += 1 }

    func emit(_ text: String, final: Bool = false) { onResult?(text, final) }
    func fail(_ message: String) { onError?(message) }
}

@MainActor
private final class FakeAuthorization: SpeechAuthorizing {
    var status: SpeechAuthorization
    private(set) var requests = 0
    var pending: (@MainActor (SpeechAuthorization) -> Void)?
    init(_ status: SpeechAuthorization) { self.status = status }
    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void) {
        requests += 1
        pending = completion
    }
}

@MainActor
private final class Transcript {
    var partials: [String] = []
    var finals: [String] = []
    var unavailable: [String] = []
}

@MainActor
private func makePTT(
    auth: SpeechAuthorization = .authorized
) -> (PushToTalk, FakeRecognizer, FakeAuthorization, Transcript) {
    let recognizer = FakeRecognizer()
    let authorization = FakeAuthorization(auth)
    let transcript = Transcript()
    let ptt = PushToTalk(
        onPartial: { transcript.partials.append($0) },
        onFinal: { transcript.finals.append($0) },
        onUnavailable: { transcript.unavailable.append($0) },
        recognizer: recognizer,
        authorization: authorization
    )
    return (ptt, recognizer, authorization, transcript)
}

@MainActor @Test func partialAndFinalTranscriptsRouted() {
    let (ptt, recognizer, _, transcript) = makePTT()
    ptt.begin()
    #expect(recognizer.starts == 1)
    let listening = ptt.isListening
    #expect(listening)

    recognizer.emit("make it")
    recognizer.emit("make it bold")
    #expect(transcript.partials == ["make it", "make it bold"])
    #expect(transcript.finals.isEmpty)

    // Releasing the key stops capture; the final transcript follows, once.
    ptt.end()
    #expect(recognizer.finishes == 1)
    recognizer.emit("  make it bold instead ", final: true)
    #expect(transcript.finals == ["make it bold instead"])
    let stillListening = ptt.isListening
    #expect(!stillListening)

    // Late results from the finished session are dropped.
    recognizer.emit("stray", final: true)
    #expect(transcript.finals.count == 1)

    // An error after release keeps what was heard; an empty utterance sends nothing.
    ptt.begin()
    recognizer.emit("use the blue one")
    ptt.end()
    recognizer.fail("No speech detected")
    #expect(transcript.finals == ["make it bold instead", "use the blue one"])
    ptt.begin()
    ptt.end()
    recognizer.emit("   ", final: true)
    #expect(transcript.finals.count == 2)
    #expect(transcript.unavailable.isEmpty)

    // A second press while already listening doesn't start a second session.
    ptt.begin()
    ptt.begin()
    #expect(recognizer.starts == 4)
}

@MainActor @Test func onDeviceRequiredOrUnavailable() {
    // No on-device model for this language: never falls back to the server.
    let (ptt, recognizer, _, transcript) = makePTT()
    recognizer.supportsOnDeviceRecognition = false
    ptt.begin()
    #expect(recognizer.starts == 0)
    #expect(transcript.unavailable.count == 1)
    let saysTypeInstead = transcript.unavailable.first?.hasPrefix(PushToTalk.unavailablePrefix) ?? false
    #expect(saysTypeInstead)

    // Permission denied / restricted.
    for status in [SpeechAuthorization.denied, .restricted] {
        let (p, r, _, t) = makePTT(auth: status)
        p.begin()
        #expect(r.starts == 0)
        #expect(t.unavailable.count == 1)
    }

    // Not yet asked: asks once, starts only if granted while still held.
    let (asking, askRecognizer, auth, askTranscript) = makePTT(auth: .notDetermined)
    asking.begin()
    #expect(auth.requests == 1)
    #expect(askRecognizer.starts == 0)
    auth.pending?(.authorized)
    #expect(askRecognizer.starts == 1)

    let (released, relRecognizer, relAuth, _) = makePTT(auth: .notDetermined)
    released.begin()
    released.end()  // let go before the permission answer arrived
    relAuth.pending?(.authorized)
    #expect(relRecognizer.starts == 0)

    let (refused, refRecognizer, refAuth, refTranscript) = makePTT(auth: .notDetermined)
    refused.begin()
    refAuth.pending?(.denied)
    #expect(refRecognizer.starts == 0)
    #expect(refTranscript.unavailable.count == 1)
    #expect(askTranscript.unavailable.isEmpty)

    // Microphone can't start: reported, not silently dropped.
    let (micless, micRecognizer, _, micTranscript) = makePTT()
    micRecognizer.startError = NSError(domain: "t", code: 1,
                                       userInfo: [NSLocalizedDescriptionKey: "the microphone couldn't start"])
    micless.begin()
    let micListening = micless.isListening
    #expect(!micListening)
    #expect(micTranscript.unavailable.count == 1)

    // The real request is on-device only, with live partial results.
    let request = AppleSpeechRecognizer.makeRequest()
    #expect(request.requiresOnDeviceRecognition)
    #expect(request.shouldReportPartialResults)
}

@MainActor @Test func talkKeyIsFnAloneAndOwnerOnly() throws {
    #expect(PushToTalkKey.isTalkKeyDown(.function))
    #expect(!PushToTalkKey.isTalkKeyDown([.function, .command]))
    #expect(!PushToTalkKey.isTalkKeyDown([]))
    #expect(!PushToTalkKey.isTalkKeyDown(.shift))

    var presses = 0
    var releases = 0
    let monitor = PushToTalkKeyMonitor(onPress: { presses += 1 }, onRelease: { releases += 1 })
    func flags(_ f: CGEventFlags, tagged: Bool = false) throws -> NSEvent {
        let cg = try #require(CGEvent(source: CGEventSource(stateID: .hidSystemState)))
        cg.type = .flagsChanged
        cg.flags = f
        if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
        return try #require(NSEvent(cgEvent: cg))
    }
    // The agent's own (tagged) fn press can't start listening.
    monitor.handle(try flags(.maskSecondaryFn, tagged: true))
    #expect(presses == 0)
    // The owner's fn press / release drive begin / end, once each.
    monitor.handle(try flags(.maskSecondaryFn))
    monitor.handle(try flags(.maskSecondaryFn))
    #expect(presses == 1)
    monitor.handle(try flags([]))
    #expect(releases == 1)
}
#endif
