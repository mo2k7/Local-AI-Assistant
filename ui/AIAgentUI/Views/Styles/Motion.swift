//
//  Motion.swift
//  AIAgentUI
//
//  Redesign (T00) motion constants (`foundations/tokens.md` §6) and the
//  shared transitions. Motion only: nothing here decides anything.
//
//  Reduce Motion: every move or scale becomes a 150 ms opacity fade and loops
//  stop. Read it with `@ReducedMotion` (system setting, or the preview override
//  `.forceReducedMotion()`).
//

import SwiftUI

enum Motion {
    /// `cubic-bezier(.2,.8,.2,1)`, the prototypes' snappy curve.
    static func snappyCurve(duration: Double) -> Animation {
        .timingCurve(0.2, 0.8, 0.2, 1, duration: duration)
    }

    // MARK: Durations

    static let fastDuration: Double = 0.15
    static let riseDuration: Double = 0.25
    static let popDuration: Double = 0.25
    static let slideDuration: Double = 0.3
    static let crossFadeDuration: Double = 0.3
    static let flashDuration: Double = 1.4
    static let spinnerPeriod: Double = 0.8
    static let breathePeriod: Double = 1.2
    static let scanPeriod: Double = 1.6

    // MARK: Animations

    /// Hover: 150 ms ease, fill/stroke opacity only.
    static let hover = Animation.easeOut(duration: fastDuration)
    /// Press: 150 ms, scale 0.98.
    static let press = Animation.easeOut(duration: fastDuration)
    /// Segment / toggle: 150 ms snappy.
    static let segment = snappyCurve(duration: fastDuration)
    /// Rise in (nodes, cards, inline editors, menus): 250 ms snappy curve.
    static let rise = snappyCurve(duration: riseDuration)
    /// Sheet / popover pop: 250 ms spring.
    static let pop = Animation.spring(response: popDuration, dampingFraction: 0.9)
    /// Notification slide: 300 ms.
    static let slide = snappyCurve(duration: slideDuration)
    /// State cross-fade: 300 ms.
    static let crossFade = Animation.easeInOut(duration: crossFadeDuration)
    /// The Reduce Motion replacement for every move or scale: 150 ms fade.
    static let reducedFade = Animation.easeInOut(duration: fastDuration)

    // MARK: Distances

    static let pressScale: CGFloat = 0.98
    static let riseOffset: CGFloat = 4
    static let popScale: CGFloat = 0.96
    static let slideOffset: CGFloat = 28
    static let breatheScale: CGFloat = 1.15
    static let breatheMinOpacity: Double = 0.7
    static let scanMinOpacity: Double = 0.55
    static let flashRingWidth: CGFloat = 3

    /// `animation`, or the 150 ms fade under Reduce Motion.
    static func resolved(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? reducedFade : animation
    }

    /// A looping animation, or `nil` (no loop) under Reduce Motion.
    static func loop(_ animation: Animation, reduceMotion: Bool) -> Animation? {
        reduceMotion ? nil : animation
    }
}

// MARK: - Reduce Motion

private struct ForceReducedMotionKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    /// Forces Reduce Motion on for a subtree (previews, tests). The system
    /// setting can't be turned off by this, only on.
    var forceReducedMotion: Bool {
        get { self[ForceReducedMotionKey.self] }
        set { self[ForceReducedMotionKey.self] = newValue }
    }
}

extension View {
    /// Renders the subtree as if Reduce Motion were on.
    func forceReducedMotion(_ on: Bool = true) -> some View {
        environment(\.forceReducedMotion, on)
    }
}

/// True when the system Reduce Motion setting is on or the subtree forces it.
@propertyWrapper
struct ReducedMotion: DynamicProperty {
    @Environment(\.accessibilityReduceMotion) private var system
    @Environment(\.forceReducedMotion) private var forced

    init() {}

    var wrappedValue: Bool { system || forced }
}

// MARK: - Transitions

/// Rise in: translateY 4 → 0 + fade, 250 ms. Reduce Motion: 150 ms fade.
struct RiseInTransition: Transition {
    var offset: CGFloat = Motion.riseOffset

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(MotionTransitionEffect(kind: .rise(offset), phase: phase))
    }
}

/// Sheet / popover pop: scale 0.96 → 1 + fade, 250 ms spring. Reduce Motion: 150 ms fade.
struct PopInTransition: Transition {
    var scale: CGFloat = Motion.popScale

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(MotionTransitionEffect(kind: .pop(scale), phase: phase))
    }
}

/// Notification slide: translateX 28 → 0 + fade, 300 ms. Reduce Motion: 150 ms fade.
struct SlideInTrailingTransition: Transition {
    var distance: CGFloat = Motion.slideOffset

    func body(content: Content, phase: TransitionPhase) -> some View {
        content.modifier(MotionTransitionEffect(kind: .slide(distance), phase: phase))
    }
}

extension Transition where Self == RiseInTransition {
    /// Use inside `withAnimation` (any animation); the transition sets its own timing.
    static func riseIn(offset: CGFloat = Motion.riseOffset) -> RiseInTransition {
        RiseInTransition(offset: offset)
    }
}

extension Transition where Self == PopInTransition {
    static func popIn(scale: CGFloat = Motion.popScale) -> PopInTransition {
        PopInTransition(scale: scale)
    }
}

extension Transition where Self == SlideInTrailingTransition {
    static func slideInTrailing(distance: CGFloat = Motion.slideOffset) -> SlideInTrailingTransition {
        SlideInTrailingTransition(distance: distance)
    }
}

private struct MotionTransitionEffect: ViewModifier {
    enum Kind {
        case rise(CGFloat)
        case pop(CGFloat)
        case slide(CGFloat)

        var animation: Animation {
            switch self {
            case .rise: return Motion.rise
            case .pop: return Motion.pop
            case .slide: return Motion.slide
            }
        }
    }

    let kind: Kind
    let phase: TransitionPhase
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        let hidden = !phase.isIdentity
        let moves = hidden && !reduceMotion
        content
            .opacity(hidden ? 0 : 1)
            .offset(x: moves ? xOffset : 0, y: moves ? yOffset : 0)
            .scaleEffect(moves ? scale : 1)
            .animation(Motion.resolved(kind.animation, reduceMotion: reduceMotion), value: phase)
    }

    private var xOffset: CGFloat {
        if case .slide(let distance) = kind { return distance }
        return 0
    }

    private var yOffset: CGFloat {
        if case .rise(let offset) = kind { return offset }
        return 0
    }

    private var scale: CGFloat {
        if case .pop(let scale) = kind { return scale }
        return 1
    }
}

// MARK: - Loops (stop under Reduce Motion)

private struct BreathingModifier: ViewModifier {
    let isActive: Bool
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        if isActive && !reduceMotion {
            content.phaseAnimator([false, true]) { view, up in
                view
                    .scaleEffect(up ? Motion.breatheScale : 1)
                    .opacity(up ? 1 : Motion.breatheMinOpacity)
            } animation: { _ in
                .easeInOut(duration: Motion.breathePeriod / 2)
            }
        } else {
            content
        }
    }
}

private struct ScanningModifier: ViewModifier {
    let isActive: Bool
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        if isActive && !reduceMotion {
            content.phaseAnimator([false, true]) { view, bright in
                view.opacity(bright ? 1 : Motion.scanMinOpacity)
            } animation: { _ in
                .easeInOut(duration: Motion.scanPeriod / 2)
            }
        } else {
            content
        }
    }
}

private struct FlashRingModifier<Trigger: Equatable & Sendable>: ViewModifier {
    let trigger: Trigger
    let cornerRadius: CGFloat
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        content.keyframeAnimator(initialValue: 0.0, trigger: trigger) { view, strength in
            view.overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .stroke(Theme.flashRing.opacity(strength), lineWidth: Motion.flashRingWidth)
                    .padding(-Motion.flashRingWidth / 2)
                    .allowsHitTesting(false)
            }
        } keyframes: { _ in
            KeyframeTrack {
                if reduceMotion {
                    // No pulse: the ring shows, holds, then fades in 150 ms.
                    MoveKeyframe(1.0)
                    LinearKeyframe(1.0, duration: Motion.flashDuration)
                    LinearKeyframe(0.0, duration: Motion.fastDuration)
                } else {
                    // 1.4 s ease-out, twice.
                    MoveKeyframe(1.0)
                    CubicKeyframe(0.0, duration: Motion.flashDuration)
                    MoveKeyframe(1.0)
                    CubicKeyframe(0.0, duration: Motion.flashDuration)
                }
            }
        }
    }
}

extension View {
    /// Breathing (scale 1 → 1.15, opacity .7 → 1) while `isActive`; still under Reduce Motion.
    func breathing(_ isActive: Bool = true) -> some View {
        modifier(BreathingModifier(isActive: isActive))
    }

    /// Slow opacity scan (.55 ↔ 1, 1.6 s) while `isActive`; still under Reduce Motion.
    func scanning(_ isActive: Bool = true) -> some View {
        modifier(ScanningModifier(isActive: isActive))
    }

    /// Flash ring (`0 0 0 3px rgba(0,122,255,.5)` → 0, 1.4 s ×2) each time `trigger` changes.
    func flashRing<T: Equatable & Sendable>(trigger: T, cornerRadius: CGFloat) -> some View {
        modifier(FlashRingModifier(trigger: trigger, cornerRadius: cornerRadius))
    }

    /// Animates `value` changes with `animation`, or the 150 ms fade under Reduce Motion.
    func motionAnimation<V: Equatable>(_ animation: Animation, value: V) -> some View {
        modifier(MotionAnimationModifier(animation: animation, value: value))
    }
}

private struct MotionAnimationModifier<V: Equatable>: ViewModifier {
    let animation: Animation
    let value: V
    @ReducedMotion private var reduceMotion

    func body(content: Content) -> some View {
        content.animation(Motion.resolved(animation, reduceMotion: reduceMotion), value: value)
    }
}
