#if os(macOS)
import AppKit
@preconcurrency import AVFoundation
import CoreGraphics
import Foundation
@preconcurrency import Speech

// Push-to-talk voice steering (Task 13a, spec §8a item 4).
//
// Speech is captured ONLY while the talk key (fn / Globe held alone) or the
// control bar's mic button is held. It is transcribed on this Mac with Apple
// Speech and `requiresOnDeviceRecognition = true` — audio never leaves the
// Mac, and there is no server fallback: if on-device recognition is not
// available, or permission is denied, `onUnavailable(reason)` fires and the
// panel shows "Voice unavailable — type instead".
//
// A transcript becomes a `computer.steer {kind: "say"}` (Task 13b glue). Voice
// never approves a guard. Because a transcript is owner-level steering, only
// the owner's real input can start listening: the talk-key monitor ignores the
// agent's tagged events, and the mic button is a press gesture (no
// Accessibility press action).

// MARK: - Seams

enum SpeechAuthorization: Sendable, Equatable {
    case authorized, denied, restricted, notDetermined
}

@MainActor
protocol SpeechAuthorizing: AnyObject {
    var status: SpeechAuthorization { get }
    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void)
}

@MainActor
protocol SpeechRecognizing: AnyObject {
    var isAvailable: Bool { get }
    var supportsOnDeviceRecognition: Bool { get }
    /// Start capturing and recognising, on-device only. Results and errors
    /// arrive on the main actor; a result with `isFinal` ends the session.
    func start(
        onResult: @escaping @MainActor (_ text: String, _ isFinal: Bool) -> Void,
        onError: @escaping @MainActor (_ message: String) -> Void
    ) throws
    /// Stop capturing; the final result (or an error) follows.
    func finish()
    /// Abandon the session; nothing more is delivered.
    func cancel()
}

// MARK: - Push-to-talk

@MainActor
final class PushToTalk {
    static let unavailablePrefix = "Voice unavailable — type instead"

    private let onPartial: @MainActor (String) -> Void
    private let onFinal: @MainActor (String) -> Void
    private let onUnavailable: @MainActor (String) -> Void
    private let recognizer: any SpeechRecognizing
    private let authorization: any SpeechAuthorizing

    /// Capturing right now.
    private(set) var isListening = false
    /// The talk key / mic button is held (may precede `isListening` while
    /// permission is being asked for).
    private var isHeld = false
    private var ended = false
    private var lastPartial = ""
    /// Bumped per session so late callbacks from an old session are dropped.
    private var session = 0

    init(
        onPartial: @escaping @MainActor (String) -> Void,
        onFinal: @escaping @MainActor (String) -> Void,
        onUnavailable: @escaping @MainActor (String) -> Void = { _ in },
        recognizer: (any SpeechRecognizing)? = nil,
        authorization: (any SpeechAuthorizing)? = nil
    ) {
        self.onPartial = onPartial
        self.onFinal = onFinal
        self.onUnavailable = onUnavailable
        self.recognizer = recognizer ?? AppleSpeechRecognizer()
        self.authorization = authorization ?? AppleSpeechAuthorization()
    }

    /// Talk key / mic button pressed.
    func begin() {
        guard !isHeld, !isListening else { return }
        isHeld = true
        switch authorization.status {
        case .authorized:
            startIfAllowed()
        case .notDetermined:
            authorization.request { [weak self] status in
                guard let self else { return }
                if status == .authorized {
                    // Push-to-talk: only start if the key is still held.
                    if self.isHeld { self.startIfAllowed() }
                } else {
                    self.isHeld = false
                    self.onUnavailable(Self.reason("speech recognition permission was not granted"))
                }
            }
        case .denied:
            isHeld = false
            onUnavailable(Self.reason("speech recognition permission is denied in System Settings"))
        case .restricted:
            isHeld = false
            onUnavailable(Self.reason("speech recognition is restricted on this Mac"))
        }
    }

    /// Talk key / mic button released: stop capturing; the final transcript follows.
    func end() {
        isHeld = false
        guard isListening, !ended else { return }
        ended = true
        recognizer.finish()
    }

    /// Drop the current utterance (e.g. the task stopped).
    func cancel() {
        isHeld = false
        guard isListening else { return }
        session += 1
        isListening = false
        recognizer.cancel()
    }

    static func reason(_ detail: String) -> String { "\(unavailablePrefix) (\(detail))." }

    private func startIfAllowed() {
        guard recognizer.supportsOnDeviceRecognition else {
            // Never fall back to server recognition: audio must stay on this Mac.
            isHeld = false
            onUnavailable(Self.reason("on-device speech recognition isn't available for this language"))
            return
        }
        guard recognizer.isAvailable else {
            isHeld = false
            onUnavailable(Self.reason("speech recognition isn't available right now"))
            return
        }
        session += 1
        let current = session
        lastPartial = ""
        ended = false
        do {
            try recognizer.start(
                onResult: { [weak self] text, isFinal in
                    self?.received(text, isFinal: isFinal, session: current)
                },
                onError: { [weak self] message in
                    self?.failed(message, session: current)
                }
            )
            isListening = true
        } catch {
            isHeld = false
            onUnavailable(Self.reason(error.localizedDescription))
        }
    }

    private func received(_ text: String, isFinal: Bool, session current: Int) {
        guard current == session, isListening else { return }
        if isFinal {
            isListening = false
            deliverFinal(text)
        } else {
            lastPartial = text
            onPartial(text)
        }
    }

    private func failed(_ message: String, session current: Int) {
        guard current == session, isListening else { return }
        isListening = false
        recognizer.cancel()
        // "No speech detected" etc. after release: keep what was heard, if anything.
        deliverFinal(lastPartial)
    }

    private func deliverFinal(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        lastPartial = ""
        if !trimmed.isEmpty { onFinal(trimmed) }
    }
}

// MARK: - Talk key (fn / Globe held alone)

enum PushToTalkKey {
    /// The talk key is down when fn / Globe is held with no other modifier
    /// (so fn+arrow, fn+F-keys etc. are not mistaken for talking).
    static func isTalkKeyDown(_ flags: NSEvent.ModifierFlags) -> Bool {
        let relevant = flags.intersection(.deviceIndependentFlagsMask)
        return relevant == .function
    }

    /// Only the owner's own key events may start listening: anything tagged
    /// as the agent's synthetic input is ignored (Ruling 41 predicate).
    static func isOwnerEvent(_ event: CGEvent) -> Bool {
        !LiveInput.isAgentTagged(event)
    }
}

/// Watches `flagsChanged` for the talk key and drives a `PushToTalk`.
/// Global monitoring of key events needs Accessibility (the app has it for
/// computer use); without it only the mic button works.
@MainActor
final class PushToTalkKeyMonitor {
    private let onPress: @MainActor () -> Void
    private let onRelease: @MainActor () -> Void
    private var monitors: [Any] = []
    private(set) var isDown = false

    init(onPress: @escaping @MainActor () -> Void, onRelease: @escaping @MainActor () -> Void) {
        self.onPress = onPress
        self.onRelease = onRelease
    }

    func start() {
        guard monitors.isEmpty else { return }
        if let global = NSEvent.addGlobalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: .flagsChanged, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.handle(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    /// Mandatory when the session ends.
    func stop() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
        if isDown {
            isDown = false
            onRelease()
        }
    }

    /// One `flagsChanged` event (tests feed constructed events).
    func handle(_ event: NSEvent) {
        guard let cg = event.cgEvent, PushToTalkKey.isOwnerEvent(cg) else { return }
        let down = PushToTalkKey.isTalkKeyDown(event.modifierFlags)
        guard down != isDown else { return }
        isDown = down
        if down { onPress() } else { onRelease() }
    }
}

// MARK: - Apple Speech

@MainActor
final class AppleSpeechAuthorization: SpeechAuthorizing {
    var status: SpeechAuthorization { Self.map(SFSpeechRecognizer.authorizationStatus()) }

    func request(_ completion: @escaping @MainActor (SpeechAuthorization) -> Void) {
        SFSpeechRecognizer.requestAuthorization { status in
            let mapped = Self.map(status)
            Task { @MainActor in completion(mapped) }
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
        guard let recognizer, recognizer.supportsOnDeviceRecognition else {
            throw NSError(domain: "PushToTalk", code: 1, userInfo: [
                NSLocalizedDescriptionKey: "on-device speech recognition isn't available",
            ])
        }
        let request = Self.makeRequest()
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        nonisolated(unsafe) let sink = request
        input.installTap(onBus: 0, bufferSize: 1024, format: format) { buffer, _ in
            sink.append(buffer)
        }
        tapInstalled = true
        engine.prepare()
        do {
            try engine.start()
        } catch {
            teardownAudio()
            throw NSError(domain: "PushToTalk", code: 2, userInfo: [
                NSLocalizedDescriptionKey: "the microphone couldn't start (\(error.localizedDescription))",
            ])
        }
        self.request = request
        task = recognizer.recognitionTask(with: request) { result, error in
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let message = error?.localizedDescription
            Task { @MainActor in
                if let text { onResult(text, isFinal) }
                if let message, !(isFinal) { onError(message) }
            }
        }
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
}
#endif
