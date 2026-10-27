//
//  RenderProbe.swift
//  AIAgentUI
//
//  Session 4 (performance gate). Debug-only counters of view body evaluations, so a test
//  can prove one run's update re-evaluates only that run's card, plus the signposter the
//  gate measures frames with. Release builds compile the counters away.
//

import Foundation
import os

@MainActor
enum RenderProbe {
    static let signposter = OSSignposter(subsystem: "com.aiagent.ui", category: "Workspace")

    #if DEBUG
    private static var counts: [String: Int] = [:]

    static func count(_ kind: String, _ id: String) {
        counts["\(kind):\(id)", default: 0] += 1
    }

    static func value(_ kind: String, _ id: String) -> Int { counts["\(kind):\(id)"] ?? 0 }

    static func reset() { counts = [:] }
    #endif
}
