import Foundation

/// Turns hand movement into smooth strokes in any direction.
/// - Strokes close to sideways or to push/pull are straightened; clearly diagonal ones move both ways at once, and the
///   change between the two is gradual, so there is no visible snap.
/// - A fast swipe carries on further than the hand went, and the hand's trip back is ignored, so swipes can be chained
///   like lifting a mouse.
/// - Slow movement always follows the hand both ways, for aiming.
public struct StrokeControl {
    /// What the hand is doing: sideways (-1 left, 1 right), depth (-1 push, 1 pull), or coming back after a swipe.
    public struct Motion: Hashable, Sendable {
        public var sideways = 0, depth = 0, returning = false
        public static let none = Motion()
        public static let left = Motion(sideways: -1), right = Motion(sideways: 1), push = Motion(depth: -1), pull = Motion(depth: 1)
        public static let back = Motion(returning: true)
        public init(sideways: Int = 0, depth: Int = 0, returning: Bool = false) { self.sideways = sideways; self.depth = depth; self.returning = returning }
    }

    /// Straighten strokes that are nearly sideways or nearly up/down. Off: every angle passes as it is.
    public var straighten = false
    /// Sideways size over depth size of the stroke so far. Sideways fades in from `sidewaysFrom` to `sidewaysFull`;
    /// depth fades out from `depthFull` to `depthGone`. Between the two, both pass: a diagonal.
    public var sidewaysFrom = 0.12, sidewaysFull = 0.25, depthFull = 0.45, depthGone = 0.80
    /// Speed and length that make a stroke a swipe, in tracker meters.
    public var swipeSpeed = 0.40, swipeLength = 0.04
    /// How long a swipe keeps gliding, seconds (time constant).
    public var glideTime = 0.20
    public private(set) var motion = Motion.none
    public private(set) var swipes = 0

    private var travel = (x: 0.0, y: 0.0)
    private var pass = (x: 1.0, y: 1.0)
    private var velocity = (x: 0.0, y: 0.0)
    private var direction: (x: Double, y: Double)?
    private var peak = 0.0, length = 0.0
    private var glide = (x: 0.0, y: 0.0)
    private var waiting = false, waited = 0.0, wentBack = false, slowed = false, still = 0.0, slowBack = 0.0

    public init() {}

    private static func ramp(_ v: Double, _ a: Double, _ b: Double) -> Double {
        let u = min(1, max(0, (v - a) / max(1e-9, b - a))); return u * u * (3 - 2 * u)
    }

    /// - Parameters: hand movement this tick, meters; +x right, +y path getting longer (pulling back).
    public mutating func process(dx: Double, dy: Double, dt: Double) -> (dx: Double, dy: Double) {
        let keep = exp(-dt / 0.25)
        travel = (travel.x * keep + dx, travel.y * keep + dy)
        let size = hypot(travel.x, travel.y)
        if straighten, size > 0.006 {
            let ratio = abs(travel.x) / max(1e-9, abs(travel.y)), ease = 1 - exp(-dt / 0.04)
            pass.x += (max(0.08, Self.ramp(ratio, sidewaysFrom, sidewaysFull)) - pass.x) * ease
            pass.y += (max(0.08, 1 - Self.ramp(ratio, depthFull, depthGone)) - pass.y) * ease
        }
        let hand = (x: dx * pass.x, y: dy * pass.y), smooth = 1 - exp(-dt / 0.03)
        velocity.x += (hand.x / dt - velocity.x) * smooth
        velocity.y += (hand.y / dt - velocity.y) * smooth
        let speed = hypot(velocity.x, velocity.y)

        if waiting, let d = direction {
            let along = velocity.x * d.x + velocity.y * d.y, across = abs(velocity.x * d.y - velocity.y * d.x)
            waited += dt
            let sameLine = across < max(0.08, 1.2 * abs(along)), back = sameLine && along < -0.05
            if back { wentBack = true }
            if speed < 0.08 || back { slowed = true }
            slowBack = back && speed < 0.3 * peak ? slowBack + dt : 0
            still = speed < 0.05 ? still + dt : 0
            let nextSwipe = slowed && sameLine && along > 0.12
            if !sameLine || nextSwipe || waited > 1.2 || slowBack > 0.3 || still > (wentBack ? 0.12 : 0.45) {
                waiting = false
                begin()
            } else {
                if wentBack { motion = .back }
                return glided(wentBack ? (0, 0) : hand, dt)
            }
        }

        if speed > 0.05 {
            let now = (x: velocity.x / speed, y: velocity.y / speed)
            if let d = direction, now.x * d.x + now.y * d.y > 0.3 {   // follow gentle curves
                let k = 1 - exp(-dt / 0.06), m = (x: d.x + (now.x - d.x) * k, y: d.y + (now.y - d.y) * k), n = max(1e-9, hypot(m.x, m.y))
                direction = (m.x / n, m.y / n)
            } else { begin(); direction = now }
            peak = max(peak, speed)
            length += hypot(hand.x, hand.y)
            let part = 0.3 * max(abs(now.x), abs(now.y))
            motion = Motion(sideways: abs(now.x) > part ? (now.x > 0 ? 1 : -1) : 0, depth: abs(now.y) > part ? (now.y > 0 ? 1 : -1) : 0)
        }
        if peak > swipeSpeed, length > swipeLength, speed < 0.45 * peak, let d = direction {
            // The swipe is slowing down: let the pointer run on, then wait for the hand to come back.
            swipes += 1
            let v = min(peak, 1.6) * 0.8
            glide = (d.x * v, d.y * v)
            waiting = true; waited = 0; wentBack = false; slowed = false; still = 0; slowBack = 0
        } else if speed <= 0.05, abs(travel.x) + abs(travel.y) < 0.004 { motion = .none; begin() }
        return glided(hand, dt)
    }

    private mutating func begin() { peak = 0; length = 0; direction = nil }

    /// Adds the glide. Never slower than the hand, never doubled; a new stroke in another direction stops it.
    private mutating func glided(_ hand: (x: Double, y: Double), _ dt: Double) -> (dx: Double, dy: Double) {
        let g = hypot(glide.x, glide.y)
        guard g > 0.02 else { glide = (0, 0); return (hand.x, hand.y) }
        let u = (x: glide.x / g, y: glide.y / g), along = hand.x * u.x + hand.y * u.y, across = (x: hand.x - along * u.x, y: hand.y - along * u.y)
        if !waiting, hypot(velocity.x, velocity.y) > 0.1, velocity.x * u.x + velocity.y * u.y < 0.5 * hypot(velocity.x, velocity.y) {
            glide = (0, 0); return (hand.x, hand.y)
        }
        let run = max(along, g * dt), decay = exp(-dt / glideTime)
        glide = (glide.x * decay, glide.y * decay)
        return (u.x * run + across.x, u.y * run + across.y)
    }
}
