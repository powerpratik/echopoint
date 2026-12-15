import Foundation

/// Periodic multitone probe. Both speakers play at once on interleaved bins of the same band, with a silent
/// guard bin between neighbours (channel 0 = offsets 0, 4, 8…, channel 1 = offsets 2, 6, 10…). Without the gap,
/// a moving echo's Doppler shift lands on the other speaker's tones, and on the iMac (right speaker ~8 dB weaker
/// at the mic) that made the right channel read quick moves backwards.
public struct ProbeSignal: Sendable {
    public let config: SonarConfig
    /// DFT bin indices (of one probe period) per channel.
    public let bins: [[Int]]
    /// Newman phases per bin, for a low crest factor.
    public let phases: [[Double]]

    public init(config: SonarConfig) {
        self.config = config
        let df = config.binSpacing
        let kLo = Int((config.bandLow / df).rounded(.up))
        let kHi = Int((config.bandHigh / df).rounded(.down))
        var split: [[Int]] = [[], []]
        let half = config.binStep / 2
        for k in kLo...kHi where (k - kLo) % half == 0 { split[((k - kLo) / half) % 2].append(k) }
        bins = split
        phases = split.map { ks in
            let count = Double(ks.count)
            return ks.indices.map { i in Double.pi * Double(i * i) / count }
        }
    }

    /// Frequency of the bin placed at baseband 0 in the CIR; phase changes are measured at this wavelength.
    public func referenceFrequency(channel: Int) -> Double {
        Double(bins[channel][bins[channel].count / 2]) * config.binSpacing
    }

    /// One probe period rendered at `outputRate`, peak-normalized to `config.amplitude`.
    /// Returns nil when the period is not a whole number of output samples.
    public func waveform(channel: Int, outputRate: Double) -> [Float]? {
        let exact = Double(config.period) * outputRate / config.sampleRate
        guard abs(exact - exact.rounded()) < 1e-6 else { return nil }
        let length = Int(exact.rounded())
        var w = [Double](repeating: 0, count: length)
        for (i, k) in bins[channel].enumerated() {
            let ph = phases[channel][i]
            let step = 2 * Double.pi * Double(k) / Double(length)
            for n in 0..<length { w[n] += cos(step * Double(n) + ph) }
        }
        let peak = w.map { abs($0) }.max() ?? 1
        return w.map { Float($0 / peak * Double(config.amplitude)) }
    }
}
