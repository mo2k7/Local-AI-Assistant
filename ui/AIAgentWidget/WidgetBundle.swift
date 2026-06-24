//
//  WidgetBundle.swift
//  AIAgentWidget
//
//  Entry point for the AI Agent widget extension.
//  Registers all widget types: Live Activity, Home Screen,
//  Lock Screen, and Control Center.
//

import WidgetKit
import SwiftUI

@main
struct AIAgentWidgetBundle: WidgetBundle {
    var body: some Widget {
        AgentLiveActivityWidget()
        AgentHomeScreenWidget()
        AgentLockScreenWidget()
        AgentControlWidget()
    }
}
