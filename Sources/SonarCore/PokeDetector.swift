import Foundation

/// A poke: the hand rests, jabs toward the screen, springs straight back, and rests again.
///
/// Both echo paths shorten together and then lengthen, all within about half a second. The detector looks at that whole
/// dip-and-rise and judges it relative to its own size, because echoes in a real room are too soft-edged for fixed limits.
/// Limits were set on half of a set of real room recordings with a simulated hand mixed in, and checked on the other half:
/// about 4 of 5 pokes found when the echo is clear, none of 768 pushes, swipes and diagonals mistaken for one, and 1 false
/// poke in 33 minutes of real movement. In the first real session it recognized
/// none: real jabs were about half as fast, twice as long, and without clear stillness around them.
public struct PokeDetector: Sendable {
    /// Why the last poke-like move did or didn't count. Shown in the app, so a near miss tells you what to change.
    public enum Verdict: String, Sendable { case none, poke, tooSlow, notStillBefore, notStillAfter, sideways, tooFaint }

    /// Typical speed of jab and return together, m/s of echo path, and the least either may have.
    public var speed = 0.14, weakest = 0.06
    /// Longest time from the fastest point of the jab to that of the return, and for the whole gesture, seconds.
    public var longestGap = 0.36, longestTotal = 0.56
    /// Movement allowed just before and after, relative to the gesture itself.
    public var before = 0.35, after = 0.45
    /// Left/right difference allowed, relative to the gesture itself.
    public var sideways = 0.9
    public private(set) var last = Verdict.none
    /// Counts every verdict, so the app can notice a new one.
    public private(set) var verdicts = 0

    private let dt: Double
    private let rate: Double
    private var left: [Double] = [], right: [Double] = [], activity: [Double] = []
    private var l = 0.0, r = 0.0
    private var dips: [Int] = []          // positions of possible jabs in the buffers
    private var decidedUpTo = 0

    public init(frameRate: Double) { rate = frameRate; dt = 1 / frameRate }

    private func n(_ seconds: Double) -> Int { Int((seconds * rate).rounded()) }
    private func v(_ i: Int) -> Double { (left[i] + right[i]) / 2 }

    /// One tracker update. True once per poke, about 0.1 s after the hand has come to rest again.
    public mutating func process(_ s: DeskSample) -> Bool {
        guard s.isLocked, !s.isInterrupted else {
            left.removeAll(); right.removeAll(); activity.removeAll(); dips.removeAll(); l = 0; r = 0; decidedUpTo = 0
            return false
        }
        let power = pow(10, s.activity / 10), weight = power / (power + 4), k = 1 - exp(-dt / 0.02)
        l += (s.quickLeft / dt * weight - l) * k
        r += (s.quickRight / dt * weight - r) * k
        left.append(l); right.append(r); activity.append(s.activity)
        let keep = n(1.6)
        if left.count > 2 * keep {
            let drop = left.count - keep
            left.removeFirst(drop); right.removeFirst(drop); activity.removeFirst(drop)
            dips = dips.map { $0 - drop }.filter { $0 > n(0.5) }
            decidedUpTo = max(0, decidedUpTo - drop)
        }
        let near = n(0.12), i = left.count - 1 - near
        if i > n(0.5), i >= decidedUpTo, v(i) < -0.05, !(i - near...i + near).contains(where: { v($0) < v(i) }) { dips.append(i) }
        for dip in dips {
            guard let verdict = judge(dip) else { continue }
            dips.removeAll { $0 == dip }
            if verdict != .none { last = verdict; verdicts += 1 }
            if verdict == .poke { decidedUpTo = left.count; dips.removeAll(); return true }
        }
        return false
    }

    /// nil = can't tell yet.
    private func judge(_ jab: Int) -> Verdict? {
        let now = left.count - 1
        guard now - jab < n(1.1) else { return Verdict.none }
        var back = jab
        for i in jab...min(now, jab + n(0.5)) where v(i) > v(back) { back = i }
        guard v(back) > 0.05 else { return nil }
        var end = back
        while end < now, v(end) > 0.25 * v(back) { end += 1 }
        guard now - end >= near else { return nil }

        var start = jab
        while start > jab - n(0.35), start > n(0.16), v(start) < 0.2 * v(jab) { start -= 1 }
        var turn = jab
        while turn < back, v(turn) < 0 { turn += 1 }
        let jabSpeed = -v(jab), backSpeed = v(back), size = (jabSpeed * backSpeed).squareRoot()
        let inward = -(start..<turn).reduce(0) { $0 + v($1) } * dt, outward = (turn..<end).reduce(0) { $0 + v($1) } * dt
        guard inward > 0, (0.3...9).contains(outward / inward), end > start, (start..<end).contains(where: { activity[$0] > 8 }) else { return Verdict.none }
        let quietBefore = (max(0, start - n(0.15))..<start).reduce(0) { max($0, abs(v($1))) } / size
        let quietAfter = (end + n(0.02)...now).reduce(0) { max($0, abs(v($1))) } / size
        let drift = { (a: Int, b: Int) in abs((a..<b).reduce(0.0) { $0 + self.left[$1] - self.right[$1] }) * dt }
        let aside = max(drift(start, turn), drift(turn, end)) / ((inward + outward) / 2)
        let gap = Double(back - jab) * dt, total = Double(end - start) * dt
        let together = max(left[jab], right[jab]) / v(jab) > 0.5 && min(left[back], right[back]) / v(back) > 0.5

        var wrong: [Verdict] = []
        if gap >= longestGap || total >= longestTotal { wrong.append(.tooSlow) }
        if quietBefore >= before { wrong.append(.notStillBefore) }
        if quietAfter >= after { wrong.append(.notStillAfter) }
        if aside >= sideways || !together { wrong.append(.sideways) }
        if size <= speed || min(jabSpeed, backSpeed) <= weakest { wrong.append(.tooFaint) }
        if gap <= 0.07 { return Verdict.none }
        return wrong.isEmpty ? .poke : wrong.count == 1 ? wrong[0] : Verdict.none   // only near misses are worth a hint
    }
    private var near: Int { n(0.12) }
}
