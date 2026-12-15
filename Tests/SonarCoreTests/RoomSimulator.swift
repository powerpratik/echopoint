import Foundation
@testable import SonarCore

/// One acoustic path from a speaker channel to the mic; `path` is total path length in meters at time t.
struct SimEcho {
    let channel: Int
    let gain: Double
    let path: (Double) -> Double
    /// Extra loudness factor over time, e.g. a hand rising out of the speakers' beam.
    var fade: (Double) -> Double = { _ in 1 }
}

/// Synthesizes the mic signal for a set of echoes of the periodic probe, with optional white noise.
func simulateMic(probe: ProbeSignal, echoes: [SimEcho], duration: Double, noise: Double = 0, seed: UInt64 = 7) -> [Float] {
    let cfg = probe.config
    let fs = cfg.sampleRate
    let count = Int(duration * fs)
    let c = cfg.speedOfSound
    var out = [Double](repeating: 0, count: count)
    for echo in echoes {
        let ks = probe.bins[echo.channel]
        let phs = probe.phases[echo.channel]
        var delay = [Double](repeating: 0, count: count)
        for n in 0..<count { delay[n] = echo.path(Double(n) / fs) / c }
        let level = (0..<count).map { echo.gain * echo.fade(Double($0) / fs) }
        for (i, k) in ks.enumerated() {
            let f = Double(k) * cfg.binSpacing
            for n in 0..<count {
                let t = Double(n) / fs - delay[n]
                out[n] += level[n] * cos(2 * .pi * f * t + phs[i])
            }
        }
    }
    var rng = SplitMix(seed: seed)
    return out.map { v in
        guard noise > 0 else { return Float(v) }
        let u1 = max(rng.nextUnit(), 1e-12), u2 = rng.nextUnit()
        return Float(v + noise * sqrt(-2 * log(u1)) * cos(2 * .pi * u2))
    }
}

struct SplitMix {
    var state: UInt64
    init(seed: UInt64) { state = seed }
    mutating func next() -> UInt64 {
        state &+= 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }
    mutating func nextUnit() -> Double { Double(next() >> 11) / Double(1 << 53) }
}

/// Runs a tracker over a simulated mic stream window by window, returning one sample per hop.
func runHeadTracker(_ tracker: HeadTracker, mic: [Float]) -> [HeadSample] {
    let cfg = tracker.config
    var out: [HeadSample] = []
    var start = 0
    while start + cfg.window <= mic.count {
        out.append(tracker.process(window: Array(mic[start..<(start + cfg.window)]), startIndex: Int64(start)))
        start += cfg.hop
    }
    return out
}
