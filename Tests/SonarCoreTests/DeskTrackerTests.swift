import Foundation
import Testing
@testable import SonarCore

@Suite(.serialized) struct DeskTrackerTests {
    /// Hand on the desk plus the direct paths; the right speaker reaches the mic 8.3 dB weaker, as on the iMac.
    func run(x: @escaping (Double) -> Double, y: @escaping (Double) -> Double, seconds: Double, strength: Double = 0.25,
             zeroShift: Bool = false, free: Bool = true,
             voiceMode: ClosedRange<Double>? = nil, countFrom: Double = 0,
             fade: @escaping (Double) -> Double = { _ in 1 }) -> (dx: Double, dy: Double, path: Double) {
        let cfg = SonarConfig(sampleRate: 48_000)
        let probe = ProbeSignal(config: cfg)
        func dist(_ t: Double, _ p: (Double, Double, Double)) -> Double {
            let a = x(t) - p.0, b = y(t) - p.1, c = 0.03 - p.2
            return (a * a + b * b + c * c).squareRoot()
        }
        let mic = (0.0, 0.0, 0.58), spk = [(-0.2, 0.0, 0.13), (0.2, 0.0, 0.13)]
        var echoes: [SimEcho] = []
        for ch in 0..<2 {
            let g = ch == 0 ? 0.01 : 0.01 * 0.385
            echoes.append(SimEcho(channel: ch, gain: g, path: { _ in 0.492 }))
            // The right speaker also has a slightly louder echo 49 cm early, as measured live.
            if zeroShift && ch == 1 { echoes.append(SimEcho(channel: ch, gain: g * 1.05, path: { _ in 0.002 })) }
            echoes.append(SimEcho(channel: ch, gain: g * strength, path: { t in dist(t, spk[ch]) + dist(t, mic) }, fade: fade))
        }
        var audio = simulateMic(probe: probe, echoes: echoes, duration: seconds, noise: 0.0004)
        if let v = voiceMode {   // dictation: the mic keeps speech but drops everything above it
            for n in audio.indices where v.contains(Double(n) / 48_000) { audio[n] = Float(0.05 * sin(2 * .pi * 220 * Double(n) / 48_000)) }
        }
        let tracker = DeskTracker(config: cfg)
        tracker.freeMovement = free
        var sx = 0.0, sy = 0.0, path = 0.0, s = 0
        while s + cfg.window <= audio.count {
            let d = tracker.process(window: Array(audio[s..<(s + cfg.window)]), startIndex: Int64(s))
            if Double(s) / 48_000 < countFrom { s += cfg.hop; continue }
            sx += d.dx; sy += d.dy; path += (d.dx * d.dx + d.dy * d.dy).squareRoot()
            s += cfg.hop
        }
        return (sx, sy, path)
    }
    func ramp(_ t: Double, _ a: Double) -> Double { let u = min(1, max(0, (t - 1.2) / 0.5)); return a * u * u * (3 - 2 * u) }

    @Test func slidingRightMovesRight() {
        let r = run(x: { self.ramp($0, 0.08) - 0.04 }, y: { _ in 0.2 }, seconds: 2.2)
        #expect(r.dx > 0.1 && r.dx < 0.3, "dx \(r.dx)")
        #expect(abs(r.dy) < 0.25 * r.dx, "dy \(r.dy)")
    }
    /// Squeezing out past a speaker lengthens both paths; it must not turn into up/down.
    @Test func squeezingPastTheSpeakerStaysSideways() {
        for side in [-1.0, 1.0] {
            let r = run(x: { side * (0.02 + self.ramp($0, 0.30)) }, y: { _ in 0.2 }, seconds: 2.2, free: false)
            #expect(r.dx * side > 0.1, "dx \(r.dx)")
            #expect(abs(r.dy) < 0.35 * abs(r.dx), "side \(side) dx \(r.dx) dy \(r.dy)")
        }
    }
    /// The same squeeze with free movement: it bends, because both paths really do lengthen there, but stays mostly sideways.
    @Test func squeezingPastTheSpeakerBendsOnlyPartly() {
        for side in [-1.0, 1.0] {
            let r = run(x: { side * (0.02 + self.ramp($0, 0.30)) }, y: { _ in 0.2 }, seconds: 2.2)
            #expect(r.dx * side > 0.1 && abs(r.dy) < 0.65 * abs(r.dx), "side \(side) dx \(r.dx) dy \(r.dy)")
        }
    }
    @Test func diagonalsMoveBothWaysAtTheirOwnAngle() {
        for (sx, sy) in [(1.0, 1.0), (-1.0, 1.0), (1.0, -1.0), (-1.0, -1.0)] {
            let r = run(x: { sx * (self.ramp($0, 0.08) - 0.04) }, y: { 0.24 + sy * (self.ramp($0, 0.08) - 0.04) }, seconds: 2.2)
            let angle = atan2(r.dy * sy, r.dx * sx) * 180 / .pi
            #expect(angle > 25 && angle < 65, "\(sx),\(sy): \(angle)°")
        }
    }
    @Test func slidingLeftMovesLeft() {
        let r = run(x: { 0.04 - self.ramp($0, 0.08) }, y: { _ in 0.2 }, seconds: 2.2)
        #expect(r.dx < -0.1 && r.dx > -0.3, "dx \(r.dx)")
    }
    @Test func slidingTowardYouMovesDown() {
        let r = run(x: { _ in 0 }, y: { 0.16 + self.ramp($0, 0.08) }, seconds: 2.2)
        #expect(r.dy > 0.08 && r.dy < 0.3, "dy \(r.dy)")
        #expect(abs(r.dx) < 0.04, "dx \(r.dx)")
    }
    /// The speakers face the desk: as the hand rises, the path grows while its echo fades by 14 dB.
    @Test func risingHandKeepsMovingThePointerAsItsEchoFades() {
        let move = { (t: Double) in 0.16 + self.ramp(t, 0.08) }
        let steady = run(x: { _ in 0 }, y: move, seconds: 2.2)
        let fading = run(x: { _ in 0 }, y: move, seconds: 2.2, fade: { 1 - 0.8 * self.ramp($0, 1) })
        #expect(fading.dy > 0.6 * steady.dy, "fading \(fading.dy) steady \(steady.dy)")
    }
    @Test func decoyEchoOnOneSpeakerDoesNotBreakSteering() {
        let r = run(x: { self.ramp($0, 0.08) - 0.04 }, y: { _ in 0.2 }, seconds: 2.2, zeroShift: true)
        #expect(r.dx > 0.08, "dx \(r.dx) dy \(r.dy)")
        #expect(abs(r.dy) < r.dx / 2, "dx \(r.dx) dy \(r.dy)")
    }
    @Test func dictationNeitherMovesThePointerNorLeavesItTwitchy() {
        let r = run(x: { _ in 0.02 }, y: { _ in 0.2 }, seconds: 6, voiceMode: 1.5...3.5)
        #expect(r.path < 0.002, "path \(r.path)")
    }
    @Test func trackingWorksAgainAfterDictation() {
        let r = run(x: { 0.04 + self.ramp($0 - 3.8, 0.08) - 0.08 }, y: { _ in 0.2 }, seconds: 6, voiceMode: 1.5...3)
        #expect(r.dx > 0.1 && r.dx < 0.3, "dx \(r.dx)")
    }
    @Test func stillHandDoesNotMoveThePointer() {
        let r = run(x: { _ in 0.02 }, y: { _ in 0.2 }, seconds: 4)
        #expect(r.path < 0.002, "path \(r.path)")
    }
}

@Suite struct TapDetectorTests {
    func count(_ f: (Double) -> Double) -> Int {
        var d = TapDetector(sampleRate: 48_000), rng = SplitMix(seed: 3), taps = 0
        let x = (0..<(48_000 * 3)).map { Float(f(Double($0) / 48_000) + 0.0005 * (rng.nextUnit() - 0.5)) }
        for s in stride(from: 0, to: x.count - 128, by: 128) where d.process(x[s..<(s + 128)]) { taps += 1 }
        return taps
    }
    func knock(_ t: Double, at t0: Double) -> Double { t < t0 ? 0 : 0.05 * exp(-(t - t0) / 0.006) * sin(2 * .pi * 420 * (t - t0)) }

    @Test func hearsSingleAndDoubleTaps() {
        #expect(count { self.knock($0, at: 1) } == 1)
        #expect(count { self.knock($0, at: 1) + self.knock($0, at: 1.2) } == 2)
    }
    @Test func ignoresSustainedSoundAndTheProbe() {
        #expect(count { $0 > 1 ? 0.05 * sin(2 * .pi * 300 * $0) : 0 } == 0)
        #expect(count { 0.2 * sin(2 * .pi * 17_000 * $0) } == 0)
    }
}
