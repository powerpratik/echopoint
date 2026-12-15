import Foundation

/// Hears a finger tap on the desk: a sudden broadband knock that dies away within ~45 ms.
/// Speech, music and the sonar itself are rejected because they are sustained or outside the band.
public struct TapDetector: Sendable {
    /// How far above the room's level a knock must jump (energy ratio).
    public var ratio = 25.0
    public var refractory = 0.12

    private var lp1 = 0.0, lp2 = 0.0, lp3 = 0.0, hp = 0.0, hpPrev = 0.0
    private let aLow: Double
    private let aHigh: Double
    private var background = 0.0
    private var seen = 0.0
    private var peak = 0.0
    private var sincePeak = -1.0
    private var sinceTap = 10.0
    private let sampleRate: Double

    public init(sampleRate: Double) {
        self.sampleRate = sampleRate
        aLow = 1 - exp(-2 * .pi * 2500 / sampleRate)
        aHigh = exp(-2 * .pi * 150 / sampleRate)
    }

    /// Feed consecutive, non-overlapping blocks (a few ms each). True once per tap.
    public mutating func process(_ block: ArraySlice<Float>) -> Bool {
        let dt = Double(block.count) / sampleRate
        var e = 0.0
        for s in block {
            lp1 += (Double(s) - lp1) * aLow; lp2 += (lp1 - lp2) * aLow; lp3 += (lp2 - lp3) * aLow
            hp = aHigh * (hp + lp3 - hpPrev); hpPrev = lp3
            e += hp * hp
        }
        e /= Double(max(1, block.count))
        seen += dt; sinceTap += dt
        if seen < 0.3 { background = max(background * 0.9, e); return false }
        if sincePeak >= 0 {
            sincePeak += dt
            if e > peak { peak = e; if sincePeak < 0.012 { return false } }
            if sincePeak >= 0.045 {
                let died = e < 0.12 * peak
                sincePeak = -1
                if died && sinceTap > refractory { sinceTap = 0; return true }
                background = max(background, e)
            }
            return false
        }
        if e > ratio * background + 1e-10 { sincePeak = 0; peak = e; return false }
        background += (e - background) * (1 - exp(-dt / (e > background ? 0.15 : 0.4)))
        return false
    }
}
