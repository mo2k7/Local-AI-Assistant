//
//  StopConfirmButton.swift
//  AIAgentUI
//
//  Session 4. Stop asks first: the owner stopped an agent by accident right after steering
//  it, with Stop beside Steer. The card keeps the picked equal Steer / Stop buttons; Stop
//  opens "Stop “<task>”?" with equal Keep Running / Stop Agent buttons, and Esc keeps it
//  running.
//

import Observation
import SwiftUI

@MainActor
@Observable
final class StopConfirmation {
    private(set) var isPresented = false
    let task: String
    @ObservationIgnored private let onStop: @MainActor () -> Void

    init(task: String, onStop: @escaping @MainActor () -> Void) {
        self.task = task
        self.onStop = onStop
    }

    var title: String { "Stop “\(task)”?" }

    func request() { isPresented = true }

    func cancel() { isPresented = false }

    func confirm() {
        guard isPresented else { return }
        isPresented = false
        onStop()
    }

    /// For the popover binding.
    func setPresented(_ presented: Bool) { isPresented = presented }
}

struct StopConfirmButton: View {
    let task: String
    var fill = true
    let onStop: @MainActor () -> Void

    @State private var confirmation: StopConfirmation?

    var body: some View {
        let model = confirmation ?? StopConfirmation(task: task, onStop: onStop)
        Button { model.request(); confirmation = model } label: { Label("Stop", systemImage: "stop.fill") }
            .buttonStyle(WorkspaceButtonStyle(kind: .danger, fill: fill))
            .help("Stop this agent (asks first)")
            .popover(isPresented: Binding(get: { confirmation?.isPresented == true },
                                          set: { confirmation?.setPresented($0) }), arrowEdge: .bottom) {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: model.title)
                        .font(Theme.Fonts.sheetTitle)
                        .foregroundStyle(Theme.fg1)
                        .lineLimit(2)
                    Text("The step it's on stops now. What it already did is kept.")
                        .font(Theme.Fonts.secondaryBody)
                        .foregroundStyle(Theme.fg2)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack(spacing: 8) {
                        Button("Keep Running") { model.cancel() }
                            .buttonStyle(WorkspaceButtonStyle(small: false))
                            .keyboardShortcut(.cancelAction)
                        Button("Stop Agent") { model.confirm() }
                            .buttonStyle(WorkspaceButtonStyle(kind: .danger, small: false))
                    }
                }
                .padding(Theme.Spacing.l)
                .frame(width: 280)
            }
    }
}
