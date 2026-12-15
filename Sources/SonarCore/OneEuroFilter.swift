import Foundation

/// 1€ filter (Casiez, Roussel & Vogel, CHI 2012): low cutoff when slow (kills jitter),
/// higher cutoff when fast (cuts lag).
public struct OneEuroFilter: Sendable {
    public var minCutoff: Double
    public var beta: Double
    public var derivativeCutoff: Double
    private var last: Double?
    private var derivative = 0.0

    public init(minCutoff: Double = 1, beta: Double = 0, derivativeCutoff: Double = 1) {
        self.minCutoff = minCutoff
        self.beta = beta
        self.derivativeCutoff = derivativeCutoff
    }

    private static func alpha(cutoff: Double, dt: Double) -> Double {
        let tau = 1 / (2 * Double.pi * cutoff)
        return 1 / (1 + tau / dt)
    }

    public mutating func filter(_ value: Double, dt: Double) -> Double {
        guard let previous = last else { last = value; return value }
        let rate = (value - previous) / dt
        derivative += Self.alpha(cutoff: derivativeCutoff, dt: dt) * (rate - derivative)
        let cutoff = minCutoff + beta * abs(derivative)
        let out = previous + Self.alpha(cutoff: cutoff, dt: dt) * (value - previous)
        last = out
        return out
    }

    public mutating func reset() { last = nil; derivative = 0 }
}
