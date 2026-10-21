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
    private var onInterrupted: (@MainActor (String) -> Void)?

    func start(onResult: @escaping @MainActor (String, Bool) -> Void,
               onError: @escaping @MainActor (String) -> Void,
               onInterrupted: @escaping @MainActor (String) -> Void) throws {
        if let startError { throw startError }
        starts += 1
        self.onResult = onResult
        self.onError = onError
        self.onInterrupted = onInterrupted
    }
    func interrupt(_ reason: String) { onInterrupted?(reason) }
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
    var probedSources: [TalkSource] = []
}

@MainActor
private func makePTT(
    auth: SpeechAuthorization = .authorized, mic: SpeechAuthorization = .authorized,
    pollInterval: Duration? = nil, releaseTail: Duration? = nil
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
        isHeld: { source in
            world.probedSources.append(source)
            return world.held
        },
        isSuspended: { world.suspended },
        pollInterval: pollInterval,
        releaseTail: releaseTail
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

private final class PTTThreadLog: @unchecked Sendable {
    private let lock = NSLock()
    private var mainCalls = 0
    private var offMainCalls = 0
    func record() {
        lock.lock()
        if Thread.isMainThread { mainCalls += 1 } else { offMainCalls += 1 }
        lock.unlock()
    }
    var onMain: Int { lock.lock(); defer { lock.unlock() }; return mainCalls }
    var offMain: Int { lock.lock(); defer { lock.unlock() }; return offMainCalls }
}

// Deliberately NOT @MainActor: calling the helpers synchronously from a
// nonisolated context is a compile-time requirement that they stay nonisolated
// (a @MainActor helper would need `await` here and not compile).
@Test func tapBlockRunsOffMainWithoutTrap() async throws {
    // The block the helper builds is @Sendable (its return type) and runs off
    // the main thread without isolation checks.
    let log = PTTThreadLog()
    let block: @Sendable (AVAudioPCMBuffer, AVAudioTime) -> Void = AudioTapInstaller.makeTapBlock { _ in log.record() }
    let directFormat = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let buffer = try #require(AVAudioPCMBuffer(pcmFormat: directFormat, frameCapacity: 16))
    nonisolated(unsafe) let sendBuffer = buffer
    await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
        Thread.detachNewThread {
            block(sendBuffer, AVAudioTime(hostTime: 0))
            done.resume()
        }
    }
    let offMainDirect = log.offMain
    #expect(offMainDirect == 1)

    // Same situation as production: installed with the real helper, called by
    // AVFoundation on its own queue during offline rendering.
    let engine = AVAudioEngine()
    let format = try #require(AVAudioFormat(standardFormatWithSampleRate: 44_100, channels: 1))
    let source = silentSource(format: format)
    engine.attach(source)
    engine.connect(source, to: engine.mainMixerNode, format: format)
    try engine.enableManualRenderingMode(.offline, format: format, maximumFrameCount: 4_096)
    let counter = BufferCounter()
    try AudioTapInstaller.install(on: engine.mainMixerNode, bufferSize: 1_024, format: format) { _ in
        counter.increment()
        log.record()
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
    let renderedOnMain = log.onMain
    #expect(renderedOnMain == 0)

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
    ptt.begin(source: .button)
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
    ptt.begin(source: .button)
    recognizer.emit("use the blue")
    recognizer.fail("interrupted")
    ptt.begin(source: .button)
    recognizer.emit("use the blue one")
    ptt.end()
    recognizer.fail("No speech detected")
    #expect(world.finals == ["make it bold instead"])
    // An empty utterance sends nothing.
    ptt.begin(source: .button)
    ptt.end()
    recognizer.emit("   ", final: true)
    #expect(world.finals.count == 1)
    #expect(world.unavailable.isEmpty)

    // A second press while already listening doesn't start a second session.
    ptt.begin(source: .button)
    ptt.begin(source: .button)
    #expect(recognizer.starts == 5)
}

@MainActor @Test func onDeviceRequiredOrUnavailable() {
    // No on-device model: never falls back to the server — and never even asks
    // for speech permission it can't use.
    let (ptt, recognizer, speech, _, world) = makePTT(auth: .notDetermined)
    recognizer.supportsOnDeviceRecognition = false
    ptt.begin(source: .button)
    #expect(recognizer.starts == 0)
    #expect(speech.requests == 0)
    #expect(world.unavailable.count == 1)
    let saysTypeInstead = world.unavailable.first?.hasPrefix(PushToTalk.unavailablePrefix) ?? false
    #expect(saysTypeInstead)

    // Speech permission denied / restricted; microphone denied / restricted.
    for (auth, mic) in [(SpeechAuthorization.denied, SpeechAuthorization.authorized), (.restricted, .authorized),
                        (.authorized, .denied), (.authorized, .restricted)] {
        let (p, r, _, _, w) = makePTT(auth: auth, mic: mic)
        p.begin(source: .button)
        #expect(r.starts == 0)
        #expect(w.unavailable.count == 1)
        let mentionsSettings = w.unavailable.first?.contains("System Settings") ?? false
        if auth == .denied || mic == .denied { #expect(mentionsSettings) }
    }

    // Not yet asked: speech, then microphone, each asked once, started only if still held.
    let (asking, askRecognizer, askSpeech, askMic, askWorld) = makePTT(auth: .notDetermined, mic: .notDetermined)
    asking.begin(source: .button)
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
    micless.begin(source: .button)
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
    ptt.begin(source: .button)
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
    #expect(recognizer.cancels == 0)  // one missed poll is grace (a real release may be in flight)
    ptt.tick()
    #expect(recognizer.cancels == 1)
    let listening = ptt.isListening
    #expect(!listening)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func finalTimeoutCancels() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin(source: .button)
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
    ptt.begin(source: .button)
    world.suspended = true
    ptt.tick()
    #expect(recognizer.cancels == 1)
    // Nothing starts while suspended.
    ptt.begin(source: .button)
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
    // Suspension cancels; hide and Stop disarm the session (Ruling 93).
    #expect(events == [.press, .cancel, .press, .disarm, .press, .disarm])
}

// MARK: - Teardown and races (I4)

@MainActor @Test func finalBeforeReleaseTearsDown() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin(source: .button)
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
    ptt.begin(source: .button)
    ptt.end()
    ptt.begin(source: .button)
    #expect(speech.requests == 1)
    speech.pending?(.authorized)
    #expect(recognizer.starts == 0)  // released before the answer
    // Held through the answer: exactly one start.
    let (held, heldRecognizer, heldSpeech, _, _) = makePTT(auth: .notDetermined)
    held.begin(source: .button)
    held.begin(source: .button)
    heldSpeech.pending?(.authorized)
    heldSpeech.pending?(.authorized)
    #expect(heldSpeech.requests == 1)
    #expect(heldRecognizer.starts == 1)
}

@MainActor @Test func cancelDropsTheUtterance() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin(source: .button)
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

// MARK: - 13a fix round 2

/// A voice session wired like 13b will: model mic button + fn key + recognizer.
@MainActor
private func makeSession() -> (PushToTalkSession, LiveOverlayModel, FakeRecognizer, World, KeyLog) {
    let (ptt, recognizer, _, _, world) = makePTT()
    let model = LiveOverlayModel(uptime: { 1_000 })
    let log = KeyLog()
    let session = PushToTalkSession(model: model, ptt: ptt, isSuspended: { world.suspended },
                                    isTrusted: { true }, onUnavailable: { log.unavailable.append($0) })
    return (session, model, recognizer, world, log)
}

@MainActor @Test func fnHoldCancelledByStopSendsNothing() throws {
    let (session, model, recognizer, world, _) = makeSession()
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(recognizer.starts == 1)
    recognizer.emit("delete the folder")
    model.control("stop")
    #expect(recognizer.cancels == 1)
    let latchedAfterStop = session.keys.isLatched
    #expect(latchedAfterStop)
    session.keys.handle(try flagsEvent([]))  // fn released after Stop
    #expect(recognizer.finishes == 0)
    recognizer.emit("delete the folder", final: true)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func fnHoldCancelledByHideSendsNothing() throws {
    let (session, model, recognizer, world, _) = makeSession()
    let controller = LiveOverlayController(model: model)
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    controller.hide()
    #expect(recognizer.cancels == 1)
    session.keys.handle(try flagsEvent([]))
    #expect(recognizer.finishes == 0)
    #expect(world.finals.isEmpty)
    // Suspension (the agent injecting) cancels a key hold too (fresh session:
    // hiding disarmed this one for good).
    let (fresh, freshModel, freshRecognizer, _, _) = makeSession()
    let freshController = LiveOverlayController(model: freshModel)
    fresh.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(freshRecognizer.starts == 1)
    freshController.interactionSuspended = true
    #expect(freshRecognizer.cancels == 1)
}

@MainActor @Test func killSwitchCancelsFnHold() throws {
    let (session, _, recognizer, world, _) = makeSession()
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    session.killSwitch()
    #expect(recognizer.cancels == 1)
    let latchedAfterKill = session.keys.isLatched
    #expect(latchedAfterKill)
    #expect(session.ptt.lastCancelReason == "kill switch")
    // Still holding fn: latched, nothing restarts; release sends nothing.
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(recognizer.starts == 1)
    session.keys.handle(try flagsEvent([]))
    #expect(recognizer.finishes == 0)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func fnThenCommandCancelsInsteadOfSending() throws {
    let (session, _, recognizer, world, _) = makeSession()
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    recognizer.emit("stop")
    // ⌘ joins fn (the start of ⌘⌥Esc): cancel, never send.
    session.keys.handle(try flagsEvent([.maskSecondaryFn, .maskCommand]))
    #expect(recognizer.cancels == 1)
    session.keys.handle(try flagsEvent([.maskSecondaryFn, .maskCommand, .maskAlternate]))
    session.keys.handle(try flagsEvent([]))
    #expect(recognizer.finishes == 0)
    #expect(world.finals.isEmpty)
    let latchedThenReleased = session.keys.isLatched
    #expect(!latchedThenReleased)
}

@MainActor @Test func realPollerCancelsLostRelease() async throws {
    let (ptt, recognizer, _, _, world) = makePTT(pollInterval: .milliseconds(20))
    ptt.begin(source: .key)
    world.held = false  // release lost
    var waited = 0
    while recognizer.cancels == 0 && waited < 50 {
        try await Task.sleep(for: .milliseconds(20))
        waited += 1
    }
    #expect(recognizer.cancels == 1)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func releaseTailDelaysFinishOnce() async throws {
    let (ptt, recognizer, _, _, _) = makePTT(releaseTail: .milliseconds(40))
    ptt.begin(source: .button)
    ptt.end()
    #expect(recognizer.finishes == 0)  // the tail keeps the last syllable
    var waited = 0
    while recognizer.finishes == 0 && waited < 100 {  // up to 2 s on a busy machine
        try await Task.sleep(for: .milliseconds(20))
        waited += 1
    }
    #expect(recognizer.finishes == 1)
}

@MainActor @Test func talkButtonDisappearCancels() {
    let model = LiveOverlayModel(uptime: { 1_000 })
    var events: [LiveOverlayModel.TalkEvent] = []
    model.onTalk = { events.append($0) }
    // Even with no button hold recorded (e.g. an fn hold), disappearing cancels.
    model.talkButtonDisappeared()
    model.talkCancelled()
    #expect(events == [.cancel, .cancel])
}

@MainActor @Test func physicalHoldUsesSourceProbe() {
    let (ptt, _, _, _, world) = makePTT()
    ptt.begin(source: .key)
    ptt.tick()
    ptt.cancel()
    ptt.begin(source: .button)
    ptt.tick()
    #expect(world.probedSources == [.key, .button])
}

@MainActor @Test func deviceChangeCancelsWithNotice() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin(source: .button)
    recognizer.emit("make it")
    recognizer.interrupt("configuration change")
    #expect(recognizer.cancels == 1)
    #expect(world.unavailable == [PushToTalk.deviceChangedNotice])
    ptt.end()
    recognizer.emit("make it", final: true)
    #expect(world.finals.isEmpty)
}

@MainActor @Test func earlyFinalWhileHeldClearsHold() {
    let (ptt, recognizer, _, _, _) = makePTT()
    ptt.begin(source: .key)
    recognizer.emit("done", final: true)
    let held = ptt.isHeld
    #expect(!held)
    // A new press can start immediately.
    ptt.begin(source: .key)
    #expect(recognizer.starts == 2)
}

// MARK: - 13a fix round 3 (Ruling 93)

@MainActor @Test func noNewUtteranceAfterKillSwitch() throws {
    let (session, model, recognizer, _, _) = makeSession()
    session.killSwitch()
    session.keys.handle(try flagsEvent([]))
    session.keys.handle(try flagsEvent(.maskSecondaryFn))  // a fresh, real press
    model.dispatchingMouseDown = realMouseDown(number: 10)
    model.talkPressed()                                     // and the mic button
    model.dispatchingMouseDown = nil
    #expect(recognizer.starts == 0)
    let disarmed = session.isDisarmed
    #expect(disarmed)
}

@MainActor @Test func noNewUtteranceAfterStop() throws {
    let (session, model, recognizer, _, _) = makeSession()
    model.control("stop")
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(recognizer.starts == 0)
    // Re-showing a "running" state doesn't re-arm this session.
    model.apply(kind: "state", payload: ["state": "running", "mode": "auto"])
    session.keys.handle(try flagsEvent([]))
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(recognizer.starts == 0)
}

@MainActor @Test func noNewUtteranceAfterHide() throws {
    let (session, model, recognizer, _, _) = makeSession()
    let controller = LiveOverlayController(model: model)
    controller.hide()
    session.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(recognizer.starts == 0)
    // A transient suspension, by contrast, does NOT disarm.
    let (other, otherModel, otherRecognizer, _, _) = makeSession()
    let otherController = LiveOverlayController(model: otherModel)
    otherController.interactionSuspended = true
    otherController.interactionSuspended = false
    other.keys.handle(try flagsEvent(.maskSecondaryFn))
    #expect(otherRecognizer.starts == 1)
}

@MainActor @Test func stopUnbindsMicButton() {
    let (session, model, _, _, _) = makeSession()
    let boundBefore = model.onTalk != nil
    #expect(boundBefore)
    session.stop()
    let boundAfter = model.onTalk != nil
    #expect(!boundAfter)
}

@MainActor @Test func fnRisingEdgeOnly() throws {
    let (monitor, log) = makeKeyMonitor()
    // ⌘ held, fn down, ⌘ up: fn never went down alone — no press.
    monitor.handle(try flagsEvent(.maskCommand))
    monitor.handle(try flagsEvent([.maskCommand, .maskSecondaryFn]))
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 0)
    // fn up, then fn down alone: a press.
    monitor.handle(try flagsEvent([]))
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 1)
    // A synthetic fn-up can't fake the "up" before a real one.
    monitor.handle(try flagsEvent([]))
    monitor.handle(try flagsEvent([.maskCommand, .maskSecondaryFn]))
    monitor.handle(try flagsEvent([], tagged: true))
    monitor.handle(try flagsEvent(.maskSecondaryFn))
    #expect(log.presses == 1)
}

@MainActor @Test func releaseTailCancelSuppressesFinish() async throws {
    let (ptt, recognizer, _, _, _) = makePTT(releaseTail: .milliseconds(40))
    ptt.begin(source: .button)
    ptt.end()
    ptt.cancel()  // during the tail
    try await Task.sleep(for: .milliseconds(200))
    #expect(recognizer.finishes == 0)
}

@MainActor @Test func pollGraceNeedsConsecutiveMisses() {
    let (ptt, recognizer, _, _, world) = makePTT()
    ptt.begin(source: .key)
    world.held = false
    ptt.tick()          // miss
    world.held = true
    ptt.tick()          // hit: resets the count
    world.held = false
    ptt.tick()          // miss
    #expect(recognizer.cancels == 0)
    ptt.tick()          // second consecutive miss
    #expect(recognizer.cancels == 1)
}
#endif
