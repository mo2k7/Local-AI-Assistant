import Foundation
import Testing
@testable import AIAgentApp

@Test func decodesClickWithDefaults() {
    let a = ComputerAction.decode(["type": "click", "x": 100, "y": 220])
    #expect(a == .click(x: 100, y: 220, button: .left, count: 1))
}

@Test func decodesDoubleRightClick() {
    let a = ComputerAction.decode(["type": "click", "x": 5, "y": 6, "button": "right", "count": 2])
    #expect(a == .click(x: 5, y: 6, button: .right, count: 2))
}

@Test func decodesTypeTextWithEnter() {
    let a = ComputerAction.decode(["type": "type_text", "x": 10, "y": 20, "text": "hi", "press_enter": true])
    #expect(a == .typeText(x: 10, y: 20, text: "hi", pressEnter: true))
}

@Test func decodesRunShellAndOpenApp() {
    #expect(ComputerAction.decode(["type": "run_shell", "command": "ls"]) == .runShell(command: "ls"))
    #expect(ComputerAction.decode(["type": "open_app", "name": "Safari"]) == .openApp(name: "Safari"))
}

@Test func returnsNilForUnknownOrMissingFields() {
    #expect(ComputerAction.decode(["type": "frobnicate"]) == nil)
    #expect(ComputerAction.decode(["type": "click", "x": 1]) == nil)   // missing y
}
