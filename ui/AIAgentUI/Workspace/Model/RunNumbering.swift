//
//  RunNumbering.swift
//  AIAgentUI
//
//  Session 4. ⌘1…⌘9 address live runs by number. A run gets the lowest free number when it
//  is admitted and keeps it while it is Queued, Working or Needs You, whatever column it
//  moves to; it gives the number back when it ends (owner decision 2026-10-26).
//

import Foundation

struct RunNumbering: Equatable, Sendable {
    static let maxNumber = 9

    private var numbers: [String: Int] = [:]

    /// `live`: every live run id in admission order. Ended or removed runs lose their number;
    /// unnumbered live runs take the lowest free numbers in that order.
    mutating func reconcile(live: [String]) {
        let liveSet = Set(live)
        numbers = numbers.filter { liveSet.contains($0.key) }
        var used = Set(numbers.values)
        for id in live where numbers[id] == nil {
            guard let free = (1...Self.maxNumber).first(where: { !used.contains($0) }) else { break }
            numbers[id] = free
            used.insert(free)
        }
    }

    func number(for id: String) -> Int? { numbers[id] }

    func run(forNumber number: Int) -> String? {
        numbers.first { $0.value == number }?.key
    }
}
