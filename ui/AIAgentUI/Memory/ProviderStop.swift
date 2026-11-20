//
//  ProviderStop.swift
//  AIAgentUI
//
//  Session 7 (owner-reported 2026-10-27): Google's own refusals, told apart from a brief rate
//  limit and from the app's daily cap. The backend sends these exact sentences (with
//  `data.reason` `provider_spend_cap` / `provider_quota`); the app shows them without the
//  "Backend error (code):" prefix, and the spending cap gets a link to our own fixed https
//  URL. Nothing here ever turns text from a message into a link.
//

import Foundation

enum ProviderStop {
    /// Verbatim from `agent_host/contracts/types/errors.py` (`PROVIDER_SPEND_CAP_MESSAGE`).
    static let spendCapMessage = "Google stopped this request: your AI Studio project reached its monthly spending cap. Raise it at ai.studio/spend, then send again."
    /// Verbatim from `PROVIDER_QUOTA_MESSAGE`.
    static let quotaMessage = "Google stopped this request: this project's quota for the model is used up for now (a daily or plan limit, not a brief rate limit). Check your plan in AI Studio, or choose another model."
    static let spendLinkTitle = "Open AI Studio Spending"
    /// Ours, fixed: never taken from the error text.
    static let spendURL = URL(string: "https://ai.studio/spend")!

    static func isProviderReason(_ reason: String?) -> Bool {
        reason == "provider_spend_cap" || reason == "provider_quota"
    }

    /// The backend's spending-cap sentence, as the whole message (a prefix from an older path
    /// is allowed; anything after it is not).
    static func isSpendCap(_ message: String) -> Bool {
        message.trimmingCharacters(in: .whitespacesAndNewlines).hasSuffix(spendCapMessage)
    }
}
