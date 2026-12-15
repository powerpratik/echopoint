import CoreGraphics
import Foundation

/// Pulls a slowing pointer onto the nearest clickable thing and holds it there until you clearly push away.
/// Fast moves pass through untouched, so crossing the screen never feels sticky.
public struct TargetMagnet {
    /// How far away a target starts to pull, points.
    public var reach = 70.0
    /// Below this pointer speed (points/s) the pull builds up.
    public var slowSpeed = 420.0
    public var pullSpeed = 520.0
    /// Push needed to leave a target, points of intended travel.
    public var escape = 26.0
    public private(set) var held: CGRect?
    private var push = CGVector.zero
    private var speed = 0.0
    private var released: CGRect?

    public init() {}

    /// Where on a target the pointer settles: the middle of a button, or the nearest comfortable spot in a wide one.
    public static func anchor(_ r: CGRect, from p: CGPoint) -> CGPoint {
        let ix = min(r.width / 2, 22), iy = min(r.height / 2, 14)
        return CGPoint(x: min(max(p.x, r.minX + ix), r.maxX - ix), y: min(max(p.y, r.minY + iy), r.maxY - iy))
    }
    private static func gap(_ r: CGRect, _ p: CGPoint) -> Double {
        hypot(max(r.minX - p.x, 0, p.x - r.maxX), max(r.minY - p.y, 0, p.y - r.maxY))
    }

    public mutating func adjust(pointer p: CGPoint, step: CGVector, targets: [CGRect], dt: Double) -> CGVector {
        let v = hypot(step.dx, step.dy) / max(dt, 0.001)
        speed += (v - speed) * (1 - exp(-dt / 0.06))
        if let r = released, Self.gap(r, p) > reach * 0.6 { released = nil }

        if let h = held {
            let leak = exp(-dt / 0.35)   // body sway averages out; a real push adds up
            push = CGVector(dx: push.dx * leak + step.dx, dy: push.dy * leak + step.dy)
            if hypot(push.dx, push.dy) > escape || Self.gap(h, p) > reach {
                held = nil; released = h
                defer { push = .zero }
                return push
            }
            return pull(p, to: Self.anchor(h, from: p), limit: pullSpeed * dt)
        }
        guard speed < slowSpeed else { return step }
        let near = targets.filter { $0 != released && Self.gap($0, p) < reach }
            .min { score($0, p, step) < score($1, p, step) }
        guard let t = near else { return step }
        let a = Self.anchor(t, from: p), ease = 1 - speed / slowSpeed
        if hypot(a.x - p.x, a.y - p.y) < 3 || (t.contains(p) && speed < slowSpeed * 0.35) { held = t; push = .zero }
        let g = pull(p, to: a, limit: pullSpeed * ease * dt)
        return CGVector(dx: step.dx + g.dx, dy: step.dy + g.dy)
    }

    /// Nearer is better, and what you are heading toward beats what you are leaving.
    private func score(_ r: CGRect, _ p: CGPoint, _ s: CGVector) -> Double {
        let a = Self.anchor(r, from: p), dx = a.x - p.x, dy = a.y - p.y, d = hypot(dx, dy), n = hypot(s.dx, s.dy)
        guard d > 1, n > 0.05 else { return d }
        return d * (1.4 - 0.6 * (dx * s.dx + dy * s.dy) / (d * n))
    }
    private func pull(_ p: CGPoint, to a: CGPoint, limit: Double) -> CGVector {
        let dx = a.x - p.x, dy = a.y - p.y, d = hypot(dx, dy)
        guard d > 0.01 else { return .zero }
        let k = min(limit, d * 0.25) / d
        return CGVector(dx: dx * k, dy: dy * k)
    }
}

/// Remembers where the pointer last rested, so a click lands there even if reaching to tap nudged the pointer.
public struct RestSpot {
    private var spot = CGPoint.zero, since = -1.0
    private var last: (p: CGPoint, until: Double)?
    public init() {}
    public mutating func update(_ p: CGPoint, at t: Double) {
        if since < 0 || hypot(p.x - spot.x, p.y - spot.y) > 4 { spot = p; since = t }
        if t - since >= 0.25 { last = (spot, t) }
    }
    public func recent(at t: Double, within: Double = 1.4) -> CGPoint? { last.flatMap { t - $0.until <= within ? $0.p : nil } }
}

/// Two quick air flicks with stillness before and after. A single flick looks like ordinary movement 1–3 times a minute
/// in recordings; a double one never did in about 8 minutes.
public struct FlickDetector {
    public var high = 3.0, low = 2.0
    private var time = 0.0, start = -1.0, peak = 0.0, quietSince = 0.0, settled = false
    private var first = -10.0
    private var second = -1.0
    public init() {}

    /// - Parameter strength: echo change over the resting level (amplitude ratio; about 1 at rest).
    public mutating func process(strength: Double, dt: Double) -> Bool {
        time += dt
        if strength > low {
            if start < 0 { settled = time - quietSince > 0.25; start = time; peak = 0; if second > 0 { second = -1; first = -10 } }
            peak = max(peak, strength)
            return false
        }
        if start >= 0 {
            let length = time - start, good = peak > high && length > 0.05 && length < 0.35
            if good, start - first < 0.6, start - first > 0.12 { second = time }
            else { first = good && settled ? start : -10 }
            start = -1; quietSince = time
        }
        // Wait for a short stillness after the second flick: ongoing movement is not a click.
        if second > 0, time - second > 0.12 { second = -1; first = -10; return true }
        return false
    }
}
