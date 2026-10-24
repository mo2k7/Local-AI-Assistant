import Foundation
import Testing
@testable import AIAgentApp

/// Answers inline (`result`) or holds the completion for the test to fire.
@MainActor
private final class FakeGateAuth: ApprovalOwnerAuthenticating {
    var result: Bool?
    private(set) var attempts = 0
    private(set) var cancels = 0
    private(set) var reasons: [String] = []
    private var held: (@MainActor (Bool) -> Void)?

    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        attempts += 1
        reasons.append(reason)
        if let result { completion(result) } else { held = completion }
    }

    func cancel() { cancels += 1 }

    func finish(_ ok: Bool) {
        let completion = held
        held = nil
        completion?(ok)
    }

    /// Fires a completion the gate has already abandoned.
    func finishStale(_ completion: @MainActor (Bool) -> Void, _ ok: Bool) { completion(ok) }

    var heldCompletion: (@MainActor (Bool) -> Void)? { held }
}

/// CONFLICTS.md C1: the caller decides; the gate authenticates whenever told
/// to, never otherwise, and never runs the action without success.
@Suite("T00 · TouchIDGate")
@MainActor
struct TouchIDGateTests {
    @Test("Required → calls the authenticator, runs the action only after success")
    func requiredRunsAfterSuccess() {
        let auth = FakeGateAuth()
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        var outcomes: [TouchIDGateModel.Outcome] = []

        gate.perform(requiresOwnerAuth: true, action: { ran += 1 }, onResult: { outcomes.append($0) })
        #expect(auth.attempts == 1)
        #expect(ran == 0)
        #expect(gate.phase == .authenticating)

        auth.finish(true)
        #expect(ran == 1)
        #expect(outcomes == [.authenticated])
        #expect(gate.phase == .idle)
    }

    @Test("Not required → never calls the authenticator, runs the action")
    func notRequiredSkipsAuth() {
        let auth = FakeGateAuth()
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        var outcomes: [TouchIDGateModel.Outcome] = []

        gate.perform(requiresOwnerAuth: false, action: { ran += 1 }, onResult: { outcomes.append($0) })
        #expect(auth.attempts == 0)
        #expect(ran == 1)
        #expect(outcomes == [.ranWithoutAuth])
    }

    @Test("Auth failure never runs the action")
    func failureDoesNotRun() {
        let auth = FakeGateAuth()
        auth.result = false
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        var outcomes: [TouchIDGateModel.Outcome] = []

        gate.perform(requiresOwnerAuth: true, action: { ran += 1 }, onResult: { outcomes.append($0) })
        #expect(auth.attempts == 1)
        #expect(ran == 0)
        #expect(outcomes == [.failed])
        #expect(gate.phase == .failed)
    }

    @Test("Cancel dismisses the prompt; a late success is dropped")
    func cancelDropsLateReply() {
        let auth = FakeGateAuth()
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        var outcomes: [TouchIDGateModel.Outcome] = []

        gate.perform(requiresOwnerAuth: true, action: { ran += 1 }, onResult: { outcomes.append($0) })
        let late = auth.heldCompletion
        gate.cancel()
        #expect(auth.cancels == 1)
        #expect(outcomes == [.cancelled])
        #expect(gate.phase == .failed)

        if let late { auth.finishStale(late, true) }
        #expect(ran == 0)
        #expect(outcomes == [.cancelled])
    }

    @Test("One prompt at a time: a second call while authenticating is ignored")
    func busyIgnored() {
        let auth = FakeGateAuth()
        let gate = TouchIDGateModel(authenticator: auth)
        var ran: [String] = []
        var outcomes: [TouchIDGateModel.Outcome] = []

        gate.perform(requiresOwnerAuth: true, action: { ran.append("first") })
        // Even a not-required call can't slip through while a prompt is up.
        gate.perform(requiresOwnerAuth: false, action: { ran.append("second") }, onResult: { outcomes.append($0) })
        #expect(auth.attempts == 1)
        #expect(ran.isEmpty)
        #expect(outcomes == [.ignoredBusy])

        auth.finish(true)
        #expect(ran == ["first"])
    }

    @Test("Each required call authenticates again (no reuse of an earlier success)")
    func everyCallAuthenticates() {
        let auth = FakeGateAuth()
        auth.result = true
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        gate.perform(requiresOwnerAuth: true, action: { ran += 1 })
        gate.perform(requiresOwnerAuth: true, action: { ran += 1 })
        #expect(auth.attempts == 2)
        #expect(ran == 2)
    }

    @Test("After a failure the next attempt can still succeed")
    func retryAfterFailure() {
        let auth = FakeGateAuth()
        auth.result = false
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        gate.perform(requiresOwnerAuth: true, action: { ran += 1 })
        #expect(ran == 0)
        auth.result = true
        gate.perform(requiresOwnerAuth: true, action: { ran += 1 })
        #expect(ran == 1)
        #expect(auth.attempts == 2)
    }

    @Test("The system prompt reason is fixed app copy")
    func reasonIsFixedCopy() {
        let auth = FakeGateAuth()
        auth.result = true
        let gate = TouchIDGateModel(authenticator: auth)
        gate.perform(requiresOwnerAuth: true, action: {})
        #expect(auth.reasons == [TouchIDGateModel.defaultReason])
        #expect(TouchIDGateModel.defaultReason == ApprovalCardModel.authReason)
    }

    @Test("reset() cancels a pending prompt and returns to idle")
    func resetCancels() {
        let auth = FakeGateAuth()
        let gate = TouchIDGateModel(authenticator: auth)
        var ran = 0
        gate.perform(requiresOwnerAuth: true, action: { ran += 1 })
        gate.reset()
        #expect(auth.cancels == 1)
        #expect(gate.phase == .idle)
        auth.finish(true)
        #expect(ran == 0)
    }
}

@Suite("T00 · RiskStyle and StatusDot")
struct RiskAndStatusTests {
    @Test("Risk is color + label + icon; unknown reads as high")
    func riskMapping() {
        #expect(RiskStyle(rawRisk: "low").level == .low)
        #expect(RiskStyle(rawRisk: "MEDIUM").level == .medium)
        #expect(RiskStyle(rawRisk: "high").level == .high)
        #expect(RiskStyle(rawRisk: "").level == .high)
        #expect(RiskStyle(rawRisk: "critical").level == .high)
        #expect(RiskStyle(ApprovalRisk.low).level == .low)

        #expect(RiskStyle(.low).label == "Low risk")
        #expect(RiskStyle(.medium).label == "Medium risk")
        #expect(RiskStyle(.high).label == "High risk")
        #expect(RiskStyle(.low).icon == .shield)
        #expect(RiskStyle(.medium).icon == .alert)
        #expect(RiskStyle(.high).icon == .finger)
        #expect(RiskStyle(.low).color == Theme.accent)
        #expect(RiskStyle(.medium).color == Theme.warning)
        #expect(RiskStyle(.high).color == Theme.danger)
        #expect(RiskStyle(.high).addsTouchID)
        #expect(!RiskStyle(.medium).addsTouchID)
    }

    @Test("Status dot tones from StepStatus raw values; only running breathes")
    func statusTones() {
        #expect(StatusDot.Tone(rawStatus: "running") == .running)
        #expect(StatusDot.Tone(rawStatus: "waiting") == .waiting)
        #expect(StatusDot.Tone(rawStatus: "ok") == .success)
        #expect(StatusDot.Tone(rawStatus: "warn") == .warning)
        #expect(StatusDot.Tone(rawStatus: "fail") == .failure)
        for idle in ["pending", "stopped", "denied", "notRun", "undone", "???"] {
            #expect(StatusDot.Tone(rawStatus: idle) == .idle)
        }
        #expect(StatusDot.Tone.running.breathes)
        #expect(!StatusDot.Tone.waiting.breathes)
        #expect(StatusDot(tone: .idle, size: 20).size == 8)
        #expect(StatusDot(tone: .idle, size: 2).size == 6)
    }

    @Test("Reduce Motion collapses every move to the 150 ms fade and stops loops")
    func reduceMotion() {
        #expect(Motion.resolved(Motion.rise, reduceMotion: true) == Motion.reducedFade)
        #expect(Motion.resolved(Motion.rise, reduceMotion: false) == Motion.rise)
        #expect(Motion.loop(Motion.crossFade, reduceMotion: true) == nil)
        #expect(Motion.fastDuration == 0.15)
        #expect(Motion.riseOffset == 4)
        #expect(Motion.popScale == 0.96)
        #expect(Motion.slideOffset == 28)
        #expect(Motion.pressScale == 0.98)
    }

    @Test("Toast hides after 5 s")
    func toastTiming() {
        #expect(Toast.autoHideAfter == .seconds(5))
        let a = ToastItem(text: "Saved.")
        let b = ToastItem(text: "Saved.")
        #expect(a != b)   // a new toast restarts the timer
    }
}
