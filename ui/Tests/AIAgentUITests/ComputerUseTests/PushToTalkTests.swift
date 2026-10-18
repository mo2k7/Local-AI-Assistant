#if os(macOS)
import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
import Testing
@testable import AIAgentApp

// Push-to-talk (Task 13a). Fakes only: no test touches the microphone, asks for
// permission, installs a real event monitor, or shows any window (Ruling 46).
// The C1 regression renders audio OFFLINE (manual rendering mode): no mic, no TCC.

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
private final class FakeAuthorization: SpeechAuthorizing, MicrophoneAuthorizing {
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
private final class World {
    var partials: [String] = []
    var finals: [String] = []
    var unavailable: [String] = []
    var now: TimeInterval = 1_000
    var held = true
    var suspended = false
}

@MainActor
private func makePTT(
    auth: SpeechAuthorization = .authorized, mic: SpeechAuthorization = .authorized
) -> (PushToTalk, FakeRecognizer, FakeAuthorization, FakeAuthorization, World) {
    let recognizer = FakeRecognizer()
    let speech = FakeAuthorization(auth)
    let microphone = FakeAuthorization(mic)
    let world = World()
    let ptt = PushToTalk(
        onPartial: { world.partials.append($0) },
        onFinal: { world.finals.append($0) },
        onUnavailable: { world.unavailable.append($0) },
        recognizer: recognizer,
        authorization: speech,
        microphone: microphone,
        now: { world.now },
        isHeld: { _ in world.held },
        isSuspended: { world.suspended },
        pollInterval: nil,
        releaseTail: nil
    )
    return (ptt, recognizer, speech, microphone, world)
}

// MARK: - C1: the audio tap block never runs on (or asserts) the main actor

private final class BufferCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var count = 0
    func increment() { lock.lock(); count += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return count }
}

/// A silent source, built nonisolated like production audio blocks.
private func silentSource(format: AVAudioFormat) -> AVAudioSourceNode {
    AVAudioSourceNode(format: format) { @Sendable _, _, _, abl in
        for buffer in UnsafeMutableAudioBufferListPointer(abl) {
            memset(buffer.mData, 0, Int(buffer.mDataByteSize))
        }
        return noErr
    }
}

@MainActor @Test func tapBlockRunsOffMainWithoutTrap() async throws {
    // Same situation as production: installed from main-actor code, called by
    // AVFoundation on its own queue. A main-actor-inferred block would trap.
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let source = silentSource(format: format)
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
    let counter = BufferCounter()
    try AudioTapInstaller.install(on: engine.mainMixerNode, bufferSize: 1_024, format: format) { _ in
        counter.increment()
    }
    try engine.start()
    let out = try #require(AVAudioPCMBuffer(pcmFormat: engine.manualRenderingFormat, frameCapacity: 4_096))
    for _ in 0..<16 { _ = try engine.renderOffline(1_024, to: out) }
    var waited = 0
    while counter.value == 0 && waited < 40 {
        try await Task.sleep(for: .milliseconds(50))
        waited += 1
    }
    engine.mainMixerNode.removeTap(onBus: 0)
    engine.stop()
    let received = counter.value
    #expect(received > 0)

    // Input safety (I6): an unusable input format is refused before installing a tap.
    let usable = AudioTapInstaller.isUsable(sampleRate: 48_000, channelCount: 1)
    let noRate = AudioTapInstaller.isUsable(sampleRate: 0, channelCount: 1)
    let noChannels = AudioTapInstaller.isUsable(sampleRate: 48_000, channelCount: 0)
    #expect(usable)
    #expect(!noRate)
    #expect(!noChannels)
}

// MARK: - Routing

@MainActor @Test func partialAndFinalTranscriptsRouted() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin()
    #expect(recognizer.starts == 1)
    let listening = ptt.isListening
    #expect(listening)

    recognizer.emit("make it")
    recognizer.emit("make it bold")
    #expect(world.partials == ["make it", "make it bold"])
    #expect(world.finals.isEmpty)

    // Releasing the key stops capture; the final transcript follows, once.
    ptt.end()
    #expect(recognizer.finishes == 1)
    recognizer.emit("  make it bold instead ", final: true)
    #expect(world.finals == ["make it bold instead"])
    #expect(recognizer.cancels == 1)  // a final always tears audio down
    let stillListening = ptt.isListening
    #expect(!stillListening)

    // Late results from the finished session are dropped.
    recognizer.emit("stray", final: true)
    #expect(world.finals.count == 1)

    // An error (mid-hold or after release) sends nothing — a partial is never promoted.
    ptt.begin()
    recognizer.emit("use the blue")
    recognizer.fail("interrupted")
    ptt.begin()
    recognizer.emit("use the blue one")
    ptt.end()
    recognizer.fail("No speech detected")
    #expect(world.finals == ["make it bold instead"])
    // An empty utterance sends nothing.
    ptt.begin()
    ptt.end()
    recognizer.emit("   ", final: true)
    #expect(world.finals.count == 1)
    #expect(world.unavailable.isEmpty)

    // A second press while already listening doesn't start a second session.
    ptt.begin()
    ptt.begin()
    #expect(recognizer.starts == 5)
}

@MainActor @Test func onDeviceRequiredOrUnavailable() {
    // No on-device model: never falls back to the server — and never even asks
    // for speech permission it can't use.
    let (ptt, recognizer, speech, _, world) = makePTT(auth: .notDetermined)
    recognizer.supportsOnDeviceRecognition = false
    ptt.begin()
    #expect(recognizer.starts == 0)
    #expect(speech.requests == 0)
    #expect(world.unavailable.count == 1)
    let saysTypeInstead = world.unavailable.first?.hasPrefix(PushToTalk.unavailablePrefix) ?? false
    #expect(saysTypeInstead)

    // Speech permission denied / restricted; microphone denied / restricted.
    for (auth, mic) in [(SpeechAuthorization.denied, SpeechAuthorization.authorized), (.restricted, .authorized),
                        (.authorized, .denied), (.authorized, .restricted)] {
        let (p, r, _, _, w) = makePTT(auth: auth, mic: mic)
        p.begin()
        #expect(r.starts == 0)
        #expect(w.unavailable.count == 1)
        let mentionsSettings = w.unavailable.first?.contains("System Settings") ?? false
        if auth == .denied || mic == .denied { #expect(mentionsSettings) }
    }

    // Not yet asked: speech, then microphone, each asked once, started only if still held.
    let (asking, askRecognizer, askSpeech, askMic, askWorld) = makePTT(auth: .notDetermined, mic: .notDetermined)
    asking.begin()
    #expect(askSpeech.requests == 1)
    askSpeech.pending?(.authorized)
    #expect(askMic.requests == 1)
    #expect(askRecognizer.starts == 0)
    askMic.pending?(.authorized)
    #expect(askRecognizer.starts == 1)
    #expect(askWorld.unavailable.isEmpty)

    // Microphone can't start (or no input device): reported, not silently dropped.
    let (micless, micRecognizer, _, _, micWorld) = makePTT()
    micRecognizer.startError = NSError(domain: "t", code: 1,
                                       userInfo: [NSLocalizedDescriptionKey: "No microphone available"])
    micless.begin()
    let micListening = micless.isListening
    #expect(!micListening)
    #expect(micWorld.unavailable.count == 1)

    // The real request is on-device only, with live partial results.
    let request = AppleSpeechRecognizer.makeRequest()
    #expect(request.requiresOnDeviceRecognition)
    #expect(request.shouldReportPartialResults)
}

// MARK: - Talk key (Ruling 58, I2)

private func flagsEvent(
    _ flags: CGEventFlags, source: CGEventSourceStateID? = .hidSystemState,
    tagged: Bool = false, pid: Int64 = 0
) throws -> NSEvent {
    let cg = try #require(CGEvent(source: source.flatMap { CGEventSource(stateID: $0) }))
    cg.type = .flagsChanged
    cg.flags = flags
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
    return try #require(NSEvent(cgEvent: cg))
}

private func keyDownEvent(_ code: CGKeyCode, flags: CGEventFlags) throws -> NSEvent {
    let cg = try #require(CGEvent(keyboardEventSource: CGEventSource(stateID: .hidSystemState),
                                  virtualKey: code, keyDown: true))
    cg.flags = flags
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: 0)
    return try #require(NSEvent(cgEvent: cg))
}

@MainActor
private final class KeyLog {
    var presses = 0
    var releases = 0
    var cancels = 0
    var unavailable: [String] = []
}

@MainActor
private func makeKeyMonitor(trusted: Bool = true, suspended: Bool = false) -> (PushToTalkKeyMonitor, KeyLog) {
    let log = KeyLog()
    let monitor = PushToTalkKeyMonitor(
        onPress: { log.presses += 1 }, onRelease: { log.releases += 1 }, onCancel: { log.cancels += 1 },
        onUnavailable: { log.unavailable.append($0) }, isTrusted: { trusted }, isSuspended: { suspended })
    return (monitor, log)
}

@MainActor @Test func talkKeyRequiresRealHardware() throws {
    #expect(PushToTalkKey.isTalkKeyDown(.function))
    #expect(PushToTalkKey.isTalkKeyDown([.function, .capsLock]))  // Caps Lock ignored
    #expect(!PushToTalkKey.isTalkKeyDown([.function, .command]))
    #expect(!PushToTalkKey.isTalkKeyDown([]))

    let (monitor, log) = makeKeyMonitor()
    // Not provably the owner's hardware: tagged, combined-session, private, no
    // source, or HID-state but posted by some process (pid ≠ 0).
    monitor.handle(try flagsEvent(.maskSecondaryFn, tagged: true))
    monitor.handle(try flagsEvent(.maskSecondaryFn, source: .combinedSessionState))
    monitor.handle(try flagsEvent(.maskSecondaryFn, source: .privateState))
    monitor.handle(try flagsEvent(.maskSecondaryFn, source: nil))
    monitor.handle(try flagsEvent(.maskSecondaryFn, pid: 4242))
    #expect(log.presses == 0)
    // The owner's real fn press / release drive begin / end, once each.
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 1)
    monitor.handle(try flagsEvent([]))
    #expect(log.releases == 1)

    // While the agent injects input, the talk key does nothing.
    let (suspendedMonitor, suspendedLog) = makeKeyMonitor(suspended: true)
    suspendedMonitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(suspendedLog.presses == 0)

    // Without Accessibility, the panel is told to use the mic button.
    let (untrusted, untrustedLog) = makeKeyMonitor(trusted: false)
    untrusted.checkAccessibility()
    #expect(untrustedLog.unavailable == [PushToTalkKeyMonitor.needsAccessibilityReason])
}

@MainActor @Test func fnWithArrowCancelsAndLatches() throws {
    let (monitor, log) = makeKeyMonitor()
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 1)
    // fn + arrow (or any key): cancel, once, and latch.
    monitor.handle(try keyDownEvent(126, flags: .maskSecondaryFn))
    monitor.handle(try keyDownEvent(125, flags: .maskSecondaryFn))
    #expect(log.cancels == 1)
    let latched = monitor.isLatched
    #expect(latched)
    // Still holding fn: no new press; releasing sends nothing (already cancelled).
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 1)
    monitor.handle(try flagsEvent([]))
    #expect(log.releases == 0)
    // The next real fn press works again.
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 2)
    // Keys typed without fn held change nothing.
    monitor.handle(try flagsEvent([]))
    monitor.handle(try keyDownEvent(0, flags: []))
    #expect(log.cancels == 1)
    // stop() while held cancels.
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    monitor.stop()
    #expect(log.cancels == 2)
}

// MARK: - No hot mic (I3)

@MainActor @Test func maxDurationCancels() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin()
    world.now += 59
    ptt.tick()
    let listening = ptt.isListening
    #expect(listening)
    world.now += 2
    ptt.tick()
    let stillListening = ptt.isListening
    #expect(!stillListening)
    #expect(recognizer.cancels == 1)
    recognizer.emit("late", final: true)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func releaseLostIsDetectedByPoll() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin(source: .key)
    ptt.tick()
    #expect(recognizer.cancels == 0)
    world.held = false  // fn is no longer down, but the release event never came
    ptt.tick()
    #expect(recognizer.cancels == 1)
    let listening = ptt.isListening
    #expect(!listening)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func finalTimeoutCancels() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin()
    ptt.end()
    world.held = false  // released normally: the hold poll must not cancel
    world.now += 2
    ptt.tick()
    #expect(recognizer.cancels == 0)
    world.now += 1.5
    ptt.tick()
    #expect(recognizer.cancels == 1)
    recognizer.emit("too late", final: true)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func suspendCancelsListening() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin()
    world.suspended = true
    ptt.tick()
    #expect(recognizer.cancels == 1)
    // Nothing starts while suspended.
    ptt.begin()
    #expect(recognizer.starts == 1)

    // The overlay cancels a held mic button when the agent starts injecting,
    // when it hides, and on Stop.
    let model = LiveOverlayModel(uptime: { 1_000 })
    var events: [LiveOverlayModel.TalkEvent] = []
    model.onTalk = { events.append($0) }
    let controller = LiveOverlayController(model: model)
    model.dispatchingMouseDown = realMouseDown(number: 1)
    model.talkPressed()
    model.dispatchingMouseDown = nil
    controller.interactionSuspended = true
    #expect(events == [.press, .cancel])
    controller.interactionSuspended = false
    model.dispatchingMouseDown = realMouseDown(number: 2)
    model.talkPressed()
    model.dispatchingMouseDown = nil
    controller.hide()
    model.dispatchingMouseDown = realMouseDown(number: 3)
    model.talkPressed()
    model.dispatchingMouseDown = nil
    model.control("stop")
    #expect(events == [.press, .cancel, .press, .cancel, .press, .cancel])
}

// MARK: - Teardown and races (I4)

@MainActor @Test func finalBeforeReleaseTearsDown() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin()
    recognizer.emit("open the downloads folder", final: true)  // recognizer finished on its own
    #expect(world.finals == ["open the downloads folder"])
    #expect(recognizer.cancels == 1)  // tap removed, engine stopped
    let listening = ptt.isListening
    #expect(!listening)
    ptt.end()
    #expect(recognizer.finishes == 0)
}

@MainActor @Test func permissionRaceStartsOnce() {
    // begin / end / begin while the permission prompt is up: one start at most.
    let (ptt, recognizer, speech, _, _) = makePTT(auth: .notDetermined)
    ptt.begin()
    ptt.end()
    ptt.begin()
    #expect(speech.requests == 1)
    speech.pending?(.authorized)
    #expect(recognizer.starts == 0)  // released before the answer
    // Held through the answer: exactly one start.
    let (held, heldRecognizer, heldSpeech, _, _) = makePTT(auth: .notDetermined)
    held.begin()
    held.begin()
    heldSpeech.pending?(.authorized)
    heldSpeech.pending?(.authorized)
    #expect(heldSpeech.requests == 1)
    #expect(heldRecognizer.starts == 1)
}

@MainActor @Test func cancelDropsTheUtterance() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin()
    recognizer.emit("delete it")
    ptt.cancel()
    #expect(recognizer.cancels == 1)
    recognizer.emit("delete it", final: true)
    #expect(world.finals.isEmpty)
    let listening = ptt.isListening
    #expect(!listening)
}

// MARK: - Mic button provenance (Ruling 58)

private func realMouseDown(number: Int64, at uptime: TimeInterval = 1_000, tagged: Bool = false,
                           source: CGEventSourceStateID = .hidSystemState, pid: Int64 = 0) -> NSEvent? {
    guard let cg = CGEvent(mouseEventSource: CGEventSource(stateID: source), mouseType: .leftMouseDown,
                           mouseCursorPosition: CGPoint(x: 10, y: 10), mouseButton: .left) else { return nil }
    if tagged { cg.setIntegerValueField(.eventSourceUserData, value: LiveInput.syntheticTag) }
    cg.setIntegerValueField(.mouseEventNumber, value: number)
    cg.setIntegerValueField(.eventSourceUnixProcessID, value: pid)
    cg.timestamp = CGEventTimestamp(uptime * 1_000_000_000)
    return NSEvent(cgEvent: cg)
}

@MainActor @Test func micButtonRequiresRealPress() {
    let model = LiveOverlayModel(uptime: { 1_000 })
    var events: [LiveOverlayModel.TalkEvent] = []
    model.onTalk = { events.append($0) }

    // An Accessibility press: no mouse-down is being dispatched.
    model.talkPressed()
    // Synthetic, non-HID, other-process, or stale presses.
    for event in [realMouseDown(number: 1, tagged: true), realMouseDown(number: 2, source: .combinedSessionState),
                  realMouseDown(number: 3, pid: 99), realMouseDown(number: 4, at: 999)] {
        model.dispatchingMouseDown = event
        model.talkPressed()
        model.dispatchingMouseDown = nil
    }
    #expect(events.isEmpty)

    // A real, fresh press being dispatched starts it; release sends.
    model.dispatchingMouseDown = realMouseDown(number: 5)
    model.talkPressed()
    model.dispatchingMouseDown = nil
    model.talkReleased()
    #expect(events == [.press, .release])
    // The same press can't be reused.
    model.dispatchingMouseDown = realMouseDown(number: 5)
    model.talkPressed()
    model.dispatchingMouseDown = nil
    #expect(events == [.press, .release])
}
#endif
