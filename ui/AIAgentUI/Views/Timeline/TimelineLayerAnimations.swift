//
//  TimelineLayerAnimations.swift
//  AIAgentUI
//
//  Session 4. The chat timeline's looping indicators (the live node's halo, the spinner, the
//  breathing dots and the thinking wave) animate on Core Animation layers. A SwiftUI animation
//  that never ends (repeatForever, or a per-frame TimelineView) makes the hosting view lay the
//  whole thread out again on every frame: measured at 2k–24k layout passes a second while idle.
//  The render server runs these instead, so an idle timeline costs the main thread nothing.
//  Each view keeps its SwiftUI drawing for Reduce Motion and snapshots (no loop there).
//

#if os(macOS)
import AppKit
import SwiftUI

enum TimelineLoop: Equatable {
    /// The live node's halo: scale 1 → 1.9, opacity .55 → 0, 1.6 s.
    case halo
    /// A quarter arc over a faint track, one turn per `Motion.spinnerPeriod`.
    case spinner(track: Color)
    /// Three 3.5 pt dots breathing over 1.2 s, each .18 s behind the last.
    case dots
    /// The thinking underline: a 25 pt sine wave drifting 50 pt left every 1.15 s.
    case wave
    /// The header's live ring: scale 1 ↔ 1.15, opacity .35 ↔ .7, 0.8 s each way.
    case ring
}

struct TimelineLoopLayer: NSViewRepresentable {
    let loop: TimelineLoop
    let color: Color

    func makeNSView(context: Context) -> TimelineLoopView { TimelineLoopView(loop: loop) }

    func updateNSView(_ view: TimelineLoopView, context: Context) {
        view.colors = (NSColor(color), { if case .spinner(let track) = loop { return NSColor(track) }; return nil }())
    }
}

final class TimelineLoopView: NSView {
    static let animationKey = "aiagent.loop"

    let loop: TimelineLoop
    var colors: (main: NSColor, track: NSColor?) = (.controlAccentColor, nil) {
        didSet { needsDisplay = true }
    }
    private var shapes: [CAShapeLayer] = []
    private var builtSize: CGSize = .zero

    init(loop: TimelineLoop) {
        self.loop = loop
        super.init(frame: .zero)
        wantsLayer = true
        setAccessibilityElement(false)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override var wantsUpdateLayer: Bool { true }

    /// Colors resolve for the view's own appearance (light or dark).
    override func updateLayer() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            let main = colors.main.cgColor
            let track = colors.track?.cgColor
            for (index, shape) in shapes.enumerated() {
                switch loop {
                case .dots: shape.fillColor = main
                case .spinner: shape.strokeColor = index == 0 ? track : main
                case .halo, .wave, .ring: shape.strokeColor = main
                }
            }
        }
    }

    override func layout() {
        super.layout()
        guard bounds.size != builtSize, bounds.width > 0, bounds.height > 0 else { return }
        builtSize = bounds.size
        build()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, builtSize != .zero { build() }
    }

    /// Clicks go to the timeline row under the indicator.
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    private func build() {
        guard let layer else { return }
        layer.sublayers?.forEach { $0.removeFromSuperlayer() }
        layer.mask = nil
        shapes = []
        let size = bounds.size
        switch loop {
        case .halo: buildHalo(in: layer, size: size)
        case .spinner: buildSpinner(in: layer, size: size)
        case .dots: buildDots(in: layer, size: size)
        case .wave: buildWave(in: layer, size: size)
        case .ring: buildRing(in: layer, size: size)
        }
        needsDisplay = true
    }

    private func shape(_ path: CGPath, frame: CGRect) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.frame = frame
        shape.path = path
        shape.fillColor = nil
        shapes.append(shape)
        return shape
    }

    private func repeating(_ animation: CAAnimation) -> CAAnimation {
        animation.repeatCount = .infinity
        animation.isRemovedOnCompletion = false
        return animation
    }

    private func buildHalo(in layer: CALayer, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let ring = shape(CGPath(ellipseIn: rect.insetBy(dx: 0.75, dy: 0.75), transform: nil), frame: rect)
        ring.lineWidth = 1.5
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 1.9
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.55
        fade.toValue = 0
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 1.6
        group.timingFunction = CAMediaTimingFunction(name: .easeOut)
        ring.opacity = 0
        ring.add(repeating(group), forKey: Self.animationKey)
        layer.addSublayer(ring)
    }

    private func buildSpinner(in layer: CALayer, size: CGSize) {
        let side = min(size.width, size.height) - 1.6
        let rect = CGRect(x: (size.width - side) / 2, y: (size.height - side) / 2, width: side, height: side)
        let local = CGRect(origin: .zero, size: rect.size)
        let track = shape(CGPath(ellipseIn: local, transform: nil), frame: rect)
        track.lineWidth = 1.6
        let arc = shape(CGPath(ellipseIn: local, transform: nil), frame: rect)
        arc.lineWidth = 1.6
        arc.strokeStart = 0
        arc.strokeEnd = 0.25
        let turn = CABasicAnimation(keyPath: "transform.rotation.z")
        turn.fromValue = Double.pi / 4
        turn.toValue = Double.pi / 4 - 2 * Double.pi          // clockwise on screen
        turn.duration = Motion.spinnerPeriod
        turn.timingFunction = CAMediaTimingFunction(name: .linear)
        arc.add(repeating(turn), forKey: Self.animationKey)
        layer.addSublayer(track)
        layer.addSublayer(arc)
    }

    private func buildDots(in layer: CALayer, size: CGSize) {
        let diameter: CGFloat = 3.5
        let spacing: CGFloat = 2
        let width = diameter * 3 + spacing * 2
        let y = (size.height - diameter) / 2
        let start = CACurrentMediaTime()
        for index in 0..<3 {
            let x = (size.width - width) / 2 + CGFloat(index) * (diameter + spacing)
            let frame = CGRect(x: x, y: y, width: diameter, height: diameter)
            let dot = shape(CGPath(ellipseIn: CGRect(origin: .zero, size: frame.size), transform: nil), frame: frame)
            let fade = CABasicAnimation(keyPath: "opacity")
            fade.fromValue = 0.35
            fade.toValue = 1
            let grow = CABasicAnimation(keyPath: "transform.scale")
            grow.fromValue = 0.85
            grow.toValue = 1
            let group = CAAnimationGroup()
            group.animations = [fade, grow]
            group.duration = 0.6                               // half of the 1.2 s breath
            group.autoreverses = true
            group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            group.beginTime = start + Double(index) * 0.18
            group.fillMode = .backwards
            dot.opacity = 0.35
            dot.add(repeating(group), forKey: Self.animationKey)
            layer.addSublayer(dot)
        }
    }

    private func buildRing(in layer: CALayer, size: CGSize) {
        let rect = CGRect(origin: .zero, size: size)
        let ring = shape(CGPath(ellipseIn: rect.insetBy(dx: 0.75, dy: 0.75), transform: nil), frame: rect)
        ring.lineWidth = 1.5
        let scale = CABasicAnimation(keyPath: "transform.scale")
        scale.fromValue = 1
        scale.toValue = 1.15
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0.35
        fade.toValue = 0.7
        let group = CAAnimationGroup()
        group.animations = [scale, fade]
        group.duration = 0.8
        group.autoreverses = true
        group.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        ring.opacity = 0.35
        ring.add(repeating(group), forKey: Self.animationKey)
        layer.addSublayer(ring)
    }

    private func buildWave(in layer: CALayer, size: CGSize) {
        let wavelength: CGFloat = 25
        let drift: CGFloat = 50
        let path = CGMutablePath()
        let span = size.width + drift
        for step in 0...Int(span) {
            let x = CGFloat(step)
            let point = CGPoint(x: x, y: size.height / 2 + sin(x / wavelength * 2 * .pi) * 2.75)
            if step == 0 { path.move(to: point) } else { path.addLine(to: point) }
        }
        let line = shape(path, frame: CGRect(x: 0, y: 0, width: span, height: size.height))
        line.lineWidth = 1.5
        line.lineCap = .round
        let slide = CABasicAnimation(keyPath: "transform.translation.x")
        slide.fromValue = 0
        slide.toValue = -drift
        slide.duration = 1.15
        slide.timingFunction = CAMediaTimingFunction(name: .linear)
        line.add(repeating(slide), forKey: Self.animationKey)
        layer.masksToBounds = true
        layer.addSublayer(line)
        let fade = CAGradientLayer()
        fade.frame = CGRect(origin: .zero, size: size)
        fade.startPoint = CGPoint(x: 0, y: 0.5)
        fade.endPoint = CGPoint(x: 1, y: 0.5)
        // A layer mask uses only alpha. Keep the wave's theme color and fade its edges.
        let transparent = colors.main.withAlphaComponent(0).cgColor
        let opaque = colors.main.withAlphaComponent(1).cgColor
        fade.colors = [transparent, opaque, opaque, transparent]
        fade.locations = [0, 0.15, 0.85, 1]
        layer.mask = fade
    }
}
#endif
