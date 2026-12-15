import Foundation
import Testing
@testable import SonarCore

@Suite struct MotionTrackerTests {
    let cfg = SonarConfig(sampleRate: 48_000)

    /// Sustained motion: accuracy judged at the best-fit latency; latency bounded separately.
    @Test func tracksSustainedMotionWithinThreeMillimeters() {
        let probe = ProbeSignal(config: cfg)
        let motion: (Double) -> Double = { t in 1.20 + 0.02 * sin(2 * .pi * 0.6 * t) }
        let mic = simulateMic(probe: probe, echoes: [
            SimEcho(channel: 0, gain: 1.0, path: { _ in 0.45 }),
            SimEcho(channel: 0, gain: 0.3, path: { _ in 0.95 }),
            SimEcho(channel: 0, gain: 0.08, path: motion),
            SimEcho(channel: 1, gain: 1.0, path: { _ in 0.47 }),
        ], duration: 4.0, noise: 0.02)
        let samples = runHeadTracker(HeadTracker(config: cfg), mic: mic)
        let t0 = Int(1.5 * cfg.frameRate)
        func time(_ i: Int) -> Double { (Double(i * cfg.hop) + Double(cfg.window) / 2) / cfg.sampleRate }
        var best = (rms: Double.infinity, lag: 0.0)
        for lagFrames in 0...Int(0.3 * cfg.frameRate) {
            let lag = Double(lagFrames) / cfg.frameRate
            var sq = 0.0, n = 0
            for i in t0..<samples.count {
                let truth = motion(time(i) - lag) - motion(time(t0) - lag)
                let err = (samples[i].left.displacement - samples[t0].left.displacement) - truth
                sq += err * err; n += 1
            }
            let rms = sqrt(sq / Double(n))
            if rms < best.rms { best = (rms, lag) }
        }
        #expect(samples[t0].left.isLocked)
        #expect(best.rms < 0.003, "rms error \(best.rms) m at lag \(best.lag) s")
        #expect(best.lag < 0.15, "latency \(best.lag) s")
    }

    @Test func staticSceneDoesNotDrift() {
        let probe = ProbeSignal(config: cfg)
        let mic = simulateMic(probe: probe, echoes: [
            SimEcho(channel: 0, gain: 1.0, path: { _ in 0.45 }),
            SimEcho(channel: 0, gain: 0.1, path: { _ in 1.25 }),
            SimEcho(channel: 1, gain: 1.0, path: { _ in 0.47 }),
            SimEcho(channel: 1, gain: 0.1, path: { _ in 1.20 }),
        ], duration: 3.0, noise: 0.02)
        let samples = runHeadTracker(HeadTracker(config: cfg), mic: mic)
        let tail = samples.suffix(from: Int(1.0 * cfg.frameRate))
        let span = tail.map(\.depth).max()! - tail.map(\.depth).min()!
        #expect(span < 0.001, "static depth wander \(span) m")
    }

    /// Motion that starts from rest is under-read at first (the moving echo grows along a tangent before it
    /// rotates), so this checks direction, at least half the magnitude, and no leak into depth.
    @Test func headMovingLeftGivesNegativeLateral() {
        let probe = ProbeSignal(config: cfg)
        // Head slides toward the left speaker: left path shortens, right path lengthens.
        let ramp: (Double) -> Double = { t in max(0, min(1, (t - 1.2) / 1.0)) * 0.015 }
        let mic = simulateMic(probe: probe, echoes: [
            SimEcho(channel: 0, gain: 1.0, path: { _ in 0.45 }),
            SimEcho(channel: 0, gain: 0.08, path: { t in 1.25 - ramp(t) }),
            SimEcho(channel: 1, gain: 1.0, path: { _ in 0.47 }),
            SimEcho(channel: 1, gain: 0.08, path: { t in 1.25 + ramp(t) }),
        ], duration: 3.0, noise: 0.01)
        let samples = runHeadTracker(HeadTracker(config: cfg), mic: mic)
        let before = samples[Int(1.1 * cfg.frameRate)], after = samples.last!
        #expect(after.lateral - before.lateral < -0.0075)
        #expect(abs(after.depth - before.depth) < 0.004)
    }

    /// Regression for the crossover flaw found on the iMac: the right speaker reaches the mic ~8 dB weaker,
    /// and a quick move toward the screen Doppler-shifts the left speaker's echo onto the right's tones,
    /// which made the right channel read the move backwards. With guard gaps both channels must follow it.
    @Test func weakRightSpeakerFollowsQuickMovesTowardScreen() {
        let probe = ProbeSignal(config: cfg)
        func smooth(_ u: Double) -> Double { let v = max(0, min(1, u)); return v * v * (3 - 2 * v) }
        // Toward the screen by 9 cm of path in 0.2 s, hold, back in 0.2 s, hold; repeated.
        let move: (Double) -> Double = { t in
            let phase = (t - 1.0).truncatingRemainder(dividingBy: 2.4)
            guard t >= 1.0 else { return 0 }
            return phase < 1.2 ? -0.09 * smooth(phase / 0.2) : -0.09 * (1 - smooth((phase - 1.2) / 0.2))
        }
        let rWeak = 0.38
        let mic = simulateMic(probe: probe, echoes: [
            SimEcho(channel: 0, gain: 1.0, path: { _ in 0.45 }),
            SimEcho(channel: 0, gain: 0.2, path: { _ in 1.70 }),
            SimEcho(channel: 0, gain: 0.06, path: { t in 1.05 + move(t) }),
            SimEcho(channel: 1, gain: rWeak, path: { _ in 0.47 }),
            SimEcho(channel: 1, gain: 0.2 * rWeak, path: { _ in 1.75 }),
            SimEcho(channel: 1, gain: 0.06 * rWeak, path: { t in 1.05 + move(t) }),
        ], duration: 6.0, noise: 0.005)
        let samples = runHeadTracker(HeadTracker(config: cfg), mic: mic)
        let start = Int(1.0 * cfg.frameRate)
        func time(_ i: Int) -> Double { (Double(i * cfg.hop) + Double(cfg.window) / 2) / cfg.sampleRate }
        let truth = (start..<samples.count).map { move(time($0)) }
        func corr(_ a: [Double], _ b: [Double]) -> Double {
            let ma = a.reduce(0, +) / Double(a.count), mb = b.reduce(0, +) / Double(b.count)
            var sab = 0.0, saa = 0.0, sbb = 0.0
            for (x, y) in zip(a, b) { sab += (x - ma) * (y - mb); saa += (x - ma) * (x - ma); sbb += (y - mb) * (y - mb) }
            return sab / (saa * sbb).squareRoot()
        }
        // Compare frame-to-frame changes so integration drift cannot hide a sign flip.
        func steps(_ x: [Double]) -> [Double] { zip(x.dropFirst(), x).map { $0 - $1 } }
        let right = (start..<samples.count).map { samples[$0].right.displacement }
        let left = (start..<samples.count).map { samples[$0].left.displacement }
        let cr = corr(steps(right), steps(truth)), cl = corr(steps(left), steps(truth))
        #expect(cl > 0.6, "left corr \(cl)")
        #expect(cr > 0.6, "right corr \(cr)")
    }
}
