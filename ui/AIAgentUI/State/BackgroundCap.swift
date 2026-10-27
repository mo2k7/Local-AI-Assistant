//
//  BackgroundCap.swift
//  AIAgentUI
//
//  Session 2 · The owner's cost cap per background task (the "routine budgets" pick): a run's
//  `budget.max_cost_usd`, checked before every model call; reaching it asks "Budget reached"
//  in the Inbox (docs/skills-inbox-protocol.md §2.1). Run in Background starts a task with the
//  remembered new-task cap; the Inbox's Running group changes a task's cap with `run.budget`.
//

import Foundation

enum BackgroundCap {
    struct Choice: Identifiable, Hashable {
        let usd: Double?
        var id: String { BackgroundCap.label(usd) }
    }

    /// The presets, in menu order (`nil`: no cap).
    static let amounts: [Double?] = [nil, 0.25, 0.5, 1, 2, 5]
    static var choices: [Choice] { amounts.map(Choice.init) }

    /// "No Cap", whole dollars as "$1", anything else with cents ("$0.50").
    static func label(_ usd: Double?) -> String {
        guard let usd else { return "No Cap" }
        return usd == usd.rounded() ? "$\(Int(usd))" : String(format: "$%.2f", usd)
    }

    /// "$0.12 of $0.50", or "$0.12 spent" without a cap.
    static func spend(cost: Double, cap: Double?) -> String {
        let spent = String(format: "$%.2f", cost)
        return cap.map { "\(spent) of \(label($0))" } ?? "\(spent) spent"
    }

    /// The caps a running task can take: No Cap, its current cap, and every preset above what it
    /// has already spent (a cap below the spend would stop it at once).
    static func choices(spent: Double, current: Double?) -> [Choice] {
        var values = Set(amounts.compactMap { $0 }.filter { $0 > spent })
        if let current { values.insert(current) }
        return [Choice(usd: nil)] + values.sorted().map { Choice(usd: $0) }
    }

    /// `budget` with only its cost cap changed: the token and time caps stay as they were.
    static func budget(_ budget: RunBudget, cap usd: Double?) -> RunBudget {
        var changed = budget
        changed.maxCostUSD = usd
        return changed
    }
}

/// The cap new background tasks start with (Inbox › Cap for new background tasks).
@MainActor
final class BackgroundCapStore: ObservableObject {
    static let shared = BackgroundCapStore()
    static let key = "background.newTaskCapUSD"

    private let defaults: UserDefaults

    /// Only a preset is kept; anything else stored under the key reads as no cap.
    @Published var cap: Double? {
        didSet {
            if let cap { defaults.set(cap, forKey: Self.key) } else { defaults.removeObject(forKey: Self.key) }
        }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        let stored = defaults.object(forKey: Self.key) as? Double
        cap = stored.flatMap { value in BackgroundCap.amounts.contains(value) ? value : nil }
    }
}
