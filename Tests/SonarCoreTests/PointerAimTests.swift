import CoreGraphics
import Testing
@testable import SonarCore

@Suite struct PointerAimTests {
    let button = CGRect(x: 100, y: 100, width: 60, height: 24)
    func drive(_ m: inout TargetMagnet, from p0: CGPoint, velocity v: CGVector, seconds: Double, targets: [CGRect]) -> CGPoint {
        var p = p0; let dt = 1.0 / 120
        for _ in 0..<Int(seconds / dt) { let s = m.adjust(pointer: p, step: CGVector(dx: v.dx * dt, dy: v.dy * dt), targets: targets, dt: dt); p.x += s.dx; p.y += s.dy }
        return p
    }
    @Test func slowNearMissLandsOnTheButton() {
        var m = TargetMagnet()
        let p = drive(&m, from: CGPoint(x: 60, y: 135), velocity: CGVector(dx: 60, dy: 0), seconds: 0.8, targets: [button])
        #expect(button.contains(p), "\(p)")
    }
    @Test func swayDoesNotKnockItOff() {
        var m = TargetMagnet(), p = drive(&m, from: CGPoint(x: 120, y: 110), velocity: .zero, seconds: 0.5, targets: [button])
        for i in 0..<8 { p = drive(&m, from: p, velocity: CGVector(dx: i % 2 == 0 ? 50 : -50, dy: 20), seconds: 0.3, targets: [button]) }
        #expect(button.contains(p), "\(p)")
    }
    @Test func aDeliberatePushLeaves() {
        var m = TargetMagnet()
        let a = drive(&m, from: CGPoint(x: 120, y: 110), velocity: .zero, seconds: 0.5, targets: [button])
        let p = drive(&m, from: a, velocity: CGVector(dx: 400, dy: 0), seconds: 0.5, targets: [button])
        #expect(p.x > 230, "\(p)")
    }
    @Test func fastMovesPassStraightThrough() {
        var m = TargetMagnet()
        let p = drive(&m, from: CGPoint(x: -400, y: 112), velocity: CGVector(dx: 1500, dy: 0), seconds: 0.6, targets: [button])
        #expect(p.x > 440, "\(p)")
    }
    @Test func clickLandsWhereThePointerRestedBeforeReachingToTap() {
        var r = RestSpot(), t = 0.0
        while t < 0.5 { r.update(CGPoint(x: 10, y: 10), at: t); t += 0.01 }
        while t < 1.0 { r.update(CGPoint(x: 10 + (t - 0.5) * 300, y: 10), at: t); t += 0.01 }
        #expect(r.recent(at: t) == CGPoint(x: 10, y: 10))
        #expect(r.recent(at: t + 3) == nil)
    }
    func clicks(_ bursts: [(Double, Double)], seconds: Double = 3) -> Int {
        var f = FlickDetector(), n = 0
        for i in 0..<Int(seconds * 375) { let t = Double(i) / 375; if f.process(strength: bursts.contains { t > $0.0 && t < $0.1 } ? 5 : 1, dt: 1 / 375.0) { n += 1 } }
        return n
    }
    @Test func onlyADoubleFlickClicks() {
        #expect(clicks([(1, 1.15), (1.35, 1.5)]) == 1)
        #expect(clicks([(1, 1.15)]) == 0)
        #expect(clicks([(1, 1.15), (1.35, 2.5)]) == 0)
        #expect(clicks([(0.5, 0.98), (1, 1.15), (1.3, 1.45)]) == 0)
    }
}
