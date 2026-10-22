#if os(macOS)
import Foundation
import Testing
@testable import AIAgentApp

@Test func pointerMotionRetargetsContinuouslyAndSettlesWithoutQueue() {
    var motion = AgentPointerMotion(point: .zero, time: 0)
    motion.retarget(CGPoint(x: 800, y: 400), at: 0)
    let before = motion.sample(at: 0.1)
    motion.retarget(CGPoint(x: 200, y: 600), at: 0.1)
    let after = motion.sample(at: 0.1)
    #expect(before.point == after.point)
    #expect(abs(before.velocity.x - after.velocity.x) < 0.0001)
    #expect(abs(before.velocity.y - after.velocity.y) < 0.0001)
    for index in 1...100 {
        motion.retarget(CGPoint(x: index * 3, y: index * 2), at: 0.1 + Double(index) * 0.002)
    }
    #expect(motion.sample(at: 1).point == CGPoint(x: 300, y: 200))
    #expect(motion.sample(at: 1).velocity == .zero)
}

@Test func pointerMotionUsesDistanceAndHonoursReducedMotion() {
    var small = AgentPointerMotion(point: .zero, time: 0)
    var large = small
    small.retarget(CGPoint(x: 10, y: 0), at: 0)
    large.retarget(CGPoint(x: 1400, y: 800), at: 0)
    #expect(small.duration < large.duration)
    #expect(large.duration <= 0.4)
    #expect(large.sample(at: 0).velocity == .zero)
    for index in 0...100 {
        let p = large.sample(at: Double(index) / 100).point
        #expect(p.x.isFinite && p.y.isFinite)
    }
    large.retarget(CGPoint(x: 80, y: 90), at: 0.2, animated: false)
    #expect(large.sample(at: 0.2).point == CGPoint(x: 80, y: 90))
    #expect(large.sample(at: 0.2).velocity == .zero)
    large.retarget(CGPoint(x: CGFloat.infinity, y: 1), at: 0.3)
    #expect(large.sample(at: 0.3).point == CGPoint(x: 80, y: 90))
}
#endif
