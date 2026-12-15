import Foundation

/// Tunables for the acoustic channel. Defaults come from measurements on an iMac M4 (Mac16,3):
/// the speakers reproduce up to ~19.4 kHz, so the inaudible probe lives in 16–19.4 kHz.
public struct SonarConfig: Sendable, Equatable {
    public var sampleRate: Double
    public var bandLow: Double = 16_000
    public var bandHigh: Double = 19_400
    /// Analysis window length, in probe periods. Longer windows average out micro-motion noise.
    public var windowPeriods: Int = 2
    /// Hops per probe period. 8 gives ~375 updates/s; at ~94/s a quick lean moves the echo more than half a
    /// wavelength between updates and is misread (measured on the iMac: lean-ins read as ~0 instead of −25 to −36 mm).
    public var hopsPerPeriod: Int = 8
    public var cirLength: Int = 128
    /// Bins between one speaker's tones. 4 leaves a silent bin on each side of every tone (guard gap).
    public var binStep: Int = 4
    public var speedOfSound: Double = 343
    /// Extra path (beyond the direct speaker→mic path) that counts as "the user", in meters.
    public var gateNear: Double = 0.3
    public var gateFar: Double = 1.0
    public var clutterCutoffHz: Double = 0.2
    /// Time constant for smoothing the pulse-pair correlations, in seconds.
    public var pulsePairTimeConstant: Double = 0.08
    public var amplitude: Float = 0.9

    public init(sampleRate: Double) { self.sampleRate = sampleRate }

    /// Probe period: the power of two closest to 21.3 ms (1024 @ 48 kHz, 2048 @ 96 kHz).
    public var period: Int {
        let target = sampleRate * 1024.0 / 48_000.0
        return 1 << Int(log2(target).rounded())
    }
    public var window: Int { period * windowPeriods }
    public var hop: Int { period / hopsPerPeriod }
    public var frameRate: Double { sampleRate / Double(hop) }
    public var binSpacing: Double { sampleRate / Double(period) }
    /// Path length per CIR tap. Each speaker uses every `binStep`-th bin, so the delay axis spans 1/(binStep·Δf).
    public var tapMeters: Double { speedOfSound / (Double(binStep) * binSpacing * Double(cirLength)) }
}
