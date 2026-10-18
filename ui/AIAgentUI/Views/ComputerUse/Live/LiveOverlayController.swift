#if os(macOS)
import AppKit
import Combine
import SwiftUI

// Live control overlay window (Task 12).
//
// One borderless, non-activating panel covers the primary display at
// `.screenSaver` level. It is click-through everywhere except the control bar,
// the task panel and the guard card: SwiftUI reports those views' frames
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
            if interactionSuspended { relinquishKeyFocus() }
            updatePassThrough()
        }
    }

    /// The overlay window, so screen capture (Task 9) can exclude it.
    var overlayWindowNumber: Int? { panel?.windowNumber }

    var isVisible: Bool { panel?.isVisible ?? false }

    private var panel: LiveOverlayPanel?
    private var regions = OverlayHitRegions(rects: [])
    private var guardCardRegion = OverlayHitRegions(rects: [], inflation: 0)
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
            .removeDuplicates()
            .sink { [weak self] hasCard in self?.setCountdownRunning(hasCard) }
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
        model.taskText = LivePayload.sanitize(task, max: 1_000)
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
        panel?.orderOut(nil)
    }

    /// Whether `point` (protocol coordinates: top-left of the primary display)
    /// is on a clickable part of the overlay — Task 11 uses this so clicks on
    /// Pause / Stop / the guard card are not mistaken for "owner took over".
    func containsInteractivePoint(_ point: CGPoint) -> Bool {
        guard isVisible else { return false }
        if pointingActive { return true }
        return regions.contains(point)
    }

    /// Real input aimed at the overlay itself (a click on the bar, panel or
    /// guard card, anything while pointing, typing into the steer field). The
    /// owner-input monitor does not count it as taking over.
    func ownsInput(_ event: CGEvent) -> Bool {
        guard isVisible else { return false }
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
        let host = LiveOverlayHostingView(rootView: LiveOverlayRootView(
            model: model,
            topInset: max(0, screen.frame.maxY - screen.visibleFrame.maxY),
            onRegions: { [weak self] rects in
                self?.regions = OverlayHitRegions(rects: rects)
                self?.updatePassThrough()
            },
            onGuardCardFrame: { [weak self] frame in
                self?.guardCardRegion = OverlayHitRegions(rects: frame.map { [$0] } ?? [], inflation: 0)
            },
            onSteerEditingEnded: { [weak self] in self?.relinquishKeyFocus() }
        ))
        host.sizingOptions = []
        p.contentView = host
        p.setFrame(screen.frame, display: false)
        panel = p

        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.refitToPrimaryScreen() }
        }
    }

    private func refitToPrimaryScreen() {
        guard let panel, let screen = NSScreen.screens.first else { return }
        panel.setFrame(screen.frame, display: true)
    }

    // MARK: Click-through

    private func installMonitors() {
        guard monitors.isEmpty else { return }
        let mask: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .rightMouseDragged, .otherMouseDragged]
        if let global = NSEvent.addGlobalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseMoved(event) }
        }) {
            monitors.append(global)
        }
        if let local = NSEvent.addLocalMonitorForEvents(matching: mask, handler: { [weak self] event in
            MainActor.assumeIsolated { self?.mouseMoved(event) }
            return event
        }) {
            monitors.append(local)
        }
    }

    private func removeMonitors() {
        for monitor in monitors { NSEvent.removeMonitor(monitor) }
        monitors.removeAll()
    }

    private func mouseMoved(_ event: NSEvent) {
        let overCard = currentMousePoint().map { guardCardRegion.contains($0) } ?? false
        pointerMoved(event, overGuardCard: overCard)
    }

    /// One pointer movement. Only provably real hardware movement can make the
    /// overlay clickable or arm the guard card's Allow buttons.
    func pointerMoved(_ event: NSEvent, overGuardCard: Bool) {
        let real = LiveOverlayInputFilter.isProvablyRealInput(event)
        updatePassThrough(synthetic: !real)
        if real && overGuardCard { model.guardPointerEntered() }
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

    private func scheduleHide(after seconds: Double) {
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

    /// Mouse buttons, drags, moves and keys: the events that could press a
    /// control or type into the steer field.
    static let gatedTypes: Set<NSEvent.EventType> = [
        .leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp,
        .otherMouseDown, .otherMouseUp, .leftMouseDragged, .rightMouseDragged,
        .otherMouseDragged, .mouseMoved, .keyDown, .keyUp,
    ]
}

final class LiveOverlayPanel: NSPanel {
    /// True while the executor injects input: no gated event is delivered.
    var inputSuspended = false

    override var canBecomeKey: Bool { true }  // the steer text field needs typing
    override var canBecomeMain: Bool { false }

    /// Fail closed: a gated event reaches the overlay's views only if it is
    /// provably real hardware input and the agent is not injecting.
    func shouldDeliver(_ event: NSEvent) -> Bool {
        guard LiveOverlayInputFilter.gatedTypes.contains(event.type) else { return true }
        return !inputSuspended && LiveOverlayInputFilter.isProvablyRealInput(event)
    }

    override func sendEvent(_ event: NSEvent) {
        guard shouldDeliver(event) else { return }
        super.sendEvent(event)
    }
}

/// Lets the first click on the non-key, non-activating panel hit the buttons.
final class LiveOverlayHostingView<Content: View>: NSHostingView<Content> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

// MARK: - Root view

/// Frames of clickable overlay views, in the overlay's coordinate space
/// (= protocol coordinates, since the window covers the primary display).
struct LiveInteractiveRegionKey: PreferenceKey {
    static let defaultValue: [CGRect] = []
    static func reduce(value: inout [CGRect], nextValue: () -> [CGRect]) {
        value.append(contentsOf: nextValue())
    }
}

private struct LiveGuardCardFrameKey: PreferenceKey {
    static let defaultValue: CGRect? = nil
    static func reduce(value: inout CGRect?, nextValue: () -> CGRect?) {
        if let next = nextValue() { value = next }
    }
}

private struct LiveGuardCardSizeKey: PreferenceKey {
    static let defaultValue: CGSize = .zero
    static func reduce(value: inout CGSize, nextValue: () -> CGSize) {
        let next = nextValue()
        if next != .zero { value = next }
    }
}

extension View {
    /// Mark this view as a clickable part of the live overlay.
    func liveInteractiveRegion() -> some View {
        background(GeometryReader { geo in
            Color.clear.preference(key: LiveInteractiveRegionKey.self,
                                   value: [geo.frame(in: .named(LiveOverlayRootView.space))])
        })
    }
}

struct LiveOverlayRootView: View {
    static let space = "liveOverlay"

    @ObservedObject var model: LiveOverlayModel
    /// Menu bar height on the primary display (0 when it auto-hides).
    let topInset: CGFloat
    let onRegions: @MainActor ([CGRect]) -> Void
    /// The guard card's frame (protocol coordinates), nil when none is shown.
    let onGuardCardFrame: @MainActor (CGRect?) -> Void
    let onSteerEditingEnded: @MainActor () -> Void

    @State private var cardSize = CGSize(width: GuardCardView.width, height: 240)

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                screenFrame
                outlineLayer
                arrowLayer
                if model.pointing { pointingCatcher }

                ControlBarView(model: model)
                    .liveInteractiveRegion()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
                    .padding(.top, topInset + 6)

                TaskPanelView(model: model, onSteerEditingEnded: onSteerEditingEnded)
                    .liveInteractiveRegion()
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding(.top, max(topInset + 56, geo.size.height * 0.12))
                    .padding(.trailing, max(16, geo.size.width * 0.02))

                if let card = model.guardCard {
                    let origin = LiveOverlayGeometry.guardCardOrigin(
                        target: card.frame, card: cardSize, screen: geo.size)
                    GuardCardView(model: model, card: card)
                        .background(GeometryReader { g in
                            Color.clear
                                .preference(key: LiveGuardCardSizeKey.self, value: g.size)
                                .preference(key: LiveGuardCardFrameKey.self,
                                            value: g.frame(in: .named(Self.space)))
                        })
                        .liveInteractiveRegion()
                        .position(x: origin.x + cardSize.width / 2, y: origin.y + cardSize.height / 2)
                        .transition(.opacity)
                }
            }
            .frame(width: geo.size.width, height: geo.size.height, alignment: .topLeading)
            .coordinateSpace(.named(Self.space))
        }
        .ignoresSafeArea()
        .onPreferenceChange(LiveInteractiveRegionKey.self) { rects in
            MainActor.assumeIsolated { onRegions(rects) }
        }
        .onPreferenceChange(LiveGuardCardFrameKey.self) { frame in
            MainActor.assumeIsolated { onGuardCardFrame(frame) }
        }
        .onPreferenceChange(LiveGuardCardSizeKey.self) { size in
            MainActor.assumeIsolated {
                if size != .zero && size != cardSize { cardSize = size }
            }
        }
        .animation(.easeOut(duration: 0.08), value: model.guardCard?.guardId)
    }

    private var frameColor: Color { model.isFrameRed ? LiveOverlayPalette.red : LiveOverlayPalette.purple }

    private var screenFrame: some View {
        ZStack {
            Rectangle()
                .strokeBorder(frameColor.opacity(0.35), lineWidth: 14)
                .blur(radius: 10)
            Rectangle()
                .strokeBorder(frameColor, lineWidth: 4)
        }
        .animation(.easeOut(duration: 0.08), value: model.isFrameRed)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var outlineLayer: some View {
        if let outline = model.outline {
            let emphasise = model.guardCard?.showingTarget ?? false
            RoundedRectangle(cornerRadius: 4)
                .strokeBorder(outline.color, lineWidth: emphasise ? 4 : 2)
                .shadow(color: outline.color.opacity(emphasise ? 0.9 : 0.4), radius: emphasise ? 10 : 4)
                .frame(width: outline.frame.width + 6, height: outline.frame.height + 6)
                .position(x: outline.frame.midX, y: outline.frame.midY)
                .animation(.easeOut(duration: 0.15), value: outline.frame)
                .allowsHitTesting(false)
        }
    }

    @ViewBuilder
    private var arrowLayer: some View {
        if let arrow = model.arrow {
            AgentCursorView(label: arrow.label,
                            color: model.isFrameRed ? LiveOverlayPalette.red : LiveOverlayPalette.purple)
                .position(LiveOverlayGeometry.arrowCenter(forTip: arrow.point))
                // Glide 200 ms ease-out (spec: 150–250 ms), tip on the target centre.
                .animation(.easeOut(duration: 0.2), value: arrow.point)
        }
    }

    private var pointingCatcher: some View {
        ZStack(alignment: .top) {
            Color.black.opacity(0.06)
                .contentShape(Rectangle())
                .onTapGesture(coordinateSpace: .named(Self.space)) { location in
                    model.pick(point: location)
                }
            HStack(spacing: 8) {
                Text("Click the thing you mean")
                    .font(.system(size: 12, weight: .semibold))
                Button("Cancel") { model.cancelPointing() }
                    .buttonStyle(.plain)
                    .focusable(false)
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 3)
                    .background(Capsule().fill(Color.white.opacity(0.2)))
            }
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(LiveOverlayPalette.purple))
            .padding(.top, topInset + 52)
        }
    }
}
#endif
