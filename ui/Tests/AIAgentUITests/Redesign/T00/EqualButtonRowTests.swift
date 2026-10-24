import Foundation
import Testing
@testable import AIAgentApp

/// Shared rule 1: equal weight, no default button, Return does nothing, Esc = Deny.
@Suite("T00 · EqualButtonRow")
@MainActor
struct EqualButtonRowTests {
    private func items() -> [EqualButtonRow.Item] {
        [
            .init(id: "deny", title: "Deny", role: .deny) {},
            .init(id: "once", title: "Allow Once") {},
            .init(id: "always", title: "Always Allow") {},
        ]
    }

    @Test("No item is ever bound to Return (no default action)")
    func noDefaultAction() {
        let items = items()
        for escape in [true, false] {
            for item in items {
                switch EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: escape) {
                case .cancelAction:
                    // The only possible binding is Esc, and only on the deny item.
                    #expect(item.role == .deny)
                case nil:
                    break
                }
            }
        }
    }

    @Test("Esc maps to the deny item only")
    func escapeIsDeny() {
        let items = items()
        let bound = items.filter { EqualButtonRow.keyBinding(for: $0, in: items, escapeTriggersDeny: true) == .cancelAction }
        #expect(bound.map(\.id) == ["deny"])
    }

    @Test("Allow items are never key-bound")
    func allowNeverBound() {
        let items = items()
        for item in items where item.role == .neutral {
            #expect(EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: true) == nil)
        }
    }

    @Test("Esc can be switched off (e.g. while a field consumes it)")
    func escapeOff() {
        let items = items()
        for item in items {
            #expect(EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: false) == nil)
        }
    }

    @Test("Only the first deny item gets Esc")
    func singleEscape() {
        let items: [EqualButtonRow.Item] = [
            .init(id: "cancel", title: "Cancel", role: .deny) {},
            .init(id: "deny2", title: "Deny", role: .deny) {},
        ]
        #expect(EqualButtonRow.keyBinding(for: items[0], in: items, escapeTriggersDeny: true) == .cancelAction)
        #expect(EqualButtonRow.keyBinding(for: items[1], in: items, escapeTriggersDeny: true) == nil)
    }

    @Test("Buttons are not focusable unless the caller opts in")
    func focusDefaultsOff() {
        let row = EqualButtonRow(items())
        #expect(row.allowsKeyboardActivation == false)
        for item in row.items {
            #expect(EqualButtonRow.isFocusable(item, allowsKeyboardActivation: row.allowsKeyboardActivation) == false)
        }
        let optedIn = EqualButtonRow(items(), allowsKeyboardActivation: true)
        #expect(EqualButtonRow.isFocusable(optedIn.items[1], allowsKeyboardActivation: optedIn.allowsKeyboardActivation))
    }

    @Test("Default anatomy: height 28, radius 7, Esc on")
    func defaults() {
        let row = EqualButtonRow(items())
        #expect(row.height == 28)
        #expect(row.cornerRadius == 7)
        #expect(row.escapeTriggersDeny)
    }

    @Test("Items carry their own action")
    func actionsRoute() {
        var ran: [String] = []
        let items: [EqualButtonRow.Item] = [
            .init(id: "deny", title: "Deny", role: .deny) { ran.append("deny") },
            .init(id: "once", title: "Allow Once") { ran.append("once") },
        ]
        items[0].action()
        #expect(ran == ["deny"])
    }
}

@Suite("T00 · SegmentedPill")
struct SegmentedPillTests {
    @Test("A disabled segment can't be chosen")
    func disabledSegment() {
        let allow = SegmentedPill<String>.Segment("allow", title: "Allow", isDisabled: true,
                                                  help: "High-risk actions always ask with Touch ID")
        let ask = SegmentedPill<String>.Segment("ask", title: "Ask First")
        #expect(SegmentedPill.select(allow, current: "ask") == "ask")
        #expect(SegmentedPill.select(ask, current: "never") == "ask")
    }
}
