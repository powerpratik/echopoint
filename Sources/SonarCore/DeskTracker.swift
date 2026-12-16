import Foundation

public struct DeskSample: Sendable {
    /// Hand movement during this hop in meters. +x = right, +y = path getting longer (pulling back toward you).
    public var dx = 0.0
    public var dy = 0.0
    /// Echo change in the desk zone above the resting level, dB (weaker of the two speakers).
    public var activity = 0.0
    public var isMoving = false
    public var isLocked = false
    /// The sonar signal is missing or jumping, e.g. dictation switched the mic to a voice mode that drops it.
    public var isInterrupted = false
    /// Ungated path change of each speaker's echo this hop, meters (for learning from a real mouse).
    public var pathLeft = 0.0
    public var pathRight = 0.0
    /// The same with much less smoothing: noisier, but sharp enough for quick gestures like a poke.
    public var quickLeft = 0.0
    public var quickRight = 0.0
    /// Echo change over the resting level across the whole range, amplitude ratio (about 1 at rest).
    public var strength = 1.0

    public init(dx: Double = 0, dy: Double = 0, activity: Double = 0, isMoving: Bool = false, isLocked: Bool = false,
                pathLeft: Double = 0, pathRight: Double = 0, isInterrupted: Bool = false,
                strength: Double = 1, quickLeft: Double = 0, quickRight: Double = 0) {
        self.quickLeft = quickLeft; self.quickRight = quickRight
        self.strength = strength
        self.isInterrupted = isInterrupted
        self.dx = dx; self.dy = dy; self.activity = activity; self.isMoving = isMoving; self.isLocked = isLocked
        self.pathLeft = pathLeft; self.pathRight = pathRight
    }
}

/// Tracks a hand moving in front of the iMac as a relative 2-D pointer.
///
/// The speakers sit left and right, so sideways motion lengthens one echo path and shortens the other, while
/// motion toward you lengthens both. Frames are differenced over ~21 ms, which removes everything static at any
/// position (no background model to go stale), then the phase advance of that difference gives path speed.
/// Motion only passes while the desk zone changes clearly more than it does at rest, so a still hand is still.
public final class DeskTracker {
    public let config: SonarConfig
    public var gateNear = 0.30
    public var gateFar = 0.85
    /// Echo strength (amplitude over the resting level) at which motion passes at half weight. Higher = steadier, less reach.
    public var steadiness = 5.0
    /// Echo-speed dead zone for weak echoes, m/s. It shrinks as the hand's echo gets stronger, so slow aiming still works up close.
    public var deadZone = 0.08
    /// Sideways boost. In the labeled finger/spoon recording, sideways moves changed (L−R) about a third as much as
    /// toward/back moves changed (L+R)/2.
    public var sidewaysGain = 2.6

    /// Free movement: sideways and up/down go through one shared gate as a single 2-D motion, so every angle passes alike.
    /// Off = the older mode, where each direction had its own gate and side strokes suppressed up/down. On real use that
    /// mode let only about 1 in 5 of the diagonal motion through.
    public var freeMovement = true
    /// How steady the heading is: seconds over which it is averaged, and how much of the motion across it gets through.
    public var headingTime = 0.09, acrossShare = 0.4
    /// Steadiness while the hand is clearly moving, and the dead zone, for free movement. Chosen on real recordings: still
    /// stretches stay still, and 22.5° steps of a simulated hand come out about 8° off.
    public var freeSteadiness = 4.0, freeDeadZone = 0.18
    private var heading = (x: 0.0, y: 0.0), flow = (x: 0.0, y: 0.0), moving = 0.0

    /// Net travel needed to break away from rest, meters. Jitter cancels itself out; a real stroke builds up.
    public var breakaway = 0.006
    /// Up/down boost, so a hand stroke covers about as much screen vertically as sideways.
    public var verticalGain = 3.0
    /// Steadiness used for up/down while a clear stroke is under way. The speakers face the desk, so a rising hand's echo
    /// fades (measured: 46% of an up stroke got through at its start, 20% at its end); this keeps following it.
    public var strokeSteadiness = 2.5
    /// How much each 17 cm slice of echo distance says about up/down, per speaker. Fitted on labeled finger and spoon moves
    /// with both speakers counting equally, so sideways moves (one path longer, one shorter) cancel out; checked on held-out objects and live strokes.
    private static let zoneTaps = 12
    public static var generalWeights: [[Double]] { zoneWeights }
    public var verticalWeights = DeskTracker.zoneWeights
    private static let zoneWeights: [[Double]] = [
        [-0.020, 0.032, 0.052, 0.014, 0.030, 0.019, 0.054, 0.061, -0.026, -0.002],
        [-0.045, 0.081, 0.106, 0.029, 0.017, -0.035, 0.025, 0.022, -0.000, 0.017],
    ]
    private var zoneR = [[Complex]](repeating: [Complex](repeating: .zero, count: 10), count: 2)
    private var zoneEnergy = [[Double]](repeating: [Double](repeating: 0, count: 10), count: 2)
    private var zoneFloor = [[Double]](repeating: [Double](repeating: .nan, count: 10), count: 2)
    private var smooth = (x: 0.0, y: 0.0)
    private var stroke = 0.0
    /// 1 while a clearly sideways stroke is under way.
    private var sidewaysStroke = 0.0
    private var zero = 0

    private var levelAtLock = 0.0
    private var level = 0.0
    private var interrupted = false
    private var steadyLevel = 0.0
    private var steadyFor = 0.0
    private var planted = true
    private var held = (x: 0.0, y: 0.0)
    private var recentSpeed = 0.0

    private let estimator: ChannelEstimator
    private let wavelengths: [Double]
    private let lag: Int
    private var sums = [[Double]](repeating: [], count: 2)
    private var gates: [[Int]] = [[], []]
    private var scale = [1.0, 1.0]
    private var frames = 0
    private var history: [[[Complex]]] = [[], []]
    private var previousDiff: [[Complex]] = [[], []]
    private var r = [Complex.zero, .zero]
    private var quick = [Complex.zero, .zero]
    private var energy = [0.0, 0.0]
    private var floorDB = [Double.nan, .nan]

    public init(config: SonarConfig) {
        self.config = config
        let probe = ProbeSignal(config: config)
        estimator = ChannelEstimator(probe: probe)
        wavelengths = (0..<2).map { config.speedOfSound / probe.referenceFrequency(channel: $0) }
        lag = max(1, Int((0.0213 * config.frameRate).rounded()))
        sums = [[Double]](repeating: [Double](repeating: 0, count: config.cirLength), count: 2)
    }

    public func process(window: [Float], startIndex: Int64) -> DeskSample {
        let cirs = estimator.estimate(window: window, startIndex: startIndex)
        let dt = 1 / config.frameRate
        let now = cirs.reduce(0) { $0 + $1.reduce(0) { $0 + $1.magnitudeSquared } }
        if watchForInterruption(now, dt) { return DeskSample(isInterrupted: true) }
        frames += 1
        let lockFrames = Int(0.5 * config.frameRate)
        if frames <= lockFrames {
            for ch in 0..<2 { sums[ch] = zip(sums[ch], cirs[ch]).map { $0 + $1.magnitude } }
            if frames == lockFrames { lock() }
            return DeskSample()
        }
        let alpha = 1 - exp(-dt / 0.04), quickAlpha = 1 - exp(-dt / 0.012)
        var speed = [0.0, 0.0], quickPath = [0.0, 0.0], above = [0.0, 0.0]
        for ch in 0..<2 {
            let m = config.cirLength
            let z = (0..<m).map { cirs[ch][($0 + zero) % m] * scale[ch] }   // index = distance beyond the direct path
            history[ch].append(z)
            guard history[ch].count > lag else { continue }
            let old = history[ch].removeFirst()
            let diff = zip(z, old).map { $0 - $1 }
            if !previousDiff[ch].isEmpty {
                let before = previousDiff[ch]
                let c = gates[ch].reduce(Complex.zero) { $0 + diff[$1] * before[$1].conjugate }
                for q in 0..<10 {
                    let taps = (q * Self.zoneTaps)..<((q + 1) * Self.zoneTaps)
                    let zc = taps.reduce(Complex.zero) { $0 + diff[$1] * before[$1].conjugate }
                    zoneR[ch][q] = zoneR[ch][q] + (zc - zoneR[ch][q]) * alpha
                    zoneEnergy[ch][q] += (taps.reduce(0) { $0 + diff[$1].magnitudeSquared } - zoneEnergy[ch][q]) * alpha
                }
                r[ch] = r[ch] + (c - r[ch]) * alpha
                quick[ch] = quick[ch] + (c - quick[ch]) * quickAlpha
                energy[ch] += (gates[ch].reduce(0) { $0 + diff[$1].magnitudeSquared } - energy[ch]) * alpha
            }
            previousDiff[ch] = diff
            let db = 10 * log10(energy[ch] + 1e-12)
            let ready = frames > lockFrames + 4 * lag
            floorDB[ch] = Self.restingLevel(floorDB[ch], db, dt, ready: ready)
            for q in 0..<10 { zoneFloor[ch][q] = Self.restingLevel(zoneFloor[ch][q], 10 * log10(zoneEnergy[ch][q] + 1e-12), dt, ready: ready) }
            above[ch] = floorDB[ch].isNaN ? 0 : db - floorDB[ch]
            speed[ch] = -r[ch].phase / (2 * .pi) * wavelengths[ch] / dt
            quickPath[ch] = -quick[ch].phase / (2 * .pi) * wavelengths[ch]
        }
        let activity = min(above[0], above[1])
        // Pass motion in proportion to how clearly it stands out, rather than switching on and off.
        let strength = pow(10, (above[0] + above[1]) / 40)
        let base = DeskSample(activity: activity, isLocked: true, pathLeft: speed[0] * dt, pathRight: speed[1] * dt,
                              strength: overallStrength(), quickLeft: quickPath[0], quickRight: quickPath[1])
        guard !floorDB[0].isNaN, !floorDB[1].isNaN, strength.isFinite else { return base }
        let vx = (speed[0] - speed[1]) / 1.3, vy = (speed[0] + speed[1]) / 2
        if freeMovement { return free(base, strength: strength, vx: vx * sidewaysGain, vy: verticalRaw(dt: dt), dt: dt) }
        var weight = strength * strength / (strength * strength + steadiness * steadiness)
        let dead = deadZone / (1 + pow(strength / 8, 2))
        let u = min(1, max(0, ((vx * vx + vy * vy).squareRoot() - dead) / dead))
        weight *= u * u * (3 - 2 * u)
        let dx = vx * sidewaysGain * weight * dt
        let dy = verticalSpeed(strength: strength, sideways: vx * sidewaysGain, dt: dt) * dt
        recentSpeed += ((dx * dx + dy * dy).squareRoot() / dt - recentSpeed) * (1 - exp(-dt / 0.1))
        if planted {
            let leak = exp(-dt / 0.25)
            held = (held.x * leak + dx, held.y * leak + dy / 2)   // up/down is boosted, and so is its jitter
            guard (held.x * held.x + held.y * held.y).squareRoot() > breakaway else { return base }
            planted = false
            held = (0, 0)
        } else if recentSpeed < 0.015 {
            planted = true
        }
        return DeskSample(dx: dx, dy: dy, activity: activity, isMoving: true,
                          isLocked: true, pathLeft: base.pathLeft, pathRight: base.pathRight,
                          strength: base.strength, quickLeft: base.quickLeft, quickRight: base.quickRight)
    }

    /// Drops quickly, creeps up slowly so a long stroke doesn't become "rest".
    private static func restingLevel(_ floor: Double, _ db: Double, _ dt: Double, ready: Bool) -> Double {
        if floor.isNaN { return ready ? db : floor }
        return db < floor ? floor + (db - floor) * (1 - exp(-dt / 0.3)) : floor + min(db - floor, 0.5 * dt)
    }

    private func overallStrength() -> Double {
        var db = 0.0
        for ch in 0..<2 { for q in 0..<10 { db += 10 * log10(zoneEnergy[ch][q] + 1e-12) - zoneFloor[ch][q] } }
        return db.isFinite ? pow(10, db / 20 / 20) : 1
    }

    /// One gate for the whole motion, then a steadied heading: motion along it passes at once, motion across it is damped.
    private func free(_ base: DeskSample, strength: Double, vx: Double, vy: Double, dt: Double) -> DeskSample {
        flow.x += (vx - flow.x) * (1 - exp(-dt / 0.045)); flow.y += (vy - flow.y) * (1 - exp(-dt / 0.045))
        let pace = hypot(flow.x, flow.y)
        let clear = pace > 0.12 && strength > (moving < 0.5 ? 2.6 : 1.6)
        moving += ((clear ? 1 : 0) - moving) * (1 - exp(-dt / (clear ? 0.05 : 0.10)))
        let k = steadiness + (min(freeSteadiness, steadiness) - steadiness) * moving
        let dead = freeDeadZone / (1 + pow(strength / 8, 2)), u = min(1, max(0, (pace - dead) / dead))
        let weight = strength * strength / (strength * strength + k * k) * u * u * (3 - 2 * u)
        let v = (x: flow.x * weight, y: flow.y * weight), a = 1 - exp(-dt / headingTime)
        heading.x += (v.x - heading.x) * a; heading.y += (v.y - heading.y) * a
        let h = hypot(heading.x, heading.y)
        var out = v
        if h > 0.01 {
            let d = (x: heading.x / h, y: heading.y / h), along = v.x * d.x + v.y * d.y
            out = (along * d.x + (v.x - along * d.x) * acrossShare, along * d.y + (v.y - along * d.y) * acrossShare)
        }
        let dx = out.x * dt, dy = out.y * dt
        recentSpeed += (hypot(out.x, out.y) - recentSpeed) * (1 - exp(-dt / 0.1))
        if planted {
            let leak = exp(-dt / 0.25)
            held = (held.x * leak + dx, held.y * leak + dy)
            guard hypot(held.x, held.y) > breakaway else { return base }
            planted = false
            held = (0, 0)
        } else if recentSpeed < 0.015 { planted = true }
        var s = base
        s.dx = dx; s.dy = dy; s.isMoving = true
        return s
    }

    /// Up/down speed before any gating, m/s. + = echo path getting longer (hand rising, or coming toward you).
    private func verticalRaw(dt: Double) -> Double {
        var sum = 0.0, trust = 0.0, total = 0.0
        for ch in 0..<2 {
            for q in 0..<10 {
                let s2 = pow(10, (10 * log10(zoneEnergy[ch][q] + 1e-12) - zoneFloor[ch][q]) / 10)
                guard s2.isFinite else { return 0 }
                let w = verticalWeights[ch][q], a = s2 / (s2 + 25)
                sum += w * a * -zoneR[ch][q].phase / (2 * .pi) * wavelengths[ch] / dt
                trust += abs(w) * a
                total += abs(w)
            }
        }
        // Dividing by how many zones currently hear the hand keeps the speed right as it moves out of some of them.
        return sum / max(0.15, trust / total) * verticalGain
    }

    /// Up/down speed in the older mode, m/s.
    private func verticalSpeed(strength: Double, sideways: Double, dt: Double) -> Double {
        let v = verticalRaw(dt: dt)
        smooth.x += (sideways - smooth.x) * 0.06
        smooth.y += (v - smooth.y) * 0.06
        // Past a speaker, both paths lengthen even though the hand still moves sideways, which reads as "up" (it feels
        // like being squeezed toward a screen edge). A stroke that began sideways therefore stays mostly sideways.
        let sidewaysNow = abs(smooth.x) > 0.6 && abs(smooth.x) > 1.6 * abs(smooth.y)
        sidewaysStroke += ((sidewaysNow ? 1 : 0) - sidewaysStroke) * (dt / (sidewaysNow ? 0.05 : 0.30))
        let clear = sidewaysStroke < 0.5 && strength > (stroke < 0.5 ? 2.6 : 1.6) && abs(smooth.y) > 0.1 && abs(smooth.y) > 0.5 * abs(smooth.x)
        stroke += ((clear ? 1 : 0) - stroke) * (dt / (clear ? 0.04 : 0.10))
        let k = steadiness + (min(strokeSteadiness, steadiness) - steadiness) * stroke
        let out = v * strength * strength / (strength * strength + k * k)
        let dead = deadZone / (1 + pow(strength / 8, 2)) * verticalGain / 4
        let u = min(1, max(0, (abs(out) - dead) / dead))
        return out * u * u * (3 - 2 * u) * (1 - 0.85 * sidewaysStroke)
    }

    /// True while the sonar signal can't be trusted. Once it is back and steady for 0.4 s, everything is relearned from
    /// scratch. (Measured: dictation cut the probe by ~130 dB; the resting level followed it down, and the
    /// pointer then ran wild for minutes after the signal returned.)
    private func watchForInterruption(_ now: Double, _ dt: Double) -> Bool {
        if !interrupted {
            level += (now - level) * (1 - exp(-dt / 0.02))
            guard levelAtLock > 0 else { return false }
            // One frame 20 dB down is already enough; a hand near the speaker changes the total far less than that.
            guard now < levelAtLock / 100 || level < levelAtLock / 10 || level > levelAtLock * 10 else { return false }
            interrupted = true
            steadyFor = 0
        }
        let present = now > levelAtLock * 1e-4
        steadyLevel = steadyFor == 0 ? now : steadyLevel
        let steady = present && now < steadyLevel * 1.6 && now > steadyLevel / 1.6
        steadyFor = steady ? steadyFor + dt : 0
        guard steadyFor > 0.4 else { return true }
        interrupted = false
        level = now
        relearn()
        return false
    }

    private func relearn() {
        frames = 0
        levelAtLock = 0
        sums = [[Double]](repeating: [Double](repeating: 0, count: config.cirLength), count: 2)
        history = [[], []]
        previousDiff = [[], []]
        r = [.zero, .zero]
        quick = [.zero, .zero]
        energy = [0, 0]
        floorDB = [.nan, .nan]
        zoneR = [[Complex]](repeating: [Complex](repeating: .zero, count: 10), count: 2)
        zoneEnergy = [[Double]](repeating: [Double](repeating: 0, count: 10), count: 2)
        zoneFloor = [[Double]](repeating: [Double](repeating: .nan, count: 10), count: 2)
        smooth = (0, 0)
        heading = (0, 0); flow = (0, 0); moving = 0
        stroke = 0
        sidewaysStroke = 0
        planted = true
        held = (0, 0)
        recentSpeed = 0
    }

    /// Both speakers share one zero distance. Each alone has several near-equal echo peaks; picking them separately
    /// once put the right speaker's zone 49 cm off, which scrambled steering.
    private func lock() {
        let m = config.cirLength
        let peaks = sums.map { max($0.max() ?? 0, 1e-12) }
        let joint = (0..<m).map { sums[0][$0] / peaks[0] + sums[1][$0] / peaks[1] }
        zero = joint.indices.max { joint[$0] < joint[$1] } ?? 0
        let gate = (0..<m).filter {
            let e = Double($0) * config.tapMeters
            return e >= gateNear && e <= gateFar
        }
        gates = [gate, gate]
        scale = peaks.map { Double(frames) / $0 }
        levelAtLock = level
    }
}
