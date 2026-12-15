import Testing
@testable import SonarCore

@Suite struct ProbeSignalTests {
    let cfg = SonarConfig(sampleRate: 48_000)

    @Test func periodIsPowerOfTwoNear21ms() {
        #expect(cfg.period == 1024)
        #expect(SonarConfig(sampleRate: 96_000).period == 2048)
        #expect(SonarConfig(sampleRate: 44_100).period == 1024)
    }

    /// Each speaker's tones sit 4 bins apart, offset by 2, so the bins between them stay silent.
    /// A moving echo's Doppler shift then lands in a silent bin instead of on the other speaker's tone.
    @Test func speakersUseGuardGappedBinsInsideBand() {
        let p = ProbeSignal(config: cfg)
        let all = (p.bins[0] + p.bins[1]).sorted()
        #expect(Set(p.bins[0]).isDisjoint(with: p.bins[1]))
        #expect(Double(all.first!) * cfg.binSpacing >= cfg.bandLow)
        #expect(Double(all.last!) * cfg.binSpacing <= cfg.bandHigh)
        for ch in 0..<2 { for (a, b) in zip(p.bins[ch], p.bins[ch].dropFirst()) { #expect(b - a == 4) } }
        let gap = p.bins[0].flatMap { a in p.bins[1].map { abs($0 - a) } }.min()!
        #expect(gap == 2)
    }

    @Test func waveformIsNormalizedToAmplitude() throws {
        let p = ProbeSignal(config: cfg)
        let w = try #require(p.waveform(channel: 0, outputRate: 48_000))
        #expect(w.count == cfg.period)
        let peak = w.map { abs($0) }.max()!
        #expect(abs(peak - cfg.amplitude) < 1e-4)
    }

    @Test func waveformAtDoubleRateHasDoubleLength() throws {
        let p = ProbeSignal(config: cfg)
        let w = try #require(p.waveform(channel: 1, outputRate: 96_000))
        #expect(w.count == 2 * cfg.period)
        #expect(p.waveform(channel: 1, outputRate: 44_100) == nil)
    }
}
