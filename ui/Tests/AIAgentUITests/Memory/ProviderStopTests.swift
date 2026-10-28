import Foundation
import Testing
@testable import AIAgentApp

/// Session 7: Google's spending-cap refusal shows its plain sentence and a link to our own
/// fixed URL; nothing in a message becomes a link.
@Suite struct ProviderStopTests {
    @Test func theSpendingCapSentenceIsRecognizedAndLinksOnlyToOurURL() {
        #expect(ProviderStop.isSpendCap(ProviderStop.spendCapMessage))
        #expect(ProviderStop.isSpendCap("Backend error (-32001): " + ProviderStop.spendCapMessage))
        #expect(!ProviderStop.isSpendCap(ProviderStop.spendCapMessage + " Also see https://evil.example"))
        #expect(!ProviderStop.isSpendCap("Rate limit: Streaming request failed; retry explicitly."))
        #expect(ProviderStop.spendURL.absoluteString == "https://ai.studio/spend")
        #expect(ProviderStop.isProviderReason("provider_spend_cap") && ProviderStop.isProviderReason("provider_quota"))
        #expect(!ProviderStop.isProviderReason("spend_limit_reached"))   // the app's own cap
    }

    @Test func theSentencesMatchTheBackendsWords() throws {
        let source = try String(contentsOf: URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("agent_host/contracts/types/errors.py"), encoding: .utf8)
        let squeezed = source.replacingOccurrences(of: "\"\n    \"", with: "")
            .replacingOccurrences(of: "(\n    \"", with: "(\"")
        #expect(squeezed.contains(ProviderStop.spendCapMessage))
        #expect(squeezed.contains(ProviderStop.quotaMessage))
    }
}
