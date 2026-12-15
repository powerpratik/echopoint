import Foundation

public struct MotionSample: Sendable {
    public var velocity: Double       // path-length rate, m/s
    public var displacement: Double   // integrated path change, m
    public var energy: Double         // moving-echo energy in the gate (relative to direct path)
    public var coherence: Double      // shape match of the moving echo across non-overlapping windows: ~1 motion, ~0.15 hiss
    public var isLocked: Bool
    public var gateProfile: [Float]   // |moving echo| per gated tap, near to far
}

/// Tracks path-length change of moving reflectors for one speaker:
/// lock onto the direct path, normalize by it, strip static echoes with a slow background,
/// then estimate phase rotation with a dual-lag pulse-pair (radar Doppler) estimator.
public final class MotionTracker {
    public let config: SonarConfig
    public let wavelength: Double
    private let lockFrames: Int
    private let clutterAlpha: Double
    private let smoothAlpha: Double

    private var magnitudeSum: [Double]
    private var framesSeen = 0
    private var directTap: Int?
    private var gate: [Int] = []
    private var background: [Complex] = []
    private var history: [[Complex]] = []
    private var r1 = Complex.zero
    private var r4 = Complex.zero
    private var coherenceSmoothed = 0.0
    private var energyHistory: [Double] = []
    private var r0 = 0.0
    /// Frames between two analysis windows that share no samples. Coherence is judged over this lag, because
    /// overlapping windows share their noise and would make hiss look like steady motion.
    private let coherenceLag: Int
    private var displacement = 0.0

    public init(config: SonarConfig, wavelength: Double) {
        self.config = config
        self.wavelength = wavelength
        lockFrames = max(8, Int(0.5 * config.frameRate))
        clutterAlpha = 1 - exp(-2 * Double.pi * config.clutterCutoffHz / config.frameRate)
        smoothAlpha = 1 - exp(-1 / (config.pulsePairTimeConstant * config.frameRate))
        magnitudeSum = [Double](repeating: 0, count: config.cirLength)
        coherenceLag = max(4, config.window / config.hop)
    }

    public func process(_ cir: [Complex]) -> MotionSample {
        framesSeen += 1
        guard let d = directTap else {
            for i in cir.indices { magnitudeSum[i] += cir[i].magnitude }
            if framesSeen >= lockFrames { lock() }
            return MotionSample(velocity: 0, displacement: 0, energy: 0, coherence: 0, isLocked: false, gateProfile: [])
        }
        let ref = cir[d]
        guard ref.magnitudeSquared > 1e-18 else {
            return MotionSample(velocity: 0, displacement: displacement, energy: 0, coherence: 0, isLocked: true, gateProfile: [])
        }
        let normalized = gate.map { cir[$0] / ref }
        if background.isEmpty { background = normalized }
        background = zip(background, normalized).map { b, x in b + (x - b) * clutterAlpha }
        let moving = zip(normalized, background).map { x, b in x - b }

        let lag1 = history.last.map { correlate(moving, $0) } ?? .zero
        let lag4 = history.count >= 4 ? correlate(moving, history[history.count - 4]) : .zero
        r1 = r1 + (lag1 - r1) * smoothAlpha
        r4 = r4 + (lag4 - r4) * smoothAlpha
        let energy = moving.reduce(0) { $0 + $1.magnitudeSquared }
        r0 += (energy - r0) * smoothAlpha
        // Spatial coherence: does the moving echo keep its shape across range taps between two windows that
        // share no samples? True for a real reflector at any speed (only its phase rotates); ~1/sqrt(taps) for hiss.
        if history.count >= coherenceLag {
            let past = history[history.count - coherenceLag], pastEnergy = energyHistory[energyHistory.count - coherenceLag]
            let denom = (energy * pastEnergy).squareRoot()
            let c = denom > 0 ? correlate(moving, past).magnitude / denom : 0
            coherenceSmoothed += (c - coherenceSmoothed) * smoothAlpha
        }
        history.append(moving)
        energyHistory.append(energy)
        if history.count > coherenceLag { history.removeFirst(); energyHistory.removeFirst() }

        var dphi = r1.phase
        if history.count >= 4 && r4.magnitudeSquared > 0 {
            let a1 = r1.phase, a4 = r4.phase
            let wraps = ((4 * a1 - a4) / (2 * Double.pi)).rounded()
            dphi = (a4 + 2 * Double.pi * wraps) / 4
        }
        let coherence = coherenceSmoothed
        let gain = Self.coherenceGate(coherence)
        let raw = r1.magnitudeSquared > 0 ? -wavelength / (2 * Double.pi) * dphi * config.frameRate : 0
        let velocity = raw * gain
        displacement += velocity / config.frameRate
        return MotionSample(velocity: velocity, displacement: displacement, energy: energy, coherence: coherence,
                            isLocked: true, gateProfile: moving.map { Float($0.magnitude) })
    }

    /// Soft gate on spatial coherence: block hiss, pass any real reflector motion.
    static func coherenceGate(_ c: Double) -> Double {
        // Hiss scores ~0.35–0.4 (18 tones per speaker leave only ~7 independent taps in the gate). On the iMac,
        // sitting still scored ~0.85 (breathing is coherent) and leans 0.65–0.9, so the gate only rejects hiss.
        let u = min(1, max(0, (c - 0.5) / 0.2))
        return u * u * (3 - 2 * u)
    }

    private func lock() {
        let m = config.cirLength
        let d = magnitudeSum.indices.max { magnitudeSum[$0] < magnitudeSum[$1] }!
        directTap = d
        gate = (0..<m).filter { tap in
            let extra = Double((tap - d + m) % m) * config.tapMeters
            return extra >= config.gateNear && extra <= config.gateFar
        }.sorted { (($0 - d + m) % m) < (($1 - d + m) % m) }
    }

    private func correlate(_ a: [Complex], _ b: [Complex]) -> Complex {
        var acc = Complex.zero
        for i in a.indices { acc = acc + a[i] * b[i].conjugate }
        return acc
    }
}
