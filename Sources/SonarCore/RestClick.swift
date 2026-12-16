import CoreGraphics

/// Clicks once when the pointer, moved there by hand, has rested on the same button for a moment.
/// Moving again starts the count over; the same button clicks again only after the pointer has left it.
public struct RestClick {
    public var time = 0.9
    /// 0…1 while counting, nil otherwise. Drawn as the ring beside the pointer.
    public private(set) var progress: Double?
    private var target: CGRect?, start: Double?, done = false
    public init() {}

    /// - Parameters: the button the pointer is held on, if any; whether the hand is moving; seconds.
    public mutating func update(target t: CGRect?, pointer: CGPoint, moving: Bool, now: Double) -> Bool {
        guard let t, t.insetBy(dx: -4, dy: -4).contains(pointer) else { cancel(); return false }
        if t != target { target = t; start = nil; done = false }
        guard !done, !moving else { start = nil; progress = nil; return false }
        let s = start ?? now
        start = s
        progress = min(1, (now - s) / time)
        guard now - s >= time else { return false }
        clicked()
        return true
    }
    /// Something else just clicked here, so don't click again.
    public mutating func clicked() { done = true; start = nil; progress = nil }
    public mutating func cancel() { target = nil; start = nil; done = false; progress = nil }
}
