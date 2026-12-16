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

/// The same filter for a 2-D point, with one cutoff for both axes. Filtering x and y on their own lets the faster axis lag
/// less, which bends diagonals.
public struct OneEuroPoint {
    public var minCutoff: Double, beta: Double
    private var value: (x: Double, y: Double)?
    private var last = (x: 0.0, y: 0.0), slope = (x: 0.0, y: 0.0)
    public init(minCutoff: Double, beta: Double) { self.minCutoff = minCutoff; self.beta = beta }

    public mutating func filter(x: Double, y: Double, dt: Double) -> (x: Double, y: Double) {
        guard let v = value, dt > 0 else { value = (x, y); last = (x, y); return (x, y) }
        let a = { (cutoff: Double) in 1 / (1 + 1 / (2 * .pi * cutoff * dt)) }
        let d = a(1)
        slope.x += ((x - last.x) / dt - slope.x) * d; slope.y += ((y - last.y) / dt - slope.y) * d
        last = (x, y)
        let k = a(minCutoff + beta * (slope.x * slope.x + slope.y * slope.y).squareRoot())
        let out = (x: v.x + (x - v.x) * k, y: v.y + (y - v.y) * k)
        value = out
        return out
    }
}
