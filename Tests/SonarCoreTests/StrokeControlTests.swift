import Foundation
import Testing
@testable import SonarCore

@Suite struct StrokeControlTests {
    /// Plays smooth strokes (dx, dy, start, duration) and returns where the pointer ends up.
    func play(_ strokes: [(x: Double, y: Double, at: Double, for: Double)], seconds: Double, straighten: Bool = true) -> (x: Double, y: Double, seen: [StrokeControl.Motion], swipes: Int) {
        var c = StrokeControl(), x = 0.0, y = 0.0, seen: [StrokeControl.Motion] = []; let dt = 1.0 / 120
        c.straighten = straighten
        func s(_ t: Double, _ a: Double, _ d: Double) -> Double { let u = min(1, max(0, (t - a) / d)); return u * u * (3 - 2 * u) }
        for i in 0..<Int(seconds / dt) {
            let t = Double(i) * dt; var dx = 0.0, dy = 0.0
            for k in strokes { let g = s(t + dt, k.at, k.for) - s(t, k.at, k.for); dx += k.x * g; dy += k.y * g }
            let o = c.process(dx: dx, dy: dy, dt: dt); x += o.dx; y += o.dy
            if c.motion != seen.last { seen.append(c.motion) }
        }
        return (x, y, seen, c.swipes)
    }
    @Test func aSwipeGoesFurtherThanTheHand() {
        let r = play([(-0.15, 0, 0.2, 0.25)], seconds: 2)
        #expect(r.x < -0.2, "x \(r.x)"); #expect(r.swipes == 1); #expect(r.seen.contains(.left))
    }
    @Test func theTripBackIsIgnoredSoSwipesAddUp() {
        let one = play([(-0.15, 0, 0.2, 0.25)], seconds: 2).x
        let r = play([(-0.15, 0, 0.2, 0.25), (0.15, 0, 0.55, 0.3), (-0.15, 0, 1.05, 0.25)], seconds: 3)
        #expect(r.x < 1.7 * one, "two swipes \(r.x), one \(one)"); #expect(r.seen.contains(.back))
    }
    @Test func slowMovementFollowsBothWays() {
        let r = play([(0.08, 0, 0.2, 0.8), (-0.08, 0, 1.2, 0.8)], seconds: 2.6)
        #expect(abs(r.x) < 0.015, "x \(r.x)"); #expect(r.swipes == 0)
    }
    @Test func aFastSwipeTheOtherWayAfterAPauseCounts() {
        let r = play([(-0.15, 0, 0.2, 0.25), (0.15, 0, 1.6, 0.25)], seconds: 3.5)
        #expect(abs(r.x) < 0.05, "x \(r.x)"); #expect(r.swipes == 2)
    }
    @Test func aSidewaysStrokeStaysLevel() {
        let r = play([(0.10, 0.06, 0.2, 0.5)], seconds: 1.5)
        #expect(abs(r.y) < 0.15 * abs(r.x), "\(r.x) \(r.y)")
    }
    @Test func pushAndPullAreNamed() {
        #expect(play([(0.01, -0.12, 0.2, 0.6)], seconds: 1.5).seen.contains(.push))
        #expect(play([(0.01, 0.12, 0.2, 0.6)], seconds: 1.5).seen.contains(.pull))
    }
    @Test func aDiagonalMovesBothWaysAtOnce() {
        for (sx, sy) in [(1.0, -1.0), (-1.0, -1.0), (1.0, 1.0), (-1.0, 1.0)] {
            let r = play([(sx * 0.04, sy * 0.12, 0.2, 0.6)], seconds: 1.5)
            #expect(r.x * sx > 0.028 && r.y * sy > 0.085, "\(r.x) \(r.y)")
            #expect(r.seen.contains(.init(sideways: Int(sx), depth: Int(sy))))
        }
    }
    @Test func aDiagonalSwipeGlidesAlongItsOwnLine() {
        let r = play([(0.06, -0.17, 0.2, 0.25)], seconds: 2)
        #expect(r.swipes == 1); #expect(r.y < -0.2, "\(r.y)")
        #expect(abs(r.x / r.y) > 0.2 && abs(r.x / r.y) < 0.5, "\(r.x) \(r.y)")
    }
    @Test func pushStaysStraight() {
        let r = play([(0.01, -0.12, 0.2, 0.6)], seconds: 1.5)
        #expect(abs(r.x) < 0.003, "\(r.x)")
    }
    /// Curving from sideways into a push must not jump: no tick may move much more than the hand does.
    @Test func curvingIsSmooth() {
        var c = StrokeControl(), last = 0.0, jump = 0.0; let dt = 1.0 / 120
        for i in 0..<120 {
            let a = Double(i) / 120 * .pi / 2, v = 0.2 * dt
            let o = c.process(dx: v * cos(a), dy: -v * sin(a), dt: dt), s = hypot(o.dx, o.dy)
            if i > 10 { jump = max(jump, abs(s - last)) }
            last = s
        }
        #expect(jump < 0.12 * 0.2 * dt, "\(jump / (0.2 * dt))")
    }
    @Test func freeMovementKeepsEveryAngle() {
        for degrees in stride(from: 0.0, to: 360, by: 15) {
            let a = degrees * .pi / 180, r = play([(0.1 * cos(a), 0.1 * sin(a), 0.2, 0.8)], seconds: 1.6, straighten: false)
            let off = abs(atan2(r.y * cos(a) - r.x * sin(a), r.x * cos(a) + r.y * sin(a))) * 180 / .pi
            #expect(off < 1, "\(degrees)° came out \(off)° off")
        }
    }
}
