import Foundation
import SwiftUI
import Testing
@testable import AIAgentApp
#if canImport(AppKit)
import AppKit
#endif

// T13-QA · foundations/shared-rules.md interaction constants, checked across surfaces as
// behaviour (models, pure layout rules and rendered pixels), adapted to the repo's rulings in
// handoff/status/CONFLICTS.md:
//   C1/C28 owner auth is the union of high risk and the host's `requiresOwnerAuth`;
//   C3/C16 the host owns the timeout (no UI timer decides; timedOut only comes from the host);
//   C5 any owner input takes over (no 24 px threshold);
//   C14 settings only tighten without auth; C17 Always Allow only when offered;
//   C19 decision buttons are not keyboard-focusable, Esc = Deny, Return unbound.

// MARK: - Fakes

@MainActor
private final class QAResponder: ApprovalResponding {
    struct Sent: Equatable { let decision: String; let ownerAuthenticated: Bool }
    private(set) var sent: [Sent] = []
    func confirmApproval(approvalId: String, decision: String, ownerAuthenticated: Bool) async throws {
        sent.append(Sent(decision: decision, ownerAuthenticated: ownerAuthenticated))
    }
}

@MainActor
private final class QAAuth: ApprovalOwnerAuthenticating {
    var result: Bool
    private(set) var attempts = 0
    init(result: Bool = true) { self.result = result }
    func authenticate(reason: String, completion: @escaping @MainActor (Bool) -> Void) {
        attempts += 1
        completion(result)
    }
    func cancel() {}
}

private func qaRequest(
    risk: Risk, offersAlways: Bool = false, requiresOwnerAuth: Bool = false, deadline: Date? = nil
) -> ApprovalRequest {
    ApprovalRequest(id: "approval-qa", risk: risk, tool: "Shell", icon: "terminal", title: "Delete build/",
                    sentence: "", verbatim: "rm -rf build/", target: "~/Code/ledger", whatHappens: "",
                    undo: .cantUndo("swift build recreates it"), permission: "", why: "", askedBy: "",
                    deadline: deadline, offersAlways: offersAlways, requiresOwnerAuth: requiresOwnerAuth)
}

@MainActor
private func qaModel(_ request: ApprovalRequest, auth: QAAuth = QAAuth())
    -> (ApprovalCardModel, QAResponder, QAAuth)
{
    let responder = QAResponder()
    return (ApprovalCardModel(request: .init(approval: request), authenticator: auth, responder: responder),
            responder, auth)
}

/// The rows every surface's decision buttons go through (EqualButtonRow), built exactly as the
/// approval card builds them.
@MainActor
private func approvalItems(_ request: ApprovalRequest, style: ApprovalCardStyle = .inline) -> [EqualButtonRow.Item] {
    ApprovalCardPresentation(request: request).buttons(style: style).map { spec in
        EqualButtonRow.Item(id: spec.id, title: spec.title, icon: spec.icon,
                            role: spec.isDeny ? .deny : .neutral, help: spec.help) {}
    }
}

// MARK: - Rendered pixels (equal width, identical style)

#if os(macOS)
/// Opaque runs along one row of the rendered image, in pixels.
private struct RowScan {
    let segments: [Range<Int>]
    let bitmap: NSBitmapImageRep

    @MainActor
    init?<V: View>(_ view: V, width: CGFloat, scale: CGFloat = 2, scheme: ColorScheme = .light) {
        var cg: CGImage?
        NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)!.performAsCurrentDrawingAppearance {
            let renderer = ImageRenderer(content: view
                .frame(width: width)
                .environment(\.colorScheme, scheme))
            renderer.scale = scale
            cg = renderer.cgImage
        }
        guard let cg else { return nil }
        bitmap = NSBitmapImageRep(cgImage: cg)
        let y = bitmap.pixelsHigh / 2
        var runs: [Range<Int>] = []
        var start: Int?
        for x in 0..<bitmap.pixelsWide {
            let alpha = bitmap.colorAt(x: x, y: y)?.alphaComponent ?? 0
            if alpha > 0.01 {
                if start == nil { start = x }
            } else if let s = start {
                runs.append(s..<x)
                start = nil
            }
        }
        if let s = start { runs.append(s..<bitmap.pixelsWide) }
        segments = runs
    }

    /// The fill just under the top hairline, 10 pt in from the left edge: clear of the
    /// corner, the hairline and the title (which can run nearly edge to edge on a narrow row).
    func fill(of segment: Range<Int>) -> [CGFloat] {
        let color = bitmap.colorAt(x: segment.lowerBound + 20, y: 4)?
            .usingColorSpace(.deviceRGB)
        return [color?.redComponent ?? -1, color?.greenComponent ?? -1, color?.blueComponent ?? -1,
                color?.alphaComponent ?? -1]
    }
}

@Suite("T13-QA · shared rule 1: Allow and Deny weigh the same")
@MainActor
struct QAEqualWeightTests {
    private func expectEqual(_ items: [EqualButtonRow.Item], width: CGFloat, scheme: ColorScheme,
                             sourceLocation: SourceLocation = #_sourceLocation) throws {
        let row = EqualButtonRow(items, height: 32, cornerRadius: 8, font: Theme.Fonts.buttonLarge)
        let scan = try #require(RowScan(row, width: width, scheme: scheme), sourceLocation: sourceLocation)
        #expect(scan.segments.count == items.count, "\(scan.segments)", sourceLocation: sourceLocation)
        let widths = scan.segments.map(\.count)
        // ±1 px at 2× = ±0.5 pt.
        #expect((widths.max() ?? 0) - (widths.min() ?? 0) <= 1, "widths \(widths)", sourceLocation: sourceLocation)
        let fills = scan.segments.map(scan.fill(of:))
        for fill in fills.dropFirst() {
            for (a, b) in zip(fill, fills[0]) {
                #expect(abs(a - b) < 0.02, "fills \(fills)", sourceLocation: sourceLocation)
            }
        }
    }

    @Test(arguments: [ColorScheme.light, .dark])
    func approvalRowsRenderEqualWidthAndIdenticalFill(scheme: ColorScheme) throws {
        // Three buttons of very different title length, with and without icons (Touch ID).
        try expectEqual(approvalItems(qaRequest(risk: .high, offersAlways: true)), width: 396, scheme: scheme)
        try expectEqual(approvalItems(qaRequest(risk: .low, offersAlways: false)), width: 396, scheme: scheme)
        // The narrowest panel (300 pt) still splits the row evenly.
        try expectEqual(approvalItems(qaRequest(risk: .medium, offersAlways: true)), width: 268, scheme: scheme)
    }

    @Test func planAndSetupRowsRenderEqualWidth() throws {
        try expectEqual([
            .init(id: "plan.cancel", title: PlanReviewCopy.cancelPlan, icon: .x, role: .deny) {},
            .init(id: "plan.approve", title: "Approve 202 Changes", icon: .finger) {},
        ], width: 360, scheme: .light)
        try expectEqual([
            .init(id: "back", title: OnboardingCopy.back, role: .deny) {},
            .init(id: "next", title: "Get Started") {},
        ], width: 400, scheme: .light)
    }
}
#endif

// MARK: - Keys: no default button, Return does nothing, Esc = Deny (rule 1, C19)

@Suite("T13-QA · keys on every decision row")
@MainActor
struct QAKeyRuleTests {
    @Test(arguments: Risk.allCases)
    func onlyDenyIsBoundAndOnlyToEsc(risk: Risk) {
        for offersAlways in [false, true] {
            for style in [ApprovalCardStyle.inline, .bare, .floating] {
                let items = approvalItems(qaRequest(risk: risk, offersAlways: offersAlways), style: style)
                let bound = items.compactMap { item in
                    EqualButtonRow.keyBinding(for: item, in: items, escapeTriggersDeny: true).map { (item.id, $0) }
                }
                // Exactly one binding, it is Esc (cancelAction), and it belongs to Deny.
                // KeyBinding has no Return / defaultAction case at all.
                #expect(bound.count == 1)
                #expect(bound.first?.0 == "approval.deny")
                #expect(bound.first?.1 == .cancelAction)
                // No decision button can take keyboard focus, so Tab + Space can't press Allow.
                #expect(items.allSatisfy { !EqualButtonRow.isFocusable($0, allowsKeyboardActivation: false) })
                // A second card on screen binds nothing (only the active card owns Esc).
                #expect(items.allSatisfy {
                    EqualButtonRow.keyBinding(for: $0, in: items, escapeTriggersDeny: false) == nil
                })
            }
        }
    }

    @Test func approvalCardModelKeepsButtonsUnfocusableAtEveryRisk() {
        for risk in Risk.allCases {
            let (model, _, _) = qaModel(qaRequest(risk: risk, offersAlways: true))
            #expect(!model.buttonsFocusable, "\(risk)")
        }
    }

    @Test func escSendsDenyWithoutOwnerAuthEvenAtHighRisk() async {
        let auth = QAAuth()
        let (model, responder, _) = qaModel(qaRequest(risk: .high, requiresOwnerAuth: true), auth: auth)
        // Esc runs the deny item; the view maps its id to `.deny` (unknown ids are Deny too).
        #expect(ApprovalCardView.choice(for: "approval.deny") == .deny)
        #expect(ApprovalCardView.choice(for: "") == .deny)
        model.choose(.deny)
        await model.settled()
        #expect(auth.attempts == 0)
        #expect(responder.sent == [.init(decision: "deny", ownerAuthenticated: false)])
    }
}

// MARK: - Risk is never colour alone (rule 2)

@Suite("T13-QA · risk = colour + CAPS label + icon")
struct QARiskTests {
    @Test func everyLevelHasItsOwnColourLabelAndIcon() {
        let styles = RiskStyle.Level.allCases.map(RiskStyle.init)
        #expect(Set(styles.map(\.label)).count == 3)
        #expect(Set(styles.map(\.icon)).count == 3)
        #expect(styles.map(\.color) == [Theme.accent, Theme.warning, Theme.danger])
        for style in styles {
            #expect(style.label.lowercased().hasSuffix("risk"))
            // The band draws the label in CAPS: the label must survive uppercasing intact.
            #expect(style.label.uppercased() == style.label.uppercased(with: Locale(identifier: "en_US_POSIX")))
        }
        // An unknown wire value fails toward caution.
        #expect(RiskStyle(rawRisk: "catastrophic").level == .high)
        #expect(RiskStyle(rawRisk: " HIGH ").level == .high)
    }

    @Test func settingsHighRiskBadgesCarryTextAndIcon() {
        for badge in [SettingsRiskBadge.highRisk, .touchID] {
            #expect(!badge.text.isEmpty)
            #expect(badge.text == badge.text.uppercased())
        }
        #expect(SettingsRiskBadge.highRisk.icon != SettingsRiskBadge.touchID.icon)
    }

    @Test func onlyHighRiskAddsTouchIDInline() {
        #expect(RiskStyle(.high).addsTouchID)
        #expect(!RiskStyle(.medium).addsTouchID && !RiskStyle(.low).addsTouchID)
    }
}

// MARK: - Countdown and host-owned timeout (rule 3, C3, C16)

@Suite("T13-QA · countdown and timeout")
@MainActor
struct QATimeoutTests {
    @Test func countdownTakesTheRiskColourForTheLast20Seconds() {
        #expect(ApprovalCountdown.urgentThreshold == 20)
        let now = Date(timeIntervalSince1970: 10_000)
        for risk in Risk.allCases {
            let p = ApprovalCardPresentation(request: qaRequest(risk: risk, deadline: now.addingTimeInterval(120)))
            #expect(!p.timer(remaining: 120).urgent)
            #expect(!p.timer(remaining: 20.5).urgent)
            #expect(p.timer(remaining: 20).urgent)
            #expect(p.timer(remaining: 1).urgent)
        }
    }

    /// The urgent timer is drawn in the card's risk ink (headline and band), not a fixed colour.
    /// The colour choice lives in the view body, so this one is a source check.
    @Test func urgentTimerUsesTheRiskInk() throws {
        let source = try QASource.read("ui/AIAgentUI/Views/Approval/ApprovalCard.swift")
        let uses = source.components(separatedBy: ".foregroundStyle(timer.urgent ? colors.ink : Theme.fg2)").count - 1
        #expect(uses >= 2)
    }

    @Test func noHostDeadlineMeansNoCountdownNumbers() {
        let p = ApprovalCardPresentation(request: qaRequest(risk: .high, deadline: nil))
        let timer = p.timer(remaining: nil)
        #expect(timer.short.isEmpty)
        #expect(!timer.text.contains(":"))
        #expect(!timer.urgent)
    }

    @Test func noUITimerDecidesEvenPastTheHostDeadline() async throws {
        let past = Date().addingTimeInterval(-30)
        for risk in Risk.allCases {
            let (model, responder, auth) = qaModel(qaRequest(risk: risk, offersAlways: true, deadline: past))
            try await Task.sleep(for: .milliseconds(150))
            await model.settled()
            #expect(responder.sent.isEmpty, "\(risk): the UI answered on its own")
            #expect(auth.attempts == 0)
            #expect(model.phase == .awaitingDecision)
            #expect(ApprovalCardPresentation(model: model).isOpen)
            // The card shows 0:00 but stays pending.
            let left = ApprovalCountdown.remaining(until: past, now: Date())
            #expect(ApprovalCardPresentation(model: model).timer(remaining: left).short == "0:00")
        }
    }

    @Test func timedOutComesOnlyFromTheHostAndNeverAnswers() async {
        let (model, responder, _) = qaModel(qaRequest(risk: .medium, deadline: Date().addingTimeInterval(5)))
        model.hostResolved(.timedOut)
        model.choose(.once)
        model.choose(.always)
        await model.settled()
        #expect(responder.sent.isEmpty)
        #expect(model.phase == .resolvedByHost(.timedOut))
        #expect(ApprovalCardPresentation(model: model).headline == ApprovalCardCopy.deniedTimeout)
    }
}

// MARK: - Owner auth union (rule 2, C1, C28)

@Suite("T13-QA · high-risk Allow needs owner auth (union with the host)")
@MainActor
struct QAOwnerAuthTests {
    @Test func ownerAuthIsHighRiskOrHostRequired() async {
        for risk in Risk.allCases {
            for hostRequires in [false, true] {
                for choice in [ApprovalChoice.once, .always] {
                    let auth = QAAuth(result: true)
                    let (model, responder, _) = qaModel(
                        qaRequest(risk: risk, offersAlways: true, requiresOwnerAuth: hostRequires), auth: auth)
                    let expected = risk == .high || hostRequires
                    #expect(model.needsOwnerAuth == expected, "\(risk) host=\(hostRequires)")
                    model.choose(choice)
                    await model.settled()
                    #expect(auth.attempts == (expected ? 1 : 0), "\(risk) host=\(hostRequires) \(choice)")
                    #expect(responder.sent.first?.ownerAuthenticated == expected)
                    #expect(responder.sent.first?.decision == (choice == .once ? "once" : "always"))
                }
            }
        }
    }

    @Test func failedOwnerAuthDeniesAndNeverAllows() async {
        let auth = QAAuth(result: false)
        let (model, responder, _) = qaModel(qaRequest(risk: .high, offersAlways: true), auth: auth)
        model.choose(.always)
        await model.settled()
        #expect(responder.sent == [.init(decision: "deny", ownerAuthenticated: false)])
    }

    @Test func allowButtonAdvertisesTouchIDWheneverAuthIsNeeded() {
        for risk in Risk.allCases {
            for hostRequires in [false, true] {
                let specs = ApprovalCardPresentation(request: qaRequest(risk: risk, requiresOwnerAuth: hostRequires))
                    .buttons(style: .inline)
                let allow = specs.first { $0.id == "approval.allowOnce" }
                #expect((allow?.icon == .finger) == (risk == .high || hostRequires), "\(risk) host=\(hostRequires)")
            }
        }
    }
}

// MARK: - Always Allow (rule 4, C17)

@Suite("T13-QA · Always Allow is exact and only when offered")
@MainActor
struct QAAlwaysAllowTests {
    @Test func alwaysAllowAppearsOnlyWhenTheHostOffersIt() {
        for risk in Risk.allCases {
            for style in [ApprovalCardStyle.inline, .bare] {
                let on = ApprovalCardPresentation(request: qaRequest(risk: risk, offersAlways: true)).buttons(style: style)
                let off = ApprovalCardPresentation(request: qaRequest(risk: risk, offersAlways: false)).buttons(style: style)
                #expect(on.map(\.id) == ["approval.deny", "approval.allowOnce", "approval.alwaysAllow"])
                #expect(off.map(\.id) == ["approval.deny", "approval.allowOnce"])
            }
            // Computer use: the floating card never draws an Allow of its own (C2).
            let floating = ApprovalCardPresentation(request: qaRequest(risk: risk, offersAlways: true))
                .buttons(style: .floating)
            #expect(floating.map(\.id) == ["approval.deny"])
        }
    }

    @Test func notOfferedAlwaysCanNotBeSentByTheModel() async {
        let (model, responder, _) = qaModel(qaRequest(risk: .low, offersAlways: false))
        model.choose(.always)
        await model.settled()
        #expect(!responder.sent.contains { $0.decision == "always" })
    }

    @Test func everyRuleNamesAnExactActionAndAnExactPlace() {
        for rule in RedesignFixtures.alwaysAllowRules {
            #expect(!rule.target.isEmpty, "\(rule.id)")
            #expect(!rule.scope.isEmpty, "\(rule.id)")
            #expect(!rule.target.contains("*"), "a wildcard is not an exact action: \(rule.target)")
        }
    }
}

// MARK: - Settings: never Allow for high risk; loosen = Touch ID, tighten = instant (C14)

@Suite("T13-QA · permission levels")
@MainActor
struct QAPermissionLevelTests {
    private func make(auth: Bool) async -> (ToolPermissionsModel, InMemoryPermissionBackend, QAAuth) {
        let backend = RedesignFixtures.permissionBackend()
        let store = PermissionStore(backend: backend, homeDirectory: URL(fileURLWithPath: "/Users/qa"))
        await store.refresh()
        let authenticator = QAAuth(result: auth)
        return (ToolPermissionsModel(store: store, gate: TouchIDGateModel(authenticator: authenticator)),
                backend, authenticator)
    }

    private func setCalls(_ backend: InMemoryPermissionBackend) -> [String] {
        backend.calls.filter { $0.hasPrefix("setLevel") }
    }

    @Test func highRiskIsNeverAllowEvenWithOwnerAuth() async {
        let (model, backend, auth) = await make(auth: true)
        let highRisk = ToolActionCatalog.all.filter(\.isHighRisk)
        #expect(highRisk.count >= 7)
        for action in highRisk {
            #expect(!model.isOffered(.allow, for: action), "\(action.id)")
            #expect(ToolPermissionsModel.maxLevel(for: action) != .allow)
            #expect(await model.choose(.allow, for: action) == .blocked)
            #expect(throws: PermissionError.self) {
                try model.store.validate(.allow, for: action.id, ownerAuthenticated: true)
            }
        }
        #expect(setCalls(backend).isEmpty)
        #expect(auth.attempts == 0)
    }

    @Test func tighteningIsInstantAndLooseningNeedsTouchID() async {
        let (model, backend, auth) = await make(auth: true)
        let sudo = ToolActionCatalog.action(id: "shell.sudo")!        // high risk, Ask First
        let read = ToolActionCatalog.action(id: "files.read")!        // Allow
        // Tighten: applied at once, no prompt, sent without owner auth.
        #expect(await model.choose(.never, for: sudo) == .applied)
        #expect(await model.choose(.never, for: read) == .applied)
        #expect(auth.attempts == 0)
        #expect(setCalls(backend) == ["setLevel shell.sudo never auth=false", "setLevel files.read never auth=false"])
        // Loosen: the Touch ID sheet first; nothing is sent until it succeeds.
        #expect(await model.choose(.askFirst, for: sudo) == .needsTouchID)
        #expect(setCalls(backend).count == 2)
        #expect(await model.confirmPendingAuth() == .applied)
        #expect(auth.attempts == 1)
        #expect(setCalls(backend).last == "setLevel shell.sudo askFirst auth=true")
        #expect(await model.choose(.allow, for: read) == .needsTouchID)
        #expect(await model.confirmPendingAuth() == .applied)
        #expect(setCalls(backend).last == "setLevel files.read allow auth=true")
    }

    @Test func failedTouchIDLeavesTheLevelAlone() async {
        let (model, backend, _) = await make(auth: false)
        let sudo = ToolActionCatalog.action(id: "shell.sudo")!
        #expect(await model.choose(.never, for: sudo) == .applied)
        #expect(await model.choose(.askFirst, for: sudo) == .needsTouchID)
        #expect(await model.confirmPendingAuth() == .notAuthenticated)
        #expect(model.level(for: sudo) == .never)
        #expect(setCalls(backend) == ["setLevel shell.sudo never auth=false"])
    }

    @Test func foldersLoosenWithAuthAndTightenWithout() async throws {
        let store = RedesignFixtures.permissionStore(home: URL(fileURLWithPath: "/Users/qa"))
        await store.refresh()
        let readOnly = try #require(store.folders.first { $0.mode == .readOnly } ?? store.folders.first)
        await #expect(throws: PermissionError.self) {
            try await store.addFolder("~/Projects", mode: .readOnly, ownerAuthenticated: false)
        }
        if readOnly.mode == .readOnly {
            await #expect(throws: PermissionError.self) {
                try await store.setFolderMode(.readWrite, for: readOnly.path, ownerAuthenticated: false)
            }
        }
        // Tightening needs nothing.
        try await store.setFolderMode(.readOnly, for: readOnly.path, ownerAuthenticated: false)
        try await store.removeFolder(readOnly.path)
    }
}

// MARK: - Blocked paths (C10)

@Suite("T13-QA · Always Blocked paths are shown")
@MainActor
struct QABlockedPathTests {
    @Test func settingsListsTheThreeBlockedPlaces() {
        #expect(FoldersPane.blockedRows.map(\.path) == ["~/Library", "~/.ssh", "Keychains"])
        #expect(FoldersPane.blockedRows.map(\.path) == alwaysBlocked)
        #expect(FoldersPane.blockedRows.allSatisfy { !$0.detail.isEmpty })
    }

    @Test func blockedPathsAreRecognisedAsEarlyFeedback() async {
        let home = URL(fileURLWithPath: "/Users/qa")
        for path in ["~/Library", "~/Library/Caches/x", "~/.ssh/id_ed25519", "/Users/qa/Library/Keychains/login.keychain-db"] {
            #expect(PermissionStore.isBlocked(PermissionStore.url(forDisplayPath: path, home: home), home: home), "\(path)")
        }
        for path in ["~/Documents", "~/Library2", "~/.sshkeys-notes"] {
            #expect(!PermissionStore.isBlocked(PermissionStore.url(forDisplayPath: path, home: home), home: home), "\(path)")
        }
        let store = RedesignFixtures.permissionStore(home: home)
        await #expect(throws: PermissionError.self) {
            try await store.addFolder("~/Library/Mail", mode: .readOnly, ownerAuthenticated: true)
        }
    }
}

// MARK: - Receipt notification (interaction constants)

@Suite("T13-QA · receipt notification timing")
struct QAReceiptNotificationTests {
    @Test func hidesAfter8SecondsOnlyWhenAllOK() {
        #expect(ReceiptNotificationTiming.autoHideAfter == 8)
        for outcome in TaskOutcome.allCases {
            let receipt = RedesignFixtures.tidyDownloadsReceipt(outcome)
            let hides = ReceiptNotificationTiming.autoHides(receipt)
            switch outcome {
            case .succeeded:
                #expect(hides == receipt.problems.isEmpty)
            case .undone:
                #expect(hides)
            case .partlySucceeded, .failed, .stoppedByYou:
                #expect(!hides, "\(outcome) must stay until dismissed")
            }
            #expect(ReceiptNotificationTiming.caption(autoHides: hides).contains(hides ? "8 seconds" : "Stays"))
        }
        // A "succeeded" receipt that still carries a problem stays.
        var flagged = RedesignFixtures.tidyDownloadsReceipt(.succeeded)
        flagged.problems = RedesignFixtures.tidyDownloadsProblems(.failed)
        #expect(!flagged.problems.isEmpty)
        #expect(!ReceiptNotificationTiming.autoHides(flagged))
    }

    /// Hover can't be driven in a unit test; the card's hide task is keyed on hover and
    /// returns while hovering, so the remaining time is kept (paused), not reset.
    @Test func hideTimerPausesOnHover() throws {
        let source = try QASource.read("ui/AIAgentUI/Views/Receipt/ReceiptNotificationCard.swift")
        #expect(source.contains(".onHover { hovering = $0 }"))
        #expect(source.contains("HideKey(autoHides: autoHides, hovering: hovering"))
        #expect(source.contains("guard autoHides, !hovering"))
        #expect(source.contains("remaining = max(0, remaining - Date().timeIntervalSince(started))"))
    }
}

// MARK: - Computer-use takeover (rule 5, C5)

/// Reference wrapper so `#expect` can call the mutating detector.
private final class QADetector {
    private var detector = OwnerInputDetector()
    var isArmed: Bool { detector.isArmed }
    func rearm(at point: CGPoint?) { detector.rearm(at: point) }
    func fire(kind: OwnerInputDetector.Kind, location: CGPoint, synthetic: Bool, ownedByOverlay: Bool) -> Bool {
        detector.consider(kind: kind, location: location, synthetic: synthetic, ownedByOverlay: ownedByOverlay)
    }
}

@Suite("T13-QA · any owner input takes over")
struct QATakeoverTests {
    @Test func keysClicksAndScrollsTakeOverAtOnce() {
        for kind in [OwnerInputDetector.Kind.key, .press, .scroll] {
            let detector = QADetector()
            detector.rearm(at: CGPoint(x: 100, y: 100))
            #expect(detector.fire(kind: kind, location: CGPoint(x: 100, y: 100), synthetic: false, ownedByOverlay: false))
            // Fires once, then waits for hand-back.
            #expect(!detector.fire(kind: kind, location: .zero, synthetic: false, ownedByOverlay: false))
        }
    }

    @Test func pointerMovesFarBelowTheDesigns24PointThresholdTakeOver() {
        let detector = QADetector()
        detector.rearm(at: CGPoint(x: 100, y: 100))
        // C5: the repo's semantics win; only sub-jitter moves are ignored.
        #expect(OwnerInputDetector.movementThreshold < 24)
        #expect(!detector.fire(kind: .move, location: CGPoint(x: 102, y: 101), synthetic: false, ownedByOverlay: false))
        #expect(detector.fire(kind: .move, location: CGPoint(x: 100 + OwnerInputDetector.movementThreshold, y: 100),
                                  synthetic: false, ownedByOverlay: false))
    }

    @Test func theAgentsOwnInputNeverCountsAsTheOwner() {
        let detector = QADetector()
        detector.rearm(at: CGPoint(x: 0, y: 0))
        for kind in [OwnerInputDetector.Kind.key, .press, .scroll, .move] {
            #expect(!detector.fire(kind: kind, location: CGPoint(x: 500, y: 500), synthetic: true, ownedByOverlay: false))
        }
        #expect(detector.isArmed)
    }

    @Test func mapsEveryOwnerEventType() {
        #expect(OwnerInputDetector.kind(of: .keyDown) == .key)
        #expect(OwnerInputDetector.kind(of: .leftMouseDown) == .press)
        #expect(OwnerInputDetector.kind(of: .rightMouseDown) == .press)
        #expect(OwnerInputDetector.kind(of: .scrollWheel) == .scroll)
        #expect(OwnerInputDetector.kind(of: .mouseMoved) == .move)
        #expect(OwnerInputDetector.kind(of: .leftMouseDragged) == .move)
    }
}

// MARK: - Panel size (interaction constants)

@Suite("T13-QA · panel size")
struct QAPanelSizeTests {
    @Test func panelIsIdeal400x600AndMin300x400() {
        #expect(Theme.Size.panelIdealWidth == 400)
        #expect(Theme.Size.panelIdealHeight == 600)
        #expect(Theme.Size.panelMinWidth == 300)
        #expect(Theme.Size.panelMinHeight == 400)
        // The live NSPanel reads ThemeConstants; both must agree.
        #expect(ThemeConstants.panelMinWidth == Theme.Size.panelMinWidth)
        #expect(ThemeConstants.panelMinHeight == Theme.Size.panelMinHeight)
        #expect(ThemeConstants.panelWidth == Theme.Size.panelIdealWidth)
        #expect(ThemeConstants.panelHeight == Theme.Size.panelIdealHeight)
    }

    @Test func floatingPanelAppliesTheMinimumAndNoMaximumBelowTheScreen() throws {
        let source = try QASource.read("ui/AIAgentUI/Window/FloatingPanelController.swift")
        #expect(source.contains("width: ThemeConstants.panelMinWidth"))
        #expect(source.contains("height: ThemeConstants.panelMinHeight"))
        #expect(source.contains("panel.minSize = NSSize("))
    }
}

// MARK: - Reduce Motion

@Suite("T13-QA · Reduce Motion")
struct QAReduceMotionTests {
    @Test func loopsStopAndTransitionsBecomeFades() {
        for loop in [Animation.linear(duration: Motion.spinnerPeriod).repeatForever(autoreverses: false),
                     .easeInOut(duration: Motion.breathePeriod).repeatForever(autoreverses: true)] {
            #expect(Motion.loop(loop, reduceMotion: true) == nil)
            #expect(Motion.loop(loop, reduceMotion: false) != nil)
        }
        #expect(Motion.resolved(Motion.rise, reduceMotion: true) == Motion.reducedFade)
        #expect(Motion.resolved(Motion.rise, reduceMotion: false) == Motion.rise)
    }
}
