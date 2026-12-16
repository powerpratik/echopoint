import Foundation
import Testing
@testable import SonarCore

/// Pokes go through the whole chain: simulated room, echo estimation, tracker, detector.
@Suite(.serialized) struct PokeDetectorTests {
    final class Box { var s = "" }
    let box = Box()
    var why: String { get { box.s } nonmutating set { box.s = newValue } }
    func count(x: @escaping (Double) -> Double = { _ in 0 }, y: @escaping (Double) -> Double, seconds: Double = 3.5, strength: Double = 0.25) -> Int {
        let cfg = SonarConfig(sampleRate: 48_000), probe = ProbeSignal(config: cfg)
        func dist(_ t: Double, _ p: (Double, Double, Double)) -> Double {
            let a = x(t) - p.0, b = y(t) - p.1, c = 0.03 - p.2
            return (a * a + b * b + c * c).squareRoot()
        }
        let mic = (0.0, 0.0, 0.58), spk = [(-0.2, 0.0, 0.13), (0.2, 0.0, 0.13)]
        var echoes: [SimEcho] = []
        for ch in 0..<2 {
            let g = ch == 0 ? 0.01 : 0.01 * 0.385
            echoes.append(SimEcho(channel: ch, gain: g, path: { _ in 0.492 }))
            echoes.append(SimEcho(channel: ch, gain: g * strength, path: { t in dist(t, spk[ch]) + dist(t, mic) }))
        }
        let audio = simulateMic(probe: probe, echoes: echoes, duration: seconds, noise: 0.0004)
        let tracker = DeskTracker(config: cfg); var d = PokeDetector(frameRate: cfg.frameRate), n = 0, s = 0
        while s + cfg.window <= audio.count {
            if d.process(tracker.process(window: Array(audio[s..<(s + cfg.window)]), startIndex: Int64(s))) { n += 1 }
            s += cfg.hop
        }
        why = "\(d.verdicts) \(d.last)"
        return n
    }
    func s(_ t: Double, _ a: Double, _ d: Double) -> Double { let u = min(1, max(0, (t - a) / d)); return u * u * (3 - 2 * u) }
    func jab(_ t: Double, at a: Double, size: Double, each d: Double) -> Double { size * (s(t, a, d) - s(t, a + d, d)) }

    @Test func pokesOfDifferentSizesCountOnce() {
        for (size, d) in [(0.04, 0.14), (0.06, 0.18), (0.08, 0.22)] {
            #expect(count { 0.28 - self.jab($0, at: 1.8, size: size, each: d) } == 1, "\(size) m in \(d) s: \(why)")
        }
    }
    @Test func twoPokesCountTwice() {
        #expect(count { 0.28 - self.jab($0, at: 1.5, size: 0.06, each: 0.16) - self.jab($0, at: 2.4, size: 0.06, each: 0.16) } == 2)
    }
    @Test func ordinaryMovesAreNotPokes() {
        #expect(count { 0.28 - 0.08 * self.s($0, 1.8, 0.4) } == 0, "push")
        #expect(count { 0.20 + 0.08 * self.s($0, 1.8, 0.3) } == 0, "pull")
        #expect(count { 0.28 - self.jab($0, at: 1.6, size: 0.10, each: 0.6) } == 0, "slow push and back")
        #expect(count { 0.20 + self.jab($0, at: 1.8, size: 0.06, each: 0.18) } == 0, "pull and back")
        #expect(count(x: { 0.05 - self.jab($0, at: 1.8, size: 0.12, each: 0.2) }) { _ in 0.22 } == 0, "sideways swipe and back")
        #expect(count { 0.25 + 0.03 * sin(2 * .pi * 2.5 * $0) } == 0, "waving")
        #expect(count { _ in 0.25 } == 0, "still")
    }
}
