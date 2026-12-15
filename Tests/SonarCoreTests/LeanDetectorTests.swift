import Foundation
import Testing
@testable import SonarCore

/// Depth here is in meters of echo path (negative = closer to the screen), sampled at the tracker's ~375 Hz.
/// Sizes come from the iMac lean recording: a lean-in reads about −25 mm, sitting still wobbles ~7 mm.
@Suite struct LeanDetectorTests {
    let dt = 1.0 / 375.0

    func run(_ detector: inout LeanDetector, seconds: Double, depth: (Double) -> Double, from t0: Double = 0) -> [(t: Double, state: LeanState)] {
        var out: [(Double, LeanState)] = []
        var t = t0
        while t < t0 + seconds { out.append((t, detector.update(depth: depth(t), dt: dt))); t += dt }
        return out
    }

    func smooth(_ u: Double) -> Double { let v = max(0, min(1, u)); return v * v * (3 - 2 * v) }

    @Test func leanInFiresOnceLatchesThenReleasesOnSittingBack() {
        var d = LeanDetector()
        // Rest 3 s, lean in 25 mm over 0.4 s, hold 3 s, sit back over 0.4 s, rest 2 s.
        let depth: (Double) -> Double = { t in
            if t < 3 { return 0 }
            if t < 6.4 { return -0.025 * self.smooth((t - 3) / 0.4) }
            return -0.025 * (1 - self.smooth((t - 6.4) / 0.4))
        }
        let trace = run(&d, seconds: 9, depth: depth)
        let leanIns = trace.filter { $0.state.event == .leanIn }
        #expect(leanIns.count == 1)
        #expect(leanIns.first.map { $0.t >= 3 && $0.t < 3.6 } == true)
        #expect(trace.filter { $0.t > 3.8 && $0.t < 6.4 }.allSatisfy { $0.state.isLeaning })
        #expect(trace.filter { $0.t > 7.6 }.allSatisfy { !$0.state.isLeaning })
        #expect(trace.contains { $0.state.event == .sitBack && $0.t > 6.4 && $0.t < 7.6 })
    }

    @Test func breathingAndWobbleNeverTrigger() {
        var d = LeanDetector()
        var rng = SplitMix(seed: 11)
        let trace = run(&d, seconds: 60) { t in
            0.008 * sin(2 * .pi * 0.3 * t) + 0.003 * sin(2 * .pi * 1.1 * t + 1) + 0.002 * (rng.nextUnit() - 0.5)
        }
        #expect(trace.allSatisfy { $0.state.event == nil && !$0.state.isLeaning })
    }

    @Test func slowDriftNeverTriggers() {
        var d = LeanDetector()
        let trace = run(&d, seconds: 40) { t in 0.0014 * t }
        #expect(trace.allSatisfy { $0.state.event == nil })
        let back = run(&d, seconds: 40, depth: { t in 0.056 - 0.0014 * (t - 40) }, from: 40)
        #expect(back.allSatisfy { $0.state.event == nil })
    }

    @Test func heldLeanTimesOutSoItCannotStick() {
        var d = LeanDetector()
        d.timeout = 5
        let trace = run(&d, seconds: 12) { t in t < 2 ? 0 : -0.025 * self.smooth((t - 2) / 0.4) }
        #expect(trace.contains { $0.state.isLeaning })
        #expect(trace.filter { $0.t > 7.6 }.allSatisfy { !$0.state.isLeaning })
        #expect(trace.filter { $0.state.event == .leanIn }.count == 1)
    }

    @Test func leanAmountGrowsWithDeeperLean() {
        var a = LeanDetector(), b = LeanDetector()
        let shallow = run(&a, seconds: 4) { t in t < 2 ? 0 : -0.02 * self.smooth((t - 2) / 0.4) }.last!.state
        let deep = run(&b, seconds: 4) { t in t < 2 ? 0 : -0.04 * self.smooth((t - 2) / 0.4) }.last!.state
        #expect(shallow.isLeaning && deep.isLeaning)
        #expect(deep.lean > shallow.lean + 0.01)
    }
}
