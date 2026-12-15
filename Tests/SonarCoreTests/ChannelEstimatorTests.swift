import Testing
@testable import SonarCore

@Suite struct ChannelEstimatorTests {
    let cfg = SonarConfig(sampleRate: 48_000)

    @Test func staticEchoesLandAtExpectedTaps() {
        let probe = ProbeSignal(config: cfg)
        let mic = simulateMic(probe: probe, echoes: [
            SimEcho(channel: 0, gain: 1.0, path: { _ in 0.45 }),
            SimEcho(channel: 0, gain: 0.3, path: { _ in 1.30 }),
        ], duration: 0.2)
        let est = ChannelEstimator(probe: probe)
        let cir = est.estimate(window: Array(mic[0..<cfg.window]), startIndex: 0)
        let mags = cir[0].map(\.magnitude)
        let direct = mags.indices.max { mags[$0] < mags[$1] }!
        let expectedOffset = Int(((1.30 - 0.45) / cfg.tapMeters).rounded())
        let echoTap = (direct + expectedOffset) % cfg.cirLength
        let window = (-2...2).map { (echoTap + $0 + cfg.cirLength) % cfg.cirLength }
        let localPeak = window.max { mags[$0] < mags[$1] }!
        #expect(window.contains(localPeak))
        #expect(mags[localPeak] / mags[direct] > 0.2)
        // Channel 1 transmits nothing in this scene.
        #expect(cir[1].map(\.magnitude).max()! < 0.01 * mags[direct])
    }

    @Test func estimateIsInvariantToWindowStart() {
        let probe = ProbeSignal(config: cfg)
        let mic = simulateMic(probe: probe, echoes: [SimEcho(channel: 1, gain: 1.0, path: { _ in 0.6 })], duration: 0.2)
        let est = ChannelEstimator(probe: probe)
        let a = est.estimate(window: Array(mic[0..<cfg.window]), startIndex: 0)[1]
        let s = cfg.hop * 3
        let b = est.estimate(window: Array(mic[s..<(s + cfg.window)]), startIndex: Int64(s))[1]
        let peak = a.indices.max { a[$0].magnitude < a[$1].magnitude }!
        #expect(abs(a[peak].magnitude - b[peak].magnitude) / a[peak].magnitude < 1e-3)
        let dphi = (a[peak] * b[peak].conjugate).phase
        #expect(abs(dphi) < 1e-3)
    }
}
