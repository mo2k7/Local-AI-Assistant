import Foundation
import Testing
@testable import AIAgentApp

@Test func stepWithActionBecomesActing() {
    let s = PresenceState.from(action: "step", payload: [
        "text": "Clicking Compose",
        "action": ["type": "click", "x": 120, "y": 240],
        "high_stakes": false,
    ])
    #expect(s == .acting(x: 120, y: 240, caption: "Clicking Compose"))
}

@Test func highStakesStepEscalates() {
    let s = PresenceState.from(action: "step", payload: [
        "text": "Sending email",
        "action": ["type": "run_shell", "command": "mail"],
        "high_stakes": true,
    ])
    if case let .highStakes(_, _, caption, hint) = s {
        #expect(caption == "Sending email"); #expect(hint.contains("Esc"))
    } else { Issue.record("expected highStakes") }
}

@Test func doneEventIsDone() {
    #expect(PresenceState.from(action: "done", payload: [:]) == .done)
}
