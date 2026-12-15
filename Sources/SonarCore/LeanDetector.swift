import Foundation

public enum LeanEvent: Sendable, Equatable { case leanIn, sitBack }

public struct LeanState: Sendable, Equatable {
    /// True from a detected lean-in until you sit back (or the timeout passes).
    public var isLeaning: Bool
    /// How far you are leaned in, in meters of echo path (positive = toward the screen).
    /// While leaning it is measured from where you were before the lean; otherwise it is the short-term change.
    public var lean: Double
    /// Set on the one update where a lean-in or sit-back is detected.
    public var event: LeanEvent?

    public init(isLeaning: Bool, lean: Double, event: LeanEvent?) {
        self.isLeaning = isLeaning
        self.lean = lean
        self.event = event
    }

    public static let idle = LeanState(isLeaning: false, lean: 0, event: nil)
}

/// Detects leaning toward the screen from the tracker's depth signal.
///
/// The depth signal drifts (about 1.4 mm/s on the iMac) and wobbles with breathing (~7 mm), so absolute depth is
/// not usable. A lean is a quick ~25 mm drop, so this looks at depth minus its own 0.8 s average: crossing −12 mm
/// is a lean-in. After that it holds a "leaning" state against the pre-lean level, which only has to survive a
/// few seconds of drift, and releases when you come back, push back quickly, or after a timeout.
public struct LeanDetector: Sendable {
    public var threshold = 0.012
    public var baselineSeconds = 0.8
    public var refractory = 0.8
    /// Release once less than this fraction of `threshold` remains below the pre-lean level.
    public var releaseFraction = 0.5
    public var timeout = 10.0

    private var average: Double?
    private var lastHighPass = 0.0
    private var reference = 0.0
    private var leaning = false
    private var leanTime = 0.0
    private var sinceEvent = Double.infinity

    public init() {}

    public mutating func update(depth: Double, dt: Double) -> LeanState {
        guard let avg = average else {
            average = depth
            return LeanState(isLeaning: false, lean: 0, event: nil)
        }
        let highPass = depth - avg
        average = avg + (depth - avg) * (1 - exp(-dt / baselineSeconds))
        sinceEvent += dt
        var event: LeanEvent?

        if !leaning {
            if highPass <= -threshold && lastHighPass > -threshold && sinceEvent >= refractory {
                leaning = true
                reference = avg
                leanTime = 0
                sinceEvent = 0
                event = .leanIn
            }
        } else {
            leanTime += dt
            let remaining = reference - depth
            let satBack = remaining < releaseFraction * threshold || highPass >= threshold
            if satBack || leanTime > timeout {
                leaning = false
                sinceEvent = 0
                if satBack { event = .sitBack }
            }
        }
        lastHighPass = highPass
        let lean = leaning ? reference - depth : -highPass
        return LeanState(isLeaning: leaning, lean: lean, event: event)
    }
}
