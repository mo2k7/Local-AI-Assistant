#if os(macOS)
import AppKit
import ApplicationServices
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@preconcurrency import Speech

// Push-to-talk voice steering (Task 13a, spec §8a item 4, Ruling 58).
//
// Speech is captured ONLY while the talk key (fn / Globe held alone) or the
// control bar's mic button is held. It is transcribed on this Mac with Apple
// Speech and `requiresOnDeviceRecognition = true` — audio never leaves the
// Mac, and there is no server fallback: if on-device recognition is not
// available, or permission is denied, `onUnavailable(reason)` fires and the
// panel shows "Voice unavailable — type instead".
//
// A transcript becomes a `computer.steer {kind: "say"}` (Task 13b glue) —
// owner-level steering — so starting the mic needs approval-strength input
// provenance (Ruling 58): the talk key's fn-down must be real hardware input
// (`LiveOverlayInputFilter.isApprovalEvent`), the mic button needs the real
// mouse-down being dispatched, and nothing starts while the agent injects
// input. A lost release must never leave the mic hot: a 200 ms poll, a 60 s
// cap, a 3 s final timeout and explicit cancels all end capture and send
// nothing. Voice never approves a guard.
//
// Threading (fix C1): AVFoundation and Speech call their blocks on their own
// queues. Every such block is built in a `nonisolated` helper (never inferred
// `@MainActor`) and hops to the main actor explicitly.

// MARK: - Seams

enum SpeechAuthorization: Sendable, Equatable {
    case authorized, denied, restricted, notDetermined
}

@MainActor
protocol SpeechAuthorizing: AnyObject {
    var status: SpeechAuthorization { get }
    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void)
}

/// Microphone permission (`AVCaptureDevice` audio), same shape as speech.
@MainActor
protocol MicrophoneAuthorizing: AnyObject {
    var status: SpeechAuthorization { get }
    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void)
}

@MainActor
protocol SpeechRecognizing: AnyObject {
    var isAvailable: Bool { get }
    var supportsOnDeviceRecognition: Bool { get }
    /// Start capturing and recognising, on-device only. Results and errors
    /// arrive on the main actor; a result with `isFinal` ends the session.
    /// Idempotent: tears down any previous session first.
    func start(
        onResult: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void,
        onError: @escaping @MainActor (_ message: String) -> Void
    ) throws
    /// Stop capturing; the final result (or an error) follows.
    func finish()
    /// Abandon the session and tear down audio; nothing more is delivered.
    func cancel()
}

/// Where the hold came from, so the lost-release poll checks the right thing.
enum TalkSource: Sendable, Equatable { case key, button }

// MARK: - Push-to-talk

@MainActor
final class PushToTalk {
    static let unavailablePrefix = "Voice unavailable — type instead"
    static let maxSessionSeconds: TimeInterval = 60
    static let finalTimeoutSeconds: TimeInterval = 3

    private let onPartial: @MainActor (String) -> Void
    private let onFinal: @MainActor (String) -> Void
    private let onUnavailable: @MainActor (String) -> Void
    private let recognizer: any SpeechRecognizing
    private let authorization: any SpeechAuthorizing
    private let microphone: any MicrophoneAuthorizing
    private let now: @MainActor () -> TimeInterval
    private let isHeldProbe: @MainActor (TalkSource) -> Bool
    private let isSuspended: @MainActor () -> Bool
    private let pollInterval: Duration?
    private let releaseTail: Duration?

    /// Capturing right now.
    private(set) var isListening = false
    /// The talk key / mic button is held (may precede `isListening` while
    /// permission is being asked for).
    private(set) var isHeld = false
    /// A permission request is in flight; begin/end/begin must not double-start.
    private var permissionPending = false
    private var ended = false
    private var source: TalkSource = .button
    private var startedAt: TimeInterval = 0
    private var endedAt: TimeInterval = 0
    /// Bumped per session so late callbacks from an old session are dropped.
    private var session = 0
    private var poller: Task<Void, Never>?

    /// - Parameters:
    ///   - now: monotonic seconds (default `systemUptime`).
    ///   - isHeld: whether the hold is still physically down (fn flag from the
    ///     HID state for `.key`, left button for `.button`) — the lost-release poll.
    ///   - isSuspended: true while the agent injects input (nothing starts; a
    ///     running capture is cancelled).
    ///   - pollInterval / releaseTail: nil in tests (no timers; drive `tick()`).
    init(
        onPartial: @escaping @MainActor (String) -> Void,
        onFinal: @escaping @MainActor (String) -> Void,
        onUnavailable: @escaping @MainActor (String) -> Void = { _ in },
        recognizer: (any SpeechRecognizing)? = nil,
        authorization: (any SpeechAuthorizing)? = nil,
        microphone: (any MicrophoneAuthorizing)? = nil,
        now: (@MainActor () -> TimeInterval)? = nil,
        isHeld: (@MainActor (TalkSource) -> Bool)? = nil,
        isSuspended: @escaping @MainActor () -> Bool = { false },
        pollInterval: Duration? = .milliseconds(200),
        releaseTail: Duration? = .milliseconds(250)
    ) {
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onUnavailable = onUnavailable
        self.recognizer = recognizer ?? AppleSpeechRecognizer()
        self.authorization = authorization ?? AppleSpeechAuthorization()
        self.microphone = microphone ?? AppleMicrophoneAuthorization()
        self.now = now ?? { ProcessInfo.processInfo.systemUptime }
        self.isHeldProbe = isHeld ?? PushToTalk.physicalHold
        self.isSuspended = isSuspended
        self.pollInterval = pollInterval
        self.releaseTail = releaseTail
    }

    static func reason(_ detail: String) -> String { "\(unavailablePrefix) (\(detail))." }

    /// The real hold probe: fn from the HID system state, or the left mouse button.
    static func physicalHold(_ source: TalkSource) -> Bool {
        switch source {
        case .key: return CGEventSource.flagsState(.hidSystemState).contains(.maskSecondaryFn)
        case .button: return NSEvent.pressedMouseButtons & 1 != 0
        }
    }

    // MARK: Hold / release

    /// Talk key / mic button pressed (the caller has checked provenance).
    func begin(source: TalkSource = .button) {
        guard !isHeld, !isListening, !permissionPending, !isSuspended() else { return }
        isHeld = true
        self.source = source
        // On-device support first: never ask for permission we can't use (I6).
        guard recognizer.supportsOnDeviceRecognition else {
            return unavailable("on-device speech recognition isn't available for this language")
        }
        guard recognizer.isAvailable else {
            return unavailable("speech recognition isn't available right now")
        }
        checkSpeechPermission()
    }

    /// Talk key / mic button released: stop capturing (after a short tail so the
    /// last syllable isn't clipped); the final transcript follows.
    func end() {
        isHeld = false
        guard isListening, !ended else { return }
        ended = true
        endedAt = now()
        let current = session
        if let releaseTail {
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: releaseTail)
                guard let self, self.session == current, self.isListening else { return }
                self.recognizer.finish()
            }
        } else {
            recognizer.finish()
        }
    }

    /// Drop the current utterance; nothing is sent. Used for every abnormal end
    /// (stop, kill switch, panel hidden, button gone, suspended, timeouts, fn+key).
    func cancel() {
        isHeld = false
        permissionPending = false
        guard isListening else { return }
        session += 1
        isListening = false
        ended = false
        stopPolling()
        recognizer.cancel()
    }

    // MARK: Safety poll (I3)

    /// One safety check (every 200 ms while capturing; tests call it).
    func tick() {
        guard isListening else { return }
        if isSuspended() { return cancel() }
        let t = now()
        if t - startedAt > Self.maxSessionSeconds { return cancel() }
        if ended {
            if t - endedAt > Self.finalTimeoutSeconds { cancel() }
        } else if !isHeldProbe(source) {
            // The release was lost: the key / button is no longer down.
            cancel()
        }
    }

    private func startPolling() {
        stopPolling()
        guard let pollInterval else { return }
        poller = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: pollInterval)
                guard let self, !Task.isCancelled, self.isListening else { return }
                self.tick()
            }
        }
    }

    private func stopPolling() {
        poller?.cancel()
        poller = nil
    }

    // MARK: Permissions → start

    private func checkSpeechPermission() {
        switch authorization.status {
        case .authorized:
            checkMicrophonePermission()
        case .notDetermined:
            permissionPending = true
            authorization.request { [weak self] status in
                guard let self, self.permissionPending else { return }
                self.permissionPending = false
                if status == .authorized {
                    // Push-to-talk: only continue if still held.
                    if self.isHeld { self.checkMicrophonePermission() }
                } else {
                    self.unavailable("speech recognition permission was not granted")
                }
            }
        case .denied:
            unavailable("speech recognition is turned off for AI Agent in System Settings › Privacy & Security")
        case .restricted:
            unavailable("speech recognition is restricted on this Mac")
        }
    }

    private func checkMicrophonePermission() {
        switch microphone.status {
        case .authorized:
            startIfAllowed()
        case .notDetermined:
            permissionPending = true
            microphone.request { [weak self] status in
                guard let self, self.permissionPending else { return }
                self.permissionPending = false
                if status == .authorized {
                    if self.isHeld { self.startIfAllowed() }
                } else {
                    self.unavailable("microphone access was not granted")
                }
            }
        case .denied:
            unavailable("microphone access is turned off for AI Agent in System Settings › Privacy & Security")
        case .restricted:
            unavailable("microphone access is restricted on this Mac")
        }
    }

    private func startIfAllowed() {
        guard isHeld, !isListening, !permissionPending, !isSuspended() else { return }
        session += 1
        let current = session
        ended = false
        do {
            try recognizer.start(
                onResult: { [weak self] text, isFinal in
                    self?.received(text, isFinal: isFinal, session: current)
                },
                onError: { [weak self] _ in
                    self?.failed(session: current)
                }
            )
            isListening = true
            startedAt = now()
            startPolling()
        } catch {
            unavailable(error.localizedDescription)
        }
    }

    private func unavailable(_ detail: String) {
        isHeld = false
        onUnavailable(Self.reason(detail))
    }

    // MARK: Results

    private func received(_ text: String, isFinal: Bool, session current: Int) {
        guard current == session, isListening else { return }
        if isFinal {
            // The recognizer may finish on its own while still held: always tear down (I4).
            isListening = false
            ended = false
            stopPolling()
            recognizer.cancel()
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty { onFinal(trimmed) }
        } else {
            onPartial(text)
        }
    }

    /// Any recognition error ends the session and sends nothing: a partial is
    /// never promoted to a final.
    private func failed(session current: Int) {
        guard current == session, isListening else { return }
        cancel()
    }
}

// MARK: - Talk key (fn / Globe held alone)

enum PushToTalkKey {
    /// The talk key is down when fn / Globe is held with no other modifier
    /// (Caps Lock ignored), so fn+arrow, fn+F-keys etc. are not talking.
    static func isTalkKeyDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection(.deviceIndependentFlagsMask).subtracting(.capsLock)
        return relevant == .function
    }

    /// Starting the mic needs approval-strength provenance (Ruling 58):
    /// untagged, `.hidSystemState`, not posted by any process.
    static func isRealPress(_ event: NSEvent) -> Bool {
        LiveOverlayInputFilter.isApprovalEvent(event)
    }
}

/// Watches `flagsChanged` (and `keyDown` while fn is held) for the talk key.
/// Global key monitoring needs Accessibility; without it `onUnavailable`
/// says so and only the mic button works. **`stop()` is mandatory.**
@MainActor
final class PushToTalkKeyMonitor {
    static let needsAccessibilityReason = "Hold fn needs Accessibility — use the mic button"

    private let onPress: @MainActor () -> Void
    private let onRelease: @MainActor () -> Void
    private let onCancel: @MainActor () -> Void
    private let onUnavailable: @MainActor (String) -> Void
    private let isTrusted: @MainActor () -> Bool
    private let isSuspended: @MainActor () -> Bool
    private var monitors: [Any] = []
    private(set) var isDown = false
    /// fn+key happened: the utterance was cancelled; ignore fn until released.
    private(set) var isLatched = false

    init(
        onPress: @escaping @MainActor () -> Void,
        onRelease: @escaping @MainActor () -> Void,
        onCancel: @escaping @MainActor () -> Void = {},
        onUnavailable: @escaping @MainActor (String) -> Void = { _ in },
        isTrusted: @escaping @MainActor () -> Bool = { AXIsProcessTrusted() },
        isSuspended: @escaping @MainActor () -> Bool = { false }
    ) {
        self.onPress = onPress
        self.onRelease = onRelease
        self.onCancel = onCancel
        self.onUnavailable = onUnavailable
        self.isTrusted = isTrusted
        self.isSuspended = isSuspended
    }

    /// Global key monitoring needs Accessibility; say so if it's missing.
    func checkAccessibility() {
        if !isTrusted() { onUnavailable(Self.needsAccessibilityReason) }
    }

    func start() {
        guard monitors.isEmpty else { return }
        checkAccessibility()
        let mask: NSEvent.EventTypeMask = [.flagsChanged, .keyDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// Mandatory when the session ends; cancels a held utterance.
    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if isDown {
            isDown = false
            onCancel()
        }
        isLatched = false
    }

    /// One `flagsChanged` / `keyDown` event (tests feed constructed events).
    func handle(_ event: NSEvent) {
        if event.type == .keyDown {
            // fn + any key while talking: cancel and latch until fn is released (I2).
            guard isDown, !isLatched else { return }
            isLatched = true
            onCancel()
            return
        }
        guard event.type == .flagsChanged else { return }
        let down = PushToTalkKey.isTalkKeyDown(event.modifierFlags)
        if down {
            guard !isDown, !isLatched, !isSuspended(), PushToTalkKey.isRealPress(event) else { return }
            isDown = true
            onPress()
        } else {
            // Releasing is always honoured (it only ends capture).
            let wasLatched = isLatched
            isLatched = false
            guard isDown else { return }
            isDown = false
            if !wasLatched { onRelease() }
        }
    }
}

// MARK: - Audio tap (nonisolated: AVFoundation calls it on its realtime queue)

enum AudioTapInstaller {
    /// Installs a tap on bus 0 whose block is `@Sendable` and built here, in a
    /// nonisolated context — never inferred `@MainActor` (fix C1). On macOS 27+
    /// the throwing API surfaces errors (e.g. a double install) instead of crashing.
    nonisolated static func install(
        on node: AVAudioNode,
        bufferSize: AVAudioFrameCount,
        format: AVAudioFormat?,
        sink: @escaping @Sendable (AVAudioPCMBuffer) -> Void
    ) throws {
        let block: AVAudioNodeTapBlock = { @Sendable buffer, _ in sink(buffer) }
        if #available(macOS 27, *) {
            try node.__installTap(onBus: 0, bufferSize: bufferSize, format: format, error: (), block: block)
        } else {
            node.installTap(onBus: 0, bufferSize: bufferSize, format: format, block: block)
        }
    }

    /// A usable input format (I6): a real sample rate and at least one channel.
    nonisolated static func isUsable(sampleRate: Double, channelCount: AVAudioChannelCount) -> Bool {
        sampleRate > 0 && channelCount > 0
    }
}

// MARK: - Apple Speech

@MainActor
final class AppleSpeechAuthorization: SpeechAuthorizing {
    var status: SpeechAuthorization { Self.map(SFSpeechRecognizer.authorizationStatus()) }

    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void) {
        Self.requestOffMain { status in
            Task { @MainActor in completion(status) }
        }
    }

    /// The handler runs on Speech's queue: built here, nonisolated (fix C1).
    nonisolated static func requestOffMain(_ completion: @escaping @Sendable (SpeechAuthorization) -> Void) {
        SFSpeechRecognizer.requestAuthorization { @Sendable status in
            completion(map(status))
        }
    }

    nonisolated static func map(_ status: SFSpeechRecognizerAuthorizationStatus) -> SpeechAuthorization {
        switch status {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }
}

@MainActor
final class AppleMicrophoneAuthorization: MicrophoneAuthorizing {
    var status: SpeechAuthorization {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return .authorized
        case .denied: return .denied
        case .restricted: return .restricted
        case .notDetermined: return .notDetermined
        @unknown default: return .denied
        }
    }

    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void) {
        Self.requestOffMain { granted in
            Task { @MainActor in completion(granted ? .authorized : .denied) }
        }
    }

    nonisolated static func requestOffMain(_ completion: @escaping @Sendable (Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { @Sendable granted in completion(granted) }
    }
}

@MainActor
final class AppleSpeechRecognizer: SpeechRecognizing {
    private let recognizer: SFSpeechRecognizer?
    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var tapInstalled = false

    init(locale: Locale = .current) {
        recognizer = SFSpeechRecognizer(locale: locale)
    }

    var isAvailable: Bool { recognizer?.isAvailable ?? false }
    var supportsOnDeviceRecognition: Bool { recognizer?.supportsOnDeviceRecognition ?? false }

    /// The request every session uses: on-device only, partial results on.
    static func makeRequest() -> SFSpeechAudioBufferRecognitionRequest {
        let request = SFSpeechAudioBufferRecognitionRequest()
        request.requiresOnDeviceRecognition = true  // audio never leaves this Mac
        request.shouldReportPartialResults = true
        request.addsPunctuation = true
        return request
    }

    func start(
        onResult: @escaping @MainActor (String, Bool) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) throws {
        // Idempotent (I4): never two taps / two engines.
        cancel()
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            throw Self.error("on-device speech recognition isn't available")
        }
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard AudioTapInstaller.isUsable(sampleRate: format.sampleRate, channelCount: format.channelCount) else {
            throw Self.error("No microphone available")
        }
        let request = Self.makeRequest()
        try AudioTapInstaller.install(on: input, bufferSize: 1024, format: format,
                                      sink: Self.appendSink(for: request))
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            teardownAudio()
            throw Self.error("the microphone couldn't start (\(error.localizedDescription))")
        }
        self.request = request
        task = recognizer.recognitionTask(with: request, resultHandler: Self.resultHandler(
            onResult: onResult, onError: onError))
    }

    func finish() {
        teardownAudio()
        request?.endAudio()
    }

    func cancel() {
        task?.cancel()
        task = nil
        teardownAudio()
        request = nil
    }

    private func teardownAudio() {
        if engine.isRunning { engine.stop() }
        if tapInstalled {
            engine.inputNode.removeTap(onBus: 0)
            tapInstalled = false
        }
    }

    private static func error(_ message: String) -> NSError {
        NSError(domain: "PushToTalk", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }

    /// Appends buffers on the realtime queue; built nonisolated (fix C1).
    nonisolated static func appendSink(
        for request: SFSpeechAudioBufferRecognitionRequest
    ) -> @Sendable (AVAudioPCMBuffer) -> Void {
        nonisolated(unsafe) let sink = request
        return { @Sendable buffer in sink.append(buffer) }
    }

    /// Speech's result handler runs on its own queue; built nonisolated and
    /// hopping to the main actor (fix C1).
    nonisolated static func resultHandler(
        onResult: @escaping @MainActor (String, Bool) -> Void,
        onError: @escaping @MainActor (String) -> Void
    ) -> @Sendable (SFSpeechRecognitionResult?, Error?) -> Void {
        { @Sendable result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let message = error?.localizedDescription
            Task { @MainActor in
                if let text { onResult(text, isFinal) }
                if let message, !isFinal { onError(message) }
            }
        }
    }
}
#endif
