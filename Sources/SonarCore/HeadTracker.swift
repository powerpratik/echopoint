import Foundation

public struct HeadSample: Sendable {
    /// (left path change − right path change) / 2, m. Negative = head moved toward the left speaker.
    public var lateral: Double
    /// (left + right) / 2, m. Negative = head moved closer to the screen.
    public var depth: Double
    public var left: MotionSample
    public var right: MotionSample
    public var isLocked: Bool { left.isLocked && right.isLocked }
}

/// Window of mic samples in, head motion estimate out.
public final class HeadTracker {
    public let config: SonarConfig
    public let probe: ProbeSignal
    private let estimator: ChannelEstimator
    private let trackers: [MotionTracker]

    public init(config: SonarConfig) {
        self.config = config
        probe = ProbeSignal(config: config)
        estimator = ChannelEstimator(probe: probe)
        trackers = (0..<2).map { ch in
            MotionTracker(config: config, wavelength: config.speedOfSound / ProbeSignal(config: config).referenceFrequency(channel: ch))
        }
    }

    public func process(window: [Float], startIndex: Int64) -> HeadSample {
        let cirs = estimator.estimate(window: window, startIndex: startIndex)
        let l = trackers[0].process(cirs[0])
        let r = trackers[1].process(cirs[1])
        return HeadSample(lateral: (l.displacement - r.displacement) / 2,
                          depth: (l.displacement + r.displacement) / 2,
                          left: l, right: r)
    }
}
