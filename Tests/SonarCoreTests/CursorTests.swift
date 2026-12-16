import Foundation
import Testing
@testable import SonarCore

@Suite struct OneEuroFilterTests {
    @Test func reducesJitterOnConstantSignal() {
        var f = OneEuroFilter(minCutoff: 1.0, beta: 0, derivativeCutoff: 1.0)
        var rng = SplitMix(seed: 3)
        var raw: [Double] = [], out: [Double] = []
        for _ in 0..<500 {
            let v = 5.0 + (rng.nextUnit() - 0.5)
            raw.append(v); out.append(f.filter(v, dt: 0.01))
        }
        func variance(_ x: ArraySlice<Double>) -> Double { let m = x.reduce(0, +) / Double(x.count); return x.map { ($0 - m) * ($0 - m) }.reduce(0, +) / Double(x.count) }
        #expect(variance(out[100...]) < 0.1 * variance(raw[100...]))
    }

    @Test func highBetaFollowsFastRampWithLittleLag() {
        var f = OneEuroFilter(minCutoff: 1.0, beta: 5.0, derivativeCutoff: 1.0)
        var last = 0.0
        for i in 0..<200 { last = f.filter(Double(i) * 0.05, dt: 0.01) }
        #expect(abs(last - 199 * 0.05) < 0.2)
    }
}

@Suite struct CursorMapperTests {
    @Test func leftHeadMovesCursorLeftAndLeanInMovesItDown() {
        var m = CursorMapper(gainX: 25, gainY: 12.5, recenterSeconds: 0)
        _ = m.update(lateral: 0, depth: 0, dt: 0.01)
        var p = CursorPoint(x: 0.5, y: 0.5)
        for _ in 0..<200 { p = m.update(lateral: -0.01, depth: -0.01, dt: 0.01) }
        #expect(p.x < 0.3)
        #expect(p.y > 0.6)
    }

    @Test func recenterReturnsToMiddleAndOutputIsClamped() {
        var m = CursorMapper(gainX: 25, gainY: 12.5, recenterSeconds: 0)
        _ = m.update(lateral: 0, depth: 0, dt: 0.01)
        var p = CursorPoint(x: 0.5, y: 0.5)
        for _ in 0..<300 { p = m.update(lateral: 0.5, depth: -0.5, dt: 0.01) }
        #expect(p.x == 1 && p.y == 1)
        m.recenter()
        p = m.update(lateral: 0.5, depth: -0.5, dt: 0.01)
        #expect(abs(p.x - 0.5) < 0.02 && abs(p.y - 0.5) < 0.02)
    }

    @Test func autoRecenterPullsHeldOffsetBackToCenter() {
        var m = CursorMapper(gainX: 25, gainY: 12.5, recenterSeconds: 2)
        _ = m.update(lateral: 0, depth: 0, dt: 0.01)
        var p = CursorPoint(x: 0.5, y: 0.5)
        for _ in 0..<1500 { p = m.update(lateral: 0.01, depth: 0, dt: 0.01) }
        #expect(abs(p.x - 0.5) < 0.05)
    }
}

@Suite struct OneEuroPointTests {
    @Test func aDiagonalStaysStraight() {
        var f = OneEuroPoint(minCutoff: 3, beta: 0.004); var worst = 0.0
        for i in 0..<120 {
            let u = Double(i) / 119, s = u * u * (3 - 2 * u), p = f.filter(x: 900 * s, y: 300 * s, dt: 1 / 120)
            worst = max(worst, abs(p.y - p.x / 3))
        }
        #expect(worst < 0.01, "\(worst)")
    }
}
