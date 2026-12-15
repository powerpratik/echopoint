import AppKit
import ApplicationServices
import os

/// Finds clickable things around the pointer through macOS Accessibility (needs the permission clicks already use).
/// Only positions and roles are read; no text or contents.
final class TargetFinder: @unchecked Sendable {
    private let queue = DispatchQueue(label: "echopoint.targets", qos: .userInteractive)
    private let system = AXUIElementCreateSystemWide()
    private let lock = OSAllocatedUnfairLock()
    private var busy = false
    private var found: [(rect: CGRect, seen: Double)] = []
    private var asked: Set<pid_t> = []
    private(set) var lookups = 0, lastMs = 0.0

    private static let roles: Set<String> = [
        "AXButton", "AXLink", "AXMenuItem", "AXMenuBarItem", "AXMenuButton", "AXPopUpButton", "AXCheckBox", "AXRadioButton",
        "AXTextField", "AXSearchField", "AXComboBox", "AXDisclosureTriangle", "AXDockItem", "AXIncrementor", "AXSwitch",
    ]

    private static let ring: [CGPoint] = {
        var out = [CGPoint.zero]
        for (radius, count) in [(30.0, 6), (62.0, 10)] {
            for i in 0..<count {
                let a = 2 * Double.pi * Double(i) / Double(count)
                out.append(CGPoint(x: radius * cos(a), y: radius * sin(a)))
            }
        }
        return out
    }()

    init() { AXUIElementSetMessagingTimeout(system, 0.05) }

    var targets: [CGRect] { lock.withLock { found.map(\.rect) } }
    var stats: (count: Int, lookups: Int, ms: Double) { lock.withLock { (found.count, lookups, lastMs) } }

    /// Look around `p`; returns at once, results arrive in `targets`.
    func look(around p: CGPoint) {
        guard lock.withLock({ () -> Bool in if busy { return false }; busy = true; return true }) else { return }
        queue.async { [self] in
            let began = ProcessInfo.processInfo.systemUptime
            var rects: [CGRect] = []
            let ring = Self.ring
            for o in ring {
                let q = CGPoint(x: p.x + o.x, y: p.y + o.y)
                if rects.contains(where: { $0.contains(q) }) { continue }
                if ProcessInfo.processInfo.systemUptime - began > 0.12 { break }   // a slow app must not hold things up
                if let r = clickable(at: q), !rects.contains(r) { rects.append(r) }
            }
            let now = ProcessInfo.processInfo.systemUptime
            lock.withLock {
                let kept = found.filter { f in now - f.seen < 0.5 && !rects.contains(f.rect) }
                found = rects.map { ($0, now) } + kept
                lookups += 1; lastMs = (now - began) * 1000; busy = false
            }
        }
    }

    /// Diagnostic: which apps on screen expose clickable things (app names and counts only).
    func survey() {
        queue.async { [self] in
            let b = CGDisplayBounds(CGMainDisplayID())
            var seen: [String: (hits: Int, targets: Set<String>)] = [:], calls = 0
            let began = ProcessInfo.processInfo.systemUptime
            for x in stride(from: b.minX + 20, to: b.maxX, by: 45) {
                for y in stride(from: b.minY + 8, to: b.maxY, by: 30) {
                    var hit: AXUIElement?, pid: pid_t = 0
                    calls += 1
                    guard AXUIElementCopyElementAtPosition(system, Float(x), Float(y), &hit) == .success, let e = hit else { continue }
                    AXUIElementGetPid(e, &pid)
                    let name = NSRunningApplication(processIdentifier: pid)?.localizedName ?? "?"
                    var v = seen[name] ?? (0, [])
                    v.hits += 1
                    if let r = clickable(at: CGPoint(x: x, y: y)) { v.targets.insert("\(r)") }
                    seen[name] = v
                }
            }
            let ms = (ProcessInfo.processInfo.systemUptime - began) * 1000 / Double(max(1, calls))
            print(String(format: "survey %.1f ms per point: ", ms) + seen.map { "\($0.key) \($0.value.targets.count) targets in \($0.value.hits) points" }.joined(separator: "; "))
            fflush(stdout)
        }
    }

    private func clickable(at p: CGPoint) -> CGRect? {
        var hit: AXUIElement?
        guard AXUIElementCopyElementAtPosition(system, Float(p.x), Float(p.y), &hit) == .success, var e = hit else { return nil }
        // Electron apps expose their buttons only once an assistive app asks (documented switch; it resets when they quit).
        // Other apps don't know the attribute and ignore it.
        var pid: pid_t = 0
        if AXUIElementGetPid(e, &pid) == .success, asked.insert(pid).inserted {
            AXUIElementSetAttributeValue(AXUIElementCreateApplication(pid), "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        for _ in 0..<4 {   // the hit is often a label or icon inside the button
            if let role = value(e, kAXRoleAttribute) as? String {
                if Self.roles.contains(role), let r = frame(e), r.width >= 6, r.height >= 6, r.width < 700, r.height < 160 { return r }
                if role == "AXWindow" || role == "AXApplication" { return nil }
            }
            guard let up = value(e, kAXParentAttribute), CFGetTypeID(up) == AXUIElementGetTypeID() else { return nil }
            e = up as! AXUIElement
        }
        return nil
    }
    private func value(_ e: AXUIElement, _ key: String) -> CFTypeRef? {
        var v: CFTypeRef?
        return AXUIElementCopyAttributeValue(e, key as CFString, &v) == .success ? v : nil
    }
    private func frame(_ e: AXUIElement) -> CGRect? {
        guard let a = value(e, kAXPositionAttribute), let b = value(e, kAXSizeAttribute),
              CFGetTypeID(a) == AXValueGetTypeID(), CFGetTypeID(b) == AXValueGetTypeID() else { return nil }
        var p = CGPoint.zero, s = CGSize.zero
        AXValueGetValue(a as! AXValue, .cgPoint, &p); AXValueGetValue(b as! AXValue, .cgSize, &s)
        return CGRect(origin: p, size: s)
    }
}
