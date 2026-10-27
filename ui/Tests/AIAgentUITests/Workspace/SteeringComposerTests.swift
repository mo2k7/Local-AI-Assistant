#if os(macOS)
import SwiftUI
import Testing
@testable import AIAgentApp

@Suite("Steering composer")
@MainActor
struct SteeringComposerTests {
    private let live = SteerTargetInfo(id: "r2", task: "Compare M4 laptop prices", isLive: true, stepLabel: "Step 3")
    private let ended = SteerTargetInfo(id: "r8", task: "Draft release notes v2.3", isLive: false, stepLabel: "Finished")

    private func controller(_ target: SteerTargetInfo?, draft: String) -> SteeringController {
        let c = SteeringController(sender: PreviewSteerSender())
        c.select(target)
        c.draft = draft
        return c
    }

    @Test func noTargetStartsRuns() {
        #expect(ComposerButtons.of(controller(nil, draft: "")) == ComposerButtons(mode: .newRun, primaryEnabled: false,
                                                                                  queueEnabled: false, interruptEnabled: false, pinEnabled: false))
        #expect(ComposerButtons.of(controller(nil, draft: "Find the bug")).primaryEnabled)
    }

    @Test func liveTargetBlankDraftOnlyInterrupts() {
        #expect(ComposerButtons.of(controller(live, draft: " ")) == ComposerButtons(mode: .steer, primaryEnabled: false,
                                                                                  queueEnabled: false, interruptEnabled: true, pinEnabled: false))
    }

    @Test func liveTargetWithDraftEnablesAll() {
        #expect(ComposerButtons.of(controller(live, draft: "Prefer refurbished")) == ComposerButtons(
            mode: .steer, primaryEnabled: true, queueEnabled: true, interruptEnabled: true, pinEnabled: true))
    }

    @Test func endedTargetFollowsUp() {
        let buttons = ComposerButtons.of(controller(ended, draft: "Add a changelog link"))
        #expect(buttons.mode == .followUp)
        #expect(buttons.primaryEnabled)
        #expect(!buttons.interruptEnabled)
        #expect(!buttons.pinEnabled)
    }

    @Test func primaryTitles() {
        #expect(ComposerButtons.Mode.newRun.primaryTitle == "Start Run")
        #expect(ComposerButtons.Mode.steer.primaryTitle == "Steer at Next Step")
        #expect(ComposerButtons.Mode.followUp.primaryTitle == "Start Follow-Up")
    }

    @Test func composerRendersEveryState() throws {
        for (name, c) in [("composer-new", controller(nil, draft: "")),
                          ("composer-steer", controller(live, draft: "Prefer refurbished")),
                          ("composer-followup", controller(ended, draft: ""))] {
            let shots = WorkspaceRender.allModes(
                SteeringComposerView(controller: c, onOptions: {}).frame(width: 640), name: name)
            let light = try #require(shots.light, "\(name)")
            let dark = try #require(shots.dark, "\(name)")
            #expect(shots.reduce != nil)
            #expect(light.width == 640)
            #expect(WorkspaceRender.meanLuminance(dark) < WorkspaceRender.meanLuminance(light), "\(name)")
        }
    }
}
#endif
