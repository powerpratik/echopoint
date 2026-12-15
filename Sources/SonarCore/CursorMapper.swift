import Foundation

/// Normalized screen point: (0,0) top-left, (1,1) bottom-right.
public struct CursorPoint: Sendable, Equatable {
    public var x: Double
    public var y: Double
    public init(x: Double, y: Double) { self.x = x; self.y = y }
}

/// Maps head motion (meters of echo-path change) to a cursor position around screen center.
/// Head left → cursor left; head closer (lean in / look down) → cursor down.
public struct CursorMapper: Sendable {
    public var gainX: Double
    public var gainY: Double
    /// Baseline drift-back time constant in seconds (0 = off). Keeps integration drift from walking away.
    public var recenterSeconds: Double
    public var invertX = false
    public var invertY = false
    private var filterX: OneEuroFilter
    private var filterY: OneEuroFilter
    private var baseX = 0.0, baseY = 0.0
    private var lastX = 0.0, lastY = 0.0
    private var started = false

    public init(gainX: Double = 25, gainY: Double = 12.5, recenterSeconds: Double = 8,
                minCutoff: Double = 0.8, beta: Double = 40) {
        self.gainX = gainX
        self.gainY = gainY
        self.recenterSeconds = recenterSeconds
        filterX = OneEuroFilter(minCutoff: minCutoff, beta: beta, derivativeCutoff: 1)
        filterY = OneEuroFilter(minCutoff: minCutoff, beta: beta, derivativeCutoff: 1)
    }

    public mutating func setSmoothing(minCutoff: Double, beta: Double) {
        filterX.minCutoff = minCutoff; filterX.beta = beta
        filterY.minCutoff = minCutoff; filterY.beta = beta
    }

    public mutating func update(lateral: Double, depth: Double, dt: Double) -> CursorPoint {
        let fx = filterX.filter(lateral, dt: dt)
        let fy = filterY.filter(depth, dt: dt)
        if !started { baseX = fx; baseY = fy; started = true }
        if recenterSeconds > 0 {
            let k = min(1, dt / recenterSeconds)
            baseX += (fx - baseX) * k
            baseY += (fy - baseY) * k
        }
        lastX = fx; lastY = fy
        let sx = invertX ? -1.0 : 1.0, sy = invertY ? -1.0 : 1.0
        let x = 0.5 + sx * gainX * (fx - baseX)
        let y = 0.5 - sy * gainY * (fy - baseY)
        return CursorPoint(x: min(1, max(0, x)), y: min(1, max(0, y)))
    }

    public mutating func recenter() { baseX = lastX; baseY = lastY }
}
