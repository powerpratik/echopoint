import Foundation

/// Turns a window of mic samples into one complex channel impulse response (CIR) per speaker.
public final class ChannelEstimator {
    public let probe: ProbeSignal
    private let forward: ComplexDFT
    private let inverse: ComplexDFT
    private let tapers: [[Double]]
    private let zeros: [Float]
    /// Hann taper. Without it a moving echo of the louder speaker smears across tones and swamps the quieter one
    /// (right-channel tracking correlation 0.47 → 0.96 with a simulated hand over a real iMac recording).
    private let taper: [Float]

    public init(probe: ProbeSignal) {
        self.probe = probe
        let cfg = probe.config
        forward = ComplexDFT(count: cfg.window, inverse: false)
        inverse = ComplexDFT(count: cfg.cirLength, inverse: true)
        tapers = probe.bins.map { ks in
            let k = Double(ks.count)
            return ks.indices.map { i in 0.5 - 0.5 * cos(2 * Double.pi * (Double(i) + 1) / (k + 1)) }
        }
        zeros = [Float](repeating: 0, count: cfg.window)
        let n = Double(cfg.window)
        taper = (0..<cfg.window).map { Float(1 - cos(2 * Double.pi * Double($0) / n)) }
    }

    /// - Parameters:
    ///   - window: exactly `config.window` samples.
    ///   - startIndex: absolute input-sample index of `window[0]`, used to undo the probe's phase offset.
    public func estimate(window: [Float], startIndex: Int64) -> [[Complex]] {
        let cfg = probe.config
        precondition(window.count == cfg.window)
        let spectrum = forward.transform(real: zip(window, taper).map { $0 * $1 }, imag: zeros)
        let offset = Double(Int(startIndex % Int64(cfg.period)))
        let m = cfg.cirLength
        return (0..<2).map { ch in
            let ks = probe.bins[ch]
            var br = [Float](repeating: 0, count: m)
            var bi = [Float](repeating: 0, count: m)
            for (i, k) in ks.enumerated() {
                let kw = k * cfg.windowPeriods
                let y = Complex(Double(spectrum.real[kw]), Double(spectrum.imag[kw]))
                let angle = -2 * Double.pi * Double(k) * offset / Double(cfg.period) - probe.phases[ch][i]
                let h = y * Complex.polar(tapers[ch][i], angle)
                let slot = ((i - ks.count / 2) % m + m) % m
                br[slot] = Float(h.re)
                bi[slot] = Float(h.im)
            }
            let cir = inverse.transform(real: br, imag: bi)
            return (0..<m).map { Complex(Double(cir.real[$0]), Double(cir.imag[$0])) }
        }
    }
}
