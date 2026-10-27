import Testing
@testable import AIAgentApp

@Suite("Stop confirmation")
@MainActor
struct StopConfirmationTests {
    @Test func askingDoesNotStop() {
        var stops = 0
        let confirm = StopConfirmation(task: "Compare M4 laptop prices") { stops += 1 }
        confirm.request()
        #expect(confirm.isPresented)
        #expect(stops == 0)
        #expect(confirm.title == "Stop “Compare M4 laptop prices”?")
    }

    @Test func confirmingStopsOnce() {
        var stops = 0
        let confirm = StopConfirmation(task: "x") { stops += 1 }
        confirm.request()
        confirm.confirm()
        confirm.confirm()
        #expect(stops == 1)
        #expect(!confirm.isPresented)
    }

    @Test func keepRunningCancels() {
        var stops = 0
        let confirm = StopConfirmation(task: "x") { stops += 1 }
        confirm.request()
        confirm.cancel()
        #expect(stops == 0)
        #expect(!confirm.isPresented)
    }
}
