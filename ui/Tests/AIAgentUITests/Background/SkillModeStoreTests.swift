import Foundation
import Testing
@testable import AIAgentApp

@MainActor
@Suite struct SkillModeStoreTests {
    @Test func defaultsToAssistantAndRemembersPerChat() throws {
        let defaults = try #require(UserDefaults(suiteName: "SkillModeStoreTests-\(UUID().uuidString)"))
        let store = SkillModeStore(defaults: defaults)
        #expect(store.mode(for: "session-a") == .assistant)
        #expect(store.mode(for: nil) == .assistant)
        store.set(.code, for: "session-a")
        #expect(store.mode(for: "session-a") == .code)
        #expect(store.mode(for: "session-b") == .assistant)
        #expect(SkillModeStore(defaults: defaults).mode(for: "session-a") == .code)
        defaults.set("chat", forKey: "skillMode.session-c")
        #expect(store.mode(for: "session-c") == .assistant)
    }

    @Test func promptCarriesTheChatSkillMode() throws {
        let json = try #require(PromptRequest(text: "x", model: "m", skillMode: "code").toJSONString())
        #expect(json.contains("\"skill_mode\":\"code\""))
        let plain = try #require(PromptRequest(text: "x", model: "m").toJSONString())
        #expect(!plain.contains("skill_mode"))
    }

    @Test func labelsAndOrder() {
        #expect(SkillMode.allCases.map(\.label) == ["Code", "Research", "Assistant"])
        #expect(SkillMode.allCases.map(\.rawValue) == ["code", "research", "assistant"])
    }
}
