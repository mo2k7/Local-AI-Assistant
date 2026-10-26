import Foundation

/// Counts reported by the host for one completed prompt. Missing counters remain unknown.
struct ResultUsage: Decodable, Equatable, Sendable {
    let model: String?
    let models: [String]?
    let tokensIn: Int?
    let tokensOut: Int?
    let tokensThinking: Int?
    let modelCalls: Int?
    let callsReported: Int?
    let durationMs: Int?
    let mode: AgentMode?
    let deepThink: Bool?
    let stepsRun: Int?
    let stepsTotal: Int?

    var duration: TimeInterval? { durationMs.map { Double($0) / 1000 } }

    enum CodingKeys: String, CodingKey {
        case model, models, mode
        case tokensIn = "tokens_in", tokensOut = "tokens_out", tokensThinking = "tokens_thinking"
        case modelCalls = "model_calls", callsReported = "calls_reported", durationMs = "duration_ms"
        case deepThink = "deep_think", stepsRun = "steps_run", stepsTotal = "steps_total"
    }

    var timelineLine: String? {
        let counts = [tokensIn, tokensOut, tokensThinking].compactMap { $0 }.filter { $0 >= 0 }
        var total = 0
        for count in counts {
            let addition = total.addingReportingOverflow(count)
            guard !addition.overflow else { return model }
            total = addition.partialValue
        }
        let complete = counts.count == 3
        let tokens = counts.isEmpty ? nil : "\(total.formatted()) \(complete ? "tokens" : "reported tokens")"
        let label = model?.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = [tokens, label?.isEmpty == false ? label : nil].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
