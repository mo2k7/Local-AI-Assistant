#if os(macOS)
import AppKit
import Combine
import SwiftUI

// Live control overlay window (Task 12).
//
// One borderless, non-activating panel covers the primary display at
// `.screenSaver` level. It is click-through everywhere except the control bar,
// the checklist (task panel), the "You're in control" banner and the guard card
// (redesign T07, 1b): SwiftUI reports those views' frames
// (`liveInteractiveRegion()`), and the controller flips `ignoresMouseEvents`
// as the real cursor enters or leaves them.
//
// Fail closed (Ruling 32): the panel delivers a mouse or key event to its views
// only if it is provably real hardware input — `LiveOverlayInputFilter`: its
// CGEvent is not stamped with `LiveInput.syntheticTag` AND its source state is
// `.hidSystemState`. Anything else (the agent's tagged events, combined-session
// or private sources, events without a CGEvent) is dropped, and while the agent
// is posting input (`interactionSuspended`) nothing is delivered at all. So the
// agent can never press its own Stop / Allow buttons; on top of that, Allow is
// armed only after a real pointer move onto the card and a 600 ms dwell.
//
// The glue layer (Task 13) owns the IPC mapping: it sets the model's
// `onControl` / `onSteer` / `onGuard` and routes `ui` events to `handle(kind:payload:)`.

@MainActor
final class LiveOverlayController {
    static let shared = LiveOverlayController()

    let model: LiveOverlayModel

    /// True while the executor injects input: the overlay takes no mouse events
    /// at all and gives up keyboard focus (set by Task 13 around each `act`).
    var interactionSuspended = false {
        didSet {
            guard interactionSuspended != oldValue else { return }
            panel?.inputSuspended = interactionSuspended
            if interactionSuspended {
                relinquishKeyFocus()
                model.talkCancelled()  // never keep the mic hot while the agent injects
            }
            updatePassThrough()
        }
    }

    /// The overlay window, so screen capture (Task 9) can exclude it.
    var overlayWindowNumber: Int? { panel?.windowNumber }

    var isVisible: Bool { panel?.isVisible ?? false }

    /// Called after every `hide()` (13b-2 re-creates push-to-talk: hide disarms it).
    var onHidden: (@MainActor () -> Void)?

    /// The overlay panel's window number, for the executor's X8 check: our only
    /// window that may sit on top of a point and still let the agent act there
    /// (where it is click-through).
    static func windowNumbers(panelNumber: Int?) -> Set<Int> { panelNumber.map { [$0] } ?? [] }

    private var panel: LiveOverlayPanel?
    private var regions = OverlayHitRegions(rects: [])
    /// The guard card's final frame, for the card it was measured for (C2).
    private var guardRegion: (guardId: String, frame: CGRect)?
    private var pointingActive = false
    private var monitors: [Any] = []
    private var countdownTask: Task<Void, Never>?
    private var hideTask: Task<Void, Never>?
    private var cancellables: Set<AnyCancellable> = []
    private var screenObserver: NSObjectProtocol?

    init(model: LiveOverlayModel = LiveOverlayModel()) {
        self.model = model
        // `@Published` emits on willSet, so use the emitted values.
        model.$guardCard
            .map { $0 != nil }
            .combineLatest(model.$agentPointerHighlights.map { !$0.isEmpty })
            .map { $0 || $1 }
            .removeDuplicates()
            .sink { [weak self] needsTick in self?.setCountdownRunning(needsTick) }
            .store(in: &cancellables)
        model.$rejectionNote
            .compactMap { $0 }
            .sink { [weak self] _ in self?.scheduleNoticeExpiry() }
            .store(in: &cancellables)
        model.$pointing
            .removeDuplicates()
            .sink { [weak self] pointing in
                self?.pointingActive = pointing
                self?.updatePassThrough()
            }
            .store(in: &cancellables)
    }

    // MARK: Glue entry points

    /// Apply one `ui` event; shows the overlay, and hides it shortly after the
    /// session ends (`done` or `state: stopped`).
    func handle(kind: String, payload: [String: Any]) {
        model.apply(kind: kind, payload: payload)
        show()
        if model.isFinished || model.state == "stopped" {
            scheduleHide(after: 2.5)
        }
    }

    /// Start a fresh session: clears the previous task's state and shows the overlay.
    func beginSession(task: String) {
        model.reset()
        model.taskText = GuardText.sanitizeStrict(task, maxScalars: 1_000)
        show()
    }

    func show() {
        hideTask?.cancel()
        hideTask = nil
        ensurePanel()
        guard let panel else { return }
        if !panel.isVisible { panel.orderFrontRegardless() }
        installMonitors()
        updatePassThrough()
    }

    func hide() {
        hideTask?.cancel()
        hideTask = nil
        removeMonitors()
        setCountdownRunning(false)
        model.talkDisarmed()
        model.cancelOwnerAuth()
        panel?.orderOut(nil)
        onHidden?()
    }

    /// Whether `point` (protocol coordinates: top-left of the primary display)
    /// is on a clickable part of the overlay — Task 11 uses this so clicks on
    /// Pause / Stop / the guard card are not mistaken for "owner took over".
    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        LiveOverlayGeometry.isInteractive(point: point, visible: isVisible, suspended: interactionSuspended,
                                          pointing: pointingActive, regions: regions)
    }

    /// Real input aimed at the overlay itself (a click on the bar, panel or
    /// guard card, anything while pointing, typing into the steer field). The
    /// owner-input monitor does not count it as taking over.
    func ownsInput(_ event: CGEvent) -> Bool {
        guard isVisible, !interactionSuspended else { return false }
        switch event.type {
        case .keyDown, .keyUp:
            return panel?.isKeyWindow ?? false
        default:
            // CGEvent locations are global, top-left of the primary display = protocol coordinates.
            return containsInteractivePoint(event.location)
        }
    }

    /// Give keyboard focus back to the app the agent is driving (after typing a
    /// steer, and before the agent injects input).
    func relinquishKeyFocus() {
        guard let panel, panel.isKeyWindow else { return }
        panel.makeFirstResponder(nil)
        panel.orderOut(nil)
        panel.orderFrontRegardless()
    }

    // MARK: Window

    private func ensurePanel() {
        guard panel == nil, let screen = NSScreen.screens.first else { return }
        let p = LiveOverlayPanel(
            contentRect: screen.frame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        p.level = .screenSaver
        p.isOpaque = false
        p.backgroundColor = .clear
        p.hasShadow = false
        p.hidesOnDeactivate = false
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = true  // only the steer text field takes keys
        p.isReleasedWhenClosed = false
        p.acceptsMouseMovedEvents = true
        p.ignoresMouseEvents = true
        p.sharingType = .none  // keep the overlay out of the agent's screenshots
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        p.inputSuspended = interactionSuspended
        p.overlayModel = model
        p.onDeliveredMouseDown = { [weak self, weak p] event in
            guard let self, let p else { return }
            // The event's own location (global top-left; window coordinates as a fallback).
            let point = event.cgEvent?.location
                ?? CGPoint(x: event.locationInWindow.x, y: p.frame.height - event.locationInWindow.y)
            self.realMouseDown(event, at: point)
        }
        let host = LiveOverlayHostingView(rootView: LiveOverlayRootView(
            model: model,
            topInset: max(0, screen.frame.maxY - screen.visibleFrame.maxY),
            onRegions: { [weak self] named in
                guard let self else { return }
                self.regions = OverlayHitRegions(rects: Array(named.values))
                self.model.controlRegions = named.filter { $0.key != LiveOverlayRegion.guardCard }.map(\.value)
                self.guardCardFrameChanged(named[LiveOverlayRegion.guardCard])
                self.updatePassThrough()
            },
            onSteerEditingEnded: { [weak self] in self?.relinquishKeyFocus() },
            // 1b: the bar sits above the Dock when the Dock is at the bottom.
            bottomInset: max(0, screen.visibleFrame.minY - screen.frame.minY)
        ))
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(screen.frame, display: false)
        panel = p
        model.screenSize = screen.frame.size

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refitToPrimaryScreen() }
        }
    }

    private func refitToPrimaryScreen() {
        guard let panel, let screen = NSScreen.screens.first else { return }
        panel.setFrame(screen.frame, display: true)
        model.screenSize = screen.frame.size
    }

    // MARK: Click-through

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged,
                                          .leftMouseDown, .rightMouseDown, .otherMouseDown]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.observedPointerEvent(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.observedPointerEvent(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
    }

    func observedPointerEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown, .rightMouseDown, .otherMouseDown:
            // Visual feedback only: never feed agent clicks into owner consent.
            guard let cg = event.cgEvent, LiveInput.isAgentTagged(cg) else { return }
            model.agentPointerClicked(at: cg.location)
            model.guardSyntheticPointerMove()
        default:
            mouseMovedEvent(event)
        }
    }

    /// F5: each (possibly queued) move is judged at its OWN location (global,
    /// top-left), never at wherever the pointer happens to be now.
    func mouseMovedEvent(_ event: NSEvent) {
        guard let point = event.cgEvent?.location ?? currentMousePoint() else { return }
        pointerMoved(event, at: point)
    }

    /// The guard card's frame as laid out (nil = no card / not placed yet).
    /// A frame that moves under the pointer restarts arming (C2).
    func guardCardFrameChanged(_ frame: CGRect?) {
        guard let frame, let id = model.guardCard?.guardId else {
            guardRegion = nil
            return
        }
        if let known = guardRegion, known.guardId == id, !Self.sameFrame(known.frame, frame) {
            model.guardCardMoved()
        }
        guardRegion = (id, frame)
    }

    private static func sameFrame(_ a: CGRect, _ b: CGRect) -> Bool {
        abs(a.minX - b.minX) < 0.5 && abs(a.minY - b.minY) < 0.5
            && abs(a.width - b.width) < 0.5 && abs(a.height - b.height) < 0.5
    }

    /// The card's frame if it is known for the card currently shown.
    private var currentGuardFrame: CGRect? {
        guard let region = guardRegion, region.guardId == model.guardCard?.guardId else { return nil }
        return region.frame
    }

    /// One pointer movement at `point` (protocol coordinates). Only provably
    /// real movement can make the overlay clickable or count toward arming, and
    /// only once the card's final frame is known (C2).
    func pointerMoved(_ event: NSEvent, at point: CGPoint) {
        let real = LiveOverlayInputFilter.isProvablyRealInput(event)
        updatePassThrough(synthetic: !real)
        if !real {
            if let cg = event.cgEvent, LiveInput.isAgentTagged(cg) {
                model.agentPointerMoved(to: point)
            }
            // The agent moved the pointer: earlier real movement no longer counts (A1).
            model.guardSyntheticPointerMove()
            return
        }
        // Rulings 80 / 88b: where this move started, by its own delta
        // (top-left coordinates); the model checks it against the last real end.
        let start = CGPoint(x: point.x - event.deltaX, y: point.y - event.deltaY)
        model.realPointerMoved(start: start, end: point, card: currentGuardFrame)
    }

    /// A real left-mouse-down the panel delivered (after its filter).
    func realMouseDown(_ event: NSEvent, at point: CGPoint) {
        let onCard = currentGuardFrame?.contains(point) ?? false
        model.noteMouseDown(event, onGuardCard: onCard, at: point)
    }

    private func currentMousePoint() -> CGPoint? {
        guard let primary = NSScreen.screens.first else { return nil }
        return LiveOverlayGeometry.protocolPoint(fromCocoa: NSEvent.mouseLocation,
                                                 primaryHeight: primary.frame.height)
    }

    private func updatePassThrough(synthetic: Bool = false) {
        guard let panel else { return }
        let interactive: Bool
        if interactionSuspended || synthetic {
            interactive = false
        } else if pointingActive {
            interactive = true
        } else if let mouse = currentMousePoint() {
            interactive = regions.contains(mouse)
        } else {
            interactive = false
        }
        if panel.ignoresMouseEvents == interactive {
            panel.ignoresMouseEvents = !interactive
        }
    }

    // MARK: Countdown

    private func setCountdownRunning(_ running: Bool) {
        countdownTask?.cancel()
        countdownTask = nil
        guard running else { return }
        countdownTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard let self, !Task.isCancelled else { return }
                self.model.tick()
            }
        }
    }

    private var noticeTask: Task<Void, Never>?

    /// Refusal notes clear themselves after `LiveOverlayModel.noticeSeconds` (B1).
    private func scheduleNoticeExpiry() {
        noticeTask?.cancel()
        noticeTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(LiveOverlayModel.noticeSeconds + 0.1))
            guard !Task.isCancelled else { return }
            self?.model.expireNotices()
        }
    }

    func scheduleHide(after seconds: Double) {
        hideTask?.cancel()
        hideTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.hide()
        }
    }
}

// MARK: - Panel

/// Decides whether an event is provably real hardware input (Ruling 32).
enum LiveOverlayInputFilter {
    static func isProvablyRealInput(_ event: NSEvent) -> Bool {
        guard let cg = event.cgEvent else { return false }
        return isProvablyRealInput(cg)
    }

    /// Untagged AND `.hidSystemState` (Ruling 32). Stricter than the take-over
    /// monitor's `UserInputMonitor.isSynthetic`, which only checks the tag (Ruling 41).
    static func isProvablyRealInput(_ event: CGEvent) -> Bool {
        LiveInput.isProvablyRealHardware(event)
    }

    /// The stricter test for a click that approves or hands autonomy back:
    /// provably real AND not posted by any process (`eventSourceUnixProcessID`
    /// is 0 for hardware events; posted events carry the poster's pid — this
    /// app's own executor included). On-device verification item.
    static func isApprovalEvent(_ event: NSEvent) -> Bool {
        guard let cg = event.cgEvent, isProvablyRealInput(cg) else { return false }
        return cg.getIntegerValueField(.eventSourceUnixProcessID) == 0
    }

    /// Mouse buttons, drags, moves and keys: the events that could press a
    /// control or type into the steer field.
    static let gatedTypes: Set<NSEvent.EventType> = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
        .otherMouseDragged, .mouseMoved, .keyDown, .keyUp,
        // Scrolling and gestures could satisfy the read-to-end gate (C3′).
        .scrollWheel, .beginGesture, .endGesture, .magnify, .swipe, .smartMagnify,
        .rotate, .pressure,
    ]
}

final class LiveOverlayPanel: NSPanel {
    /// True while the executor injects input: no gated event is delivered.
    var inputSuspended = false
    /// Told about each real left-mouse-down before it is delivered, so an
    /// approving mouse-up can be matched to it (C1).
    var onDeliveredMouseDown: (@MainActor (NSEvent) -> Void)?
    /// Receives the mouse-up being dispatched (Ruling 53).
    weak var overlayModel: LiveOverlayModel?

    override var canBecomeKey: Bool { true }  // the steer text field needs typing
    override var canBecomeMain: Bool { false }

    // Ruling 101: the overlay is invisible to Accessibility, so no AX client
    // (the agent's own executor included) can find, read or press its controls.
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
    override var accessibilityFocusedUIElement: Any? { nil }

    /// Fail closed: a gated event reaches the overlay's views only if it is
    /// provably real hardware input and the agent is not injecting.
    func shouldDeliver(_ event: NSEvent) -> Bool {
        guard LiveOverlayInputFilter.gatedTypes.contains(event.type) else { return true }
        return !inputSuspended && LiveOverlayInputFilter.isProvablyRealInput(event)
    }

    enum EditAction: Equatable { case paste, cut }
    enum KeyEquivalentDecision: Equatable { case passThrough, swallow, performReal(EditAction) }

    /// cmd+v / cmd+x can reach the field as key equivalents (bypassing
    /// `sendEvent`'s keyDown path): a non-real one is swallowed, a real one is
    /// performed by the panel under the dispatch marker (Ruling 91).
    static func keyEquivalentDecision(_ event: NSEvent) -> KeyEquivalentDecision {
        guard event.type == .keyDown,
              event.modifierFlags.intersection(.deviceIndependentFlagsMask).contains(.command)
        else { return .passThrough }
        // By character, not physical key code, so every keyboard layout works.
        let action: EditAction
        switch event.charactersIgnoringModifiers?.lowercased() {
        case "v": action = .paste
        case "x": action = .cut
        default: return .passThrough
        }
        return LiveOverlayInputFilter.isApprovalEvent(event) ? .performReal(action) : .swallow
    }

    /// F6: while the agent injects input, every key equivalent is swallowed.
    func decision(for event: NSEvent) -> KeyEquivalentDecision {
        inputSuspended ? .swallow : Self.keyEquivalentDecision(event)
    }

    /// R4: the steer field's editor never substitutes text on its own
    /// (autocorrect, text replacement, quotes/dashes, inline predictions) — any
    /// such change outside a real keystroke would taint the field.
    override func fieldEditor(_ createFlag: Bool, for object: Any?) -> NSText? {
        let editor = super.fieldEditor(createFlag, for: object)
        if let textView = editor as? NSTextView { Self.configureSteerFieldEditor(textView) }
        return editor
    }

    static func configureSteerFieldEditor(_ editor: NSTextView) {
        editor.isAutomaticTextReplacementEnabled = false
        editor.isAutomaticSpellingCorrectionEnabled = false
        editor.isAutomaticQuoteSubstitutionEnabled = false
        editor.isAutomaticDashSubstitutionEnabled = false
        editor.isContinuousSpellCheckingEnabled = false
        editor.inlinePredictionType = .no
    }

    /// The steer field's editor text, if the field editor is first responder (F3).
    static func fieldEditorText(_ responder: NSResponder?) -> String? {
        if let steer = responder as? SteerTextView { return steer.string }  // Ruling 102
        guard let editor = responder as? NSTextView, editor.isFieldEditor else { return nil }
        return editor.string
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        switch decision(for: event) {
        case .passThrough:
            return super.performKeyEquivalent(with: event)
        case .swallow:
            return true
        case .performReal(let action):
            let selector = action == .paste ? #selector(NSText.paste(_:)) : #selector(NSText.cut(_:))
            if let model = overlayModel {
                // F1: the same entry as the keyDown path — snapshot first, then the marker.
                let previous = model.beginRealKeyDispatch(event, fieldText: Self.fieldEditorText(firstResponder))
                _ = NSApp.sendAction(selector, to: nil, from: self)
                model.endRealKeyDispatch(restoring: previous)
            }
            return true
        }
    }

    override func sendEvent(_ event: NSEvent) {
        guard shouldDeliver(event) else {
            // A filtered mouse-up still spends any recorded mouse-down (Ruling 53).
            if event.type == .leftMouseUp { overlayModel?.mouseUpDispatched() }
            return
        }
        if event.type == .scrollWheel {
            let location = CGPoint(x: event.locationInWindow.x, y: frame.height - event.locationInWindow.y)
            overlayModel?.noteRealScroll(timestamp: event.timestamp, location: location,
                                         deltaY: event.scrollingDeltaY)
        }
        if event.type == .keyDown, let model = overlayModel {
            // M1 / Ruling 77c: a scrolling key explains a what-box offset change
            // only when the what-box (or a descendant) has focus; the model also
            // requires a provably real, owner-originated key and a bounded move.
            let focused: Bool = {
                guard let scroll = model.guardWhatScrollView, let responder = firstResponder as? NSView
                else { return false }
                return responder === scroll || responder.isDescendant(of: scroll)
            }()
            model.noteRealScrollKey(event, whatBoxFocused: focused)
            // F1 / F3: snapshot (whenever the field editor is first responder),
            // then the marker — the same helper as the key-equivalent path.
            let previous = model.beginRealKeyDispatch(event, fieldText: Self.fieldEditorText(firstResponder))
            defer { model.endRealKeyDispatch(restoring: previous) }
            super.sendEvent(event)
            return
        }
        if event.type == .leftMouseDown {
            onDeliveredMouseDown?(event)
            if let model = overlayModel {
                // Only this press, while it is delivered, can start the mic (Ruling 58).
                model.dispatchingMouseDown = event
                defer { model.dispatchingMouseDown = nil }
                super.sendEvent(event)
                return
            }
        }
        if event.type == .leftMouseUp, let model = overlayModel {
            // Only this mouse-up, while it is being delivered, can approve (Ruling 53).
            model.dispatchingMouseUp = event
            defer {
                model.dispatchingMouseUp = nil
                model.mouseUpDispatched()
            }
            super.sendEvent(event)
            return
        }
        super.sendEvent(event)
    }
}

/// Lets the first click on the non-key, non-activating panel hit the buttons.
final class LiveOverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    // Ruling 101: no accessibility tree under the overlay.
    override func isAccessibilityElement() -> Bool { false }
    override func accessibilityChildren() -> [Any]? { nil }
    override func accessibilityHitTest(_ point: NSPoint) -> Any? { nil }
    override var accessibilityFocusedUIElement: Any? { nil }
}

// MARK: - Root view

/// Names of the overlay's clickable regions.
enum LiveOverlayRegion {
    static let bar = "bar"
    static let panel = "panel"
    static let guardCard = "guard"
    /// 1b: the "You’re in control" banner (its Hand Back button).
    static let banner = "banner"
}

/// Frames of clickable overlay views by name, in the overlay's coordinate space
/// (= protocol coordinates, since the window covers the primary display).
struct LiveInteractiveRegionKey: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]
    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue()) { _, new in new }
    }
}

/// The guard card's measured size, keyed by guard id so a new card always re-measures.
private struct LiveGuardCardSizeKey: PreferenceKey {
    struct Measured: Equatable {
        let guardId: String
        let size: CGSize
    }
    static let defaultValue: Measured? = nil
    static func reduce(value: inout Measured?, nextValue: () -> Measured?) {
        if let next = nextValue() { value = next }
    }
}

extension View {
    /// Mark this view as a clickable part of the live overlay.
    func liveInteractiveRegion(_ name: String) -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: LiveInteractiveRegionKey.self,
                                   value: [name: geo.frame(in: .named(LiveOverlayRootView.space))])
        })
    }
}

struct LiveOverlayRootView: View {
    static let space = "liveOverlay"

    @ObservedObject var model: LiveOverlayModel
    @ReducedMotion private var reduceMotion
    /// Menu bar height on the primary display (0 when it auto-hides).
    let topInset: CGFloat
    let onRegions: @MainActor ([String: CGRect]) -> Void
    let onSteerEditingEnded: @MainActor () -> Void
    /// Dock height when the Dock is at the bottom of the primary display (1b: the
    /// control bar sits `barBottomGap` above it).
    var bottomInset: CGFloat = 0

    /// ComputerUse.anatomy.md: bar `bottom: 20px`; checklist and banner 14 pt below the menu bar.
    static let barBottomGap: CGFloat = 20
    static let topGap: CGFloat = 14
    static let checklistTrailing: CGFloat = 20

    /// Bar and panel frames, which the guard card must not cover (I2).
    @State private var avoidRects: [String: CGRect] = [:]
    @State private var barOffset: CGSize = .zero
    /// The card's frozen placement, per guard id: measured once, then never
    /// moved under the pointer (C2). Until placed the card is invisible and
    /// reports no region.
    @State private var placement: CardPlacement?

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                outlineLayer
                arrowLayer
                if model.pointing { pointingCatcher }

                ControlBarView(model: model, onSteerEditingEnded: onSteerEditingEnded)
                    .liveInteractiveRegion(LiveOverlayRegion.bar)
                    .offset(barOffset)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, bottomInset + Self.barBottomGap)

                TaskPanelView(model: model, onSteerEditingEnded: onSteerEditingEnded)
                    .liveInteractiveRegion(LiveOverlayRegion.panel)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, topInset + Self.topGap)
                    .padding(.trailing, Self.checklistTrailing)

                if model.showsInControlBanner {
                    LiveInControlBanner(model: model)
                        .liveInteractiveRegion(LiveOverlayRegion.banner)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                        .padding(.top, topInset + Self.topGap)
                        .transition(.riseIn())
                }

                if let card = model.guardCard {
                    guardCardLayer(card, screen: geo.size)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(.named(Self.space))
            .onAppear { screenSize = geo.size; placeCardIfNeeded() }
            .onChange(of: geo.size) { _, new in
                // Screen changed: place the card again.
                screenSize = new
                barOffset = .zero
                placement = nil
                placeCardIfNeeded()
            }
        }
        .ignoresSafeArea()
        .animation(Motion.resolved(Motion.rise, reduceMotion: reduceMotion), value: model.showsInControlBanner)
        .accessibilityHidden(true)  // Ruling 101
        .onPreferenceChange(LiveInteractiveRegionKey.self) { named in
            MainActor.assumeIsolated {
                let avoid = named.filter { $0.key != LiveOverlayRegion.guardCard }
                if avoid != avoidRects {
                    let barMoved = avoid[LiveOverlayRegion.bar] != avoidRects[LiveOverlayRegion.bar]
                    avoidRects = avoid
                    if barMoved, placement != nil {
                        // The bar moved: re-place so the card never covers Stop.
                        placement = nil
                        placeCardIfNeeded()
                    }
                }
                onRegions(named)
                moveBarIfNeeded()
            }
        }
        .onChange(of: model.arrow?.point) { _, _ in moveBarIfNeeded() }
        .onChange(of: model.agentPointer) { _, _ in moveBarIfNeeded() }
        .onChange(of: model.outline?.frame) { _, _ in moveBarIfNeeded() }
        .onChange(of: model.state) { _, _ in moveBarIfNeeded() }
        .onPreferenceChange(LiveGuardCardSizeKey.self) { size in
            MainActor.assumeIsolated {
                measured = size
                placeCardIfNeeded()
            }
        }
    }

    private func moveBarIfNeeded() {
        guard model.canRepositionControlBar, screenSize != .zero,
              let current = avoidRects[LiveOverlayRegion.bar] else { return }
        let origin = LiveOverlayGeometry.controlBarOrigin(
            current: current, screen: screenSize, topInset: topInset,
            agentPoints: [model.arrow?.point, model.agentPointer].compactMap { $0 },
            target: model.outline?.frame,
            avoiding: avoidRects.filter { $0.key != LiveOverlayRegion.bar }.map(\.value),
            ownerPointer: model.ownerPointerLocation)
        guard hypot(origin.x - current.minX, origin.y - current.minY) > 1 else { return }
        // Several pointer/target updates can arrive before the next layout.
        // Derive the offset from the bar's unshifted anchor (bottom centre), not
        // the last measured frame, so repeated updates cannot accumulate off-screen.
        barOffset = CGSize(width: origin.x - (screenSize.width - current.width) / 2,
                           height: origin.y - (screenSize.height - bottomInset - Self.barBottomGap - current.height))
    }

    private struct CardPlacement: Equatable {
        let guardId: String
        let origin: CGPoint
        let size: CGSize
        /// The what-box height after any shrink needed to fit.
        let whatMaxHeight: CGFloat
    }

    @State private var screenSize: CGSize = .zero
    @State private var measured: LiveGuardCardSizeKey.Measured?

    @ViewBuilder
    private func guardCardLayer(_ card: GuardCard, screen: CGSize) -> some View {
        let placed = placement?.guardId == card.guardId ? placement : nil
        let view = GuardCardView(model: model, card: card,
                                 whatMaxHeight: placed?.whatMaxHeight ?? GuardCardView.whatMaxHeight)
            .background(GeometryReader { g in
                Color.clear.preference(key: LiveGuardCardSizeKey.self,
                                       value: .init(guardId: card.guardId, size: g.size))
            })
        if let placed {
            view
                .liveInteractiveRegion(LiveOverlayRegion.guardCard)
                .position(x: placed.origin.x + placed.size.width / 2, y: placed.origin.y + placed.size.height / 2)
        } else {
            // Measuring pass: invisible, not clickable, no region reported.
            view
                .opacity(0)
                .allowsHitTesting(false)
                .position(x: screen.width / 2, y: screen.height / 2)
        }
    }

    private func placeCardIfNeeded() {
        guard let card = model.guardCard, let measured, measured.guardId == card.guardId,
              measured.size != .zero, placement?.guardId != card.guardId, screenSize != .zero
        else { return }
        let size = measured.size
        let bar = avoidRects[LiveOverlayRegion.bar]
        var others = avoidRects.filter { $0.key != LiveOverlayRegion.bar }.map(\.value)
        // Keep the agent cursor's "AI Agent · Waiting for you" label readable beside the
        // target (ComputerUse.logic.md:203, Q-07-4). Display only; the card stays frozen.
        if model.showsAgentCursor, let point = model.agentCursor?.point {
            others.append(LiveOverlayGeometry.agentCursorLabelRect(
                at: point, label: model.agentCursorLabel))
        }
        let placed = LiveOverlayGeometry.guardCardPlacement(
            target: card.frame, card: size, screen: screenSize, bar: bar, avoiding: others,
            whatHeight: GuardCardView.whatMaxHeight)
        let shrink = size.height - placed.height
        placement = CardPlacement(guardId: card.guardId, origin: placed.origin,
                                  size: CGSize(width: size.width, height: placed.height),
                                  whatMaxHeight: GuardCardView.whatMaxHeight - shrink)
    }

    // 1b (variant b) has no screen frame: the bar's edge, the ring and the cursor
    // carry the state colour (blue working, orange waiting for you, grey paused).

    @ViewBuilder
    private var outlineLayer: some View {
        if let outline = model.outline {
            let emphasise = model.guardCard?.showingTarget ?? false
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(outline.color, lineWidth: emphasise ? 4 : 2)
                .shadow(color: outline.color.opacity(emphasise ? 0.9 : 0.4), radius: emphasise ? 10 : 4)
                .frame(width: outline.frame.width + 6, height: outline.frame.height + 6)
                .position(x: outline.frame.midX, y: outline.frame.midY)
                .animation(Motion.resolved(.easeOut(duration: 0.15), reduceMotion: reduceMotion), value: outline.frame)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var arrowLayer: some View {
        if model.showsAgentCursor, let arrow = model.agentCursor {
            ForEach(model.visibleAgentPointerHighlights) { highlight in
                AgentPointerHighlightView(color: model.tone.color)
                    .position(highlight.point)
            }
            MovingAgentCursorView(arrow: arrow, label: model.agentCursorLabel, tone: model.tone,
                                  reduceMotion: reduceMotion)
        }
    }

    private var pointingCatcher: some View {
        ZStack(alignment: .top) {
            Theme.scrim.opacity(0.33)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named(Self.space)) { location in
                    model.pick(point: location)
                }
            HStack(spacing: 10) {
                Icon(.pointer, size: 12)
                    .foregroundStyle(Theme.accent)
                Text("Click the thing you mean")
                    .font(.system(size: 12.5, weight: .semibold))
                    .foregroundStyle(Theme.fg1)
                Button("Cancel") { model.cancelPointing() }
                    .buttonStyle(SmallNeutralButtonStyle())
                    .focusable(false)
            }
            .padding(.leading, 12)
            .padding(.trailing, 6)
            .frame(height: 36)
            .background(Capsule().fill(Theme.inputBackground))
            .overlay(Capsule().strokeBorder(Theme.accent.tint(40), lineWidth: 1))
            .themeShadow(.floating)
            // Below the banner when the owner holds the controls.
            .padding(.top, topInset + Self.topGap + (model.showsInControlBanner ? 64 : 0))
        }
    }
}
// MARK: - 13b-2 glue conformances

/// R43 / X8: the executor refuses points on the overlay's controls and lets
/// the agent act through the click-through rest of the panel.
extension LiveOverlayController: OverlayHitTesting {
    var overlayWindowNumbers: Set<Int> { Self.windowNumbers(panelNumber: overlayWindowNumber) }
}

extension LiveOverlayController: LiveOverlayDriving {}
#endif
