import AppKit
import ApplicationServices
import Combine
import SwiftUI
import SonarCore
import os

private let ownEventTag: Int64 = 0xEC40

/// Sonar thread in, 120 Hz cursor out. The physical mouse and keyboard always win.
final class DeskModel: ObservableObject, @unchecked Sendable {
    @Published var status = "Starting…"
    @Published var enabled = true
    /// Pointer travel per hand movement, set separately for each direction. Both start from the older single speed setting.
    @Published var speedX = DeskModel.savedSpeed("speedX") { didSet { UserDefaults.standard.set(speedX, forKey: "speedX") } }
    @Published var speedY = DeskModel.savedSpeed("speedY") { didSet { UserDefaults.standard.set(speedY, forKey: "speedY") } }
    private static func savedSpeed(_ key: String) -> Double {
        let d = UserDefaults.standard
        return d.object(forKey: key) as? Double ?? d.object(forKey: "speed") as? Double ?? 1
    }
    @Published var steadiness = UserDefaults.standard.object(forKey: "steadiness") as? Double ?? 5.0 { didSet { UserDefaults.standard.set(steadiness, forKey: "steadiness"); let v = steadiness; lock.withLock { wantedSteadiness = v } } }
    @Published var clicksAllowed = AXIsProcessTrusted()
    /// Pushing toward the screen moves the pointer up, like a mouse.
    @Published var pushIsUp = UserDefaults.standard.object(forKey: "pushIsUp") as? Bool ?? true { didSet { UserDefaults.standard.set(pushIsUp, forKey: "pushIsUp") } }

    @Published var magnetOn = UserDefaults.standard.object(forKey: "magnetOn") as? Bool ?? true { didSet { UserDefaults.standard.set(magnetOn, forKey: "magnetOn") } }

    /// Rest on a button for a moment to click it. Off until the user turns it on: it clicks by itself.
    @Published var hoverClick = UserDefaults.standard.bool(forKey: "hoverClick") { didSet { UserDefaults.standard.set(hoverClick, forKey: "hoverClick"); hoverStart = nil; ring.hide() } }
    private let hoverTime = 0.9
    private var hoverStart: Double?, hoverTarget: CGRect?, hoverDone = false
    private let ring = HoverRing()
    private var stroke = StrokeControl()
    private var swipes = 0
    private var lastMotion = (StrokeControl.Motion.none, -10.0)
    private var counts: [StrokeControl.Motion: Int] = [:]
    private let finder = TargetFinder()
    private var magnet = TargetMagnet()
    private var rest = RestSpot()
    private var pullTicks = 0

    private let lock = OSAllocatedUnfairLock()
    private var tracker: DeskTracker?
    private var taps: TapDetector?
    private var wantedSteadiness = 5.0
    private var pending = (x: 0.0, y: 0.0, taps: 0)
    private var latest = DeskSample()
    private var peak = 0.0
    private var interruptedFrames = 0
    private(set) var trail: [(CGPoint, Double)] = []

    // Main thread
    private var fx = OneEuroFilter(minCutoff: 3, beta: 0.004), fy = OneEuroFilter(minCutoff: 3, beta: 0.004)
    private var raw = CGPoint.zero, out = CGPoint.zero, carry = CGPoint.zero
    private var lastPhysical = -10.0, lastDrive = -10.0, lastClick = -10.0, clickCount = 1
    private var positions: [(Double, CGPoint)] = []
    var clicks = 0, taps5 = 0, movedPx = 0.0, movingTicks = 0, ticks = 0
    private var activities: [Double] = []
    private var monitors: [Any] = []

    init() { wantedSteadiness = steadiness }

    // MARK: sonar thread
    func configure(_ cfg: SonarConfig) { lock.withLock { tracker = DeskTracker(config: cfg); taps = TapDetector(sampleRate: cfg.sampleRate) } }
    func ingest(_ window: [Float], _ start: Int64) {
        lock.withLock {
            guard let tracker else { return }
            tracker.steadiness = wantedSteadiness
            let s = tracker.process(window: window, startIndex: start)
            let tap = taps?.process(window.suffix(tracker.config.hop)) ?? false
            latest = s; peak = max(peak, s.activity)
            pending.x += s.dx; pending.y += s.dy
            if s.isInterrupted { interruptedFrames += 1 }
            if tap, !s.isInterrupted { pending.taps += 1 }
        }
    }

    // MARK: main thread
    func watchPhysicalMouse() {
        let kinds: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged, .leftMouseDown, .rightMouseDown, .scrollWheel]
        let note: (NSEvent) -> Void = { [weak self] e in
            guard let self, e.cgEvent?.getIntegerValueField(.eventSourceUserData) != ownEventTag else { return }
            self.lastPhysical = ProcessInfo.processInfo.systemUptime
        }
        if let m = NSEvent.addGlobalMonitorForEvents(matching: kinds, handler: note) { monitors.append(m) }
        if let m = NSEvent.addLocalMonitorForEvents(matching: kinds, handler: { note($0); return $0 }) { monitors.append(m) }
    }

    func sample() -> DeskSample { lock.withLock { latest } }

    func tick(dt: Double) {
        let now = ProcessInfo.processInfo.systemUptime
        let (p, s) = lock.withLock { () -> ((x: Double, y: Double, taps: Int), DeskSample) in
            defer { pending = (0, 0, 0) }; return (pending, latest)
        }
        ticks += 1; if s.isMoving { movingTicks += 1 }
        activities.append(s.activity)
        let typing = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.7
        let physical = now - lastPhysical < 0.5
        taps5 += p.taps
        guard enabled, !physical, !typing else { positions.removeAll(); magnet = TargetMagnet(); rest = RestSpot(); stroke = StrokeControl(); cancelHover(); trim(now); return }

        // Meters of hand motion → pixels, with mild acceleration: slow is precise, fast crosses the screen.
        let before = stroke.swipes
        let m = stroke.process(dx: p.x, dy: p.y, dt: dt)
        swipes += stroke.swipes - before
        if stroke.motion != .none {
            if stroke.motion != lastMotion.0 || now - lastMotion.1 > 0.3 { counts[stroke.motion, default: 0] += 1 }
            lastMotion = (stroke.motion, now)
        }
        // Path shorter = pushing toward the screen = up, like a mouse on the desk.
        let d = CGPoint(x: m.dx * 5200, y: m.dy * (pushIsUp ? 5200 : -5200))
        let v = hypot(d.x, d.y) / max(dt, 0.001)
        let gain = (0.55 + 1.1 * min(1, v / 1600))
        raw.x += d.x * gain * speedX; raw.y += d.y * gain * speedY
        let next = CGPoint(x: fx.filter(raw.x, dt: dt), y: fy.filter(raw.y, dt: dt))
        var step = CGPoint(x: next.x - out.x, y: next.y - out.y)
        out = next
        if hypot(step.x, step.y) > 0.05 { lastDrive = now }
        // The pull only finishes moves your hand started; it never moves the pointer on its own.
        if magnetOn, clicksAllowed, now - lastDrive < 0.6, let c = CGEvent(source: nil)?.location {
            finder.look(around: CGPoint(x: c.x + step.x * 8, y: c.y + step.y * 8))
            let pulled = magnet.adjust(pointer: c, step: CGVector(dx: step.x, dy: step.y), targets: finder.targets, dt: dt)
            if magnet.held != nil { pullTicks += 1 }
            step = CGPoint(x: pulled.dx, y: pulled.dy)
        }
        step = CGPoint(x: step.x + carry.x, y: step.y + carry.y)
        if hypot(step.x, step.y) > 0.4 { move(by: step); carry = .zero } else { carry = step }
        if let c = CGEvent(source: nil)?.location { rest.update(c, at: now) }
        if p.taps > 0, now - lastDrive < 4 { click(now); hoverDone = true; ring.hide() }
        hover(now)
        trim(now)
    }

    private func cancelHover() { hoverStart = nil; hoverTarget = nil; hoverDone = false; ring.hide() }

    /// Clicks once after the pointer has settled on the same button for `hoverTime`. Moving off or the real mouse cancels.
    private func hover(_ now: Double) {
        guard hoverClick, magnetOn, clicksAllowed, let t = magnet.held, let c = CGEvent(source: nil)?.location, t.insetBy(dx: -4, dy: -4).contains(c) else { return cancelHover() }
        if t != hoverTarget { hoverTarget = t; hoverStart = nil; hoverDone = false; ring.hide() }
        if hoverDone { return }
        if stroke.motion != .none { hoverStart = nil; ring.hide(); return }   // count only while your hand is resting
        let start = hoverStart ?? now; hoverStart = start
        ring.show(at: c, progress: (now - start) / hoverTime)
        if now - start >= hoverTime { hoverDone = true; ring.hide(); click(now) }
    }

    /// The last motion it recognized, kept on screen briefly so it can be read.
    var seen: (text: String, fresh: Bool) {
        let fresh = ProcessInfo.processInfo.systemUptime - lastMotion.1 < 0.7
        let m = lastMotion.0, up = pushIsUp ? -1 : 1
        if m.returning { return ("Return (ignored)", fresh) }
        guard m != .none else { return ("–", fresh) }
        let arrows = ["-1,1": "↖", "0,1": "↑", "1,1": "↗", "-1,0": "←", "1,0": "→", "-1,-1": "↙", "0,-1": "↓", "1,-1": "↘"]
        let names = [m.depth == up ? "Up" : m.depth == -up ? "Down" : "", m.sideways < 0 ? "Left" : m.sideways > 0 ? "Right" : ""].filter { !$0.isEmpty }
        return ((arrows["\(m.sideways),\(m.depth * up)"] ?? "") + "  " + names.joined(separator: " + "), fresh)
    }
    var tally: String {
        let n = { (m: StrokeControl.Motion) in self.counts[m] ?? 0 }
        let diagonal = counts.filter { $0.key.sideways != 0 && $0.key.depth != 0 }.values.reduce(0, +)
        return "left \(n(.left))  ·  right \(n(.right))  ·  push \(n(.push))  ·  pull \(n(.pull))  ·  diagonal \(diagonal)  ·  swipes \(swipes)"
    }

    private func trim(_ now: Double) {
        if let c = CGEvent(source: nil)?.location { positions.append((now, c)); trail.append((c, now)) }
        positions.removeAll { now - $0.0 > 0.4 }; trail.removeAll { now - $0.1 > 1.5 }
    }

    private func move(by d: CGPoint) {
        guard let c = CGEvent(source: nil)?.location else { return }
        let b = CGDisplayBounds(CGMainDisplayID())
        let p = CGPoint(x: min(max(c.x + d.x, b.minX), b.maxX - 1), y: min(max(c.y + d.y, b.minY), b.maxY - 1))
        movedPx += hypot(d.x, d.y)
        if clicksAllowed, let e = CGEvent(mouseEventSource: nil, mouseType: .mouseMoved, mouseCursorPosition: p, mouseButton: .left) {
            e.setIntegerValueField(.eventSourceUserData, value: ownEventTag); e.post(tap: .cghidEventTap)   // apps see hover
        } else {
            CGWarpMouseCursorPosition(p)
            CGAssociateMouseAndMouseCursorPosition(1)   // otherwise macOS ignores the real mouse for 0.25 s
        }
    }

    private func click(_ now: Double) {
        clicks += 1
        guard clicksAllowed else { return }
        // Click where the pointer last rested: reaching down to tap, or flicking, nudges it off the spot.
        let p = rest.recent(at: now) ?? positions.last { now - $0.0 > 0.11 }?.1 ?? CGEvent(source: nil)?.location ?? .zero
        clickCount = now - lastClick < NSEvent.doubleClickInterval ? clickCount + 1 : 1
        lastClick = now
        for type in [CGEventType.leftMouseDown, .leftMouseUp] {
            guard let e = CGEvent(mouseEventSource: nil, mouseType: type, mouseCursorPosition: p, mouseButton: .left) else { continue }
            e.setIntegerValueField(.mouseEventClickState, value: Int64(clickCount))
            e.setIntegerValueField(.eventSourceUserData, value: ownEventTag); e.post(tap: .cghidEventTap)
        }
    }

    /// Every 5 s: check permission, log signal quality (numbers only).
    func housekeeping() {
        let t = AXIsProcessTrusted(); if t != clicksAllowed { clicksAllowed = t }
        let (pk, cut) = lock.withLock { () -> (Double, Int) in defer { peak = 0; interruptedFrames = 0 }; return (peak, interruptedFrames) }
        let a = activities.sorted(); activities.removeAll(keepingCapacity: true)
        let q = { (f: Double) in a.isEmpty ? 0 : a[min(a.count - 1, Int(f * Double(a.count)))] }
        print(String(format: "locked=%@ on=%@ activity50/95/max=%.1f/%.1f/%.1f moving=%.0f%% moved=%.0fpx taps=%d clicks=%d seen=%@ held=%.0f%% targets=%d lookups=%d/%.0fms interrupted=%d hover=%@ steadiness=%.1f speedX=%.2f speedY=%.2f clicksAllowed=%@",
                     sample().isLocked ? "yes" : "no", enabled ? "yes" : "no", q(0.5), q(0.95), pk, 100 * Double(movingTicks) / Double(max(1, ticks)),
                     movedPx, taps5, clicks, tally.replacingOccurrences(of: "  ·  ", with: "/").replacingOccurrences(of: " ", with: ""), 100 * Double(pullTicks) / Double(max(1, ticks)), finder.stats.count, finder.stats.lookups, finder.stats.ms, cut, hoverClick ? "yes" : "no", steadiness, speedX, speedY, clicksAllowed ? "yes" : "no"))
        fflush(stdout)
        movingTicks = 0; ticks = 0; movedPx = 0; taps5 = 0; pullTicks = 0
    }

    func surveyTargets() { finder.survey() }
    func askForClicks() { clicksAllowed = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }
}

/// Small countdown ring beside the pointer. Clicks pass through it.
final class HoverRing {
    private final class Arc: NSView {
        var progress = 0.0
        override func draw(_ r: NSRect) {
            let c = CGPoint(x: bounds.midX, y: bounds.midY), track = NSBezierPath(ovalIn: bounds.insetBy(dx: 4, dy: 4)), p = NSBezierPath()
            NSColor.black.withAlphaComponent(0.35).setStroke(); track.lineWidth = 5; track.stroke()
            p.appendArc(withCenter: c, radius: bounds.width / 2 - 4, startAngle: 90, endAngle: 90 - 360 * min(1, progress), clockwise: true)
            NSColor.systemGreen.setStroke(); p.lineWidth = 4; p.stroke()
        }
    }
    private let arc = Arc(frame: CGRect(x: 0, y: 0, width: 28, height: 28))
    private var panel: NSPanel?
    func show(at p: CGPoint, progress: Double) {
        let w = panel ?? {
            let w = NSPanel(contentRect: arc.frame, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            w.isOpaque = false; w.backgroundColor = .clear; w.level = .screenSaver; w.ignoresMouseEvents = true; w.contentView = arc
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]; panel = w; return w
        }()
        let top = NSScreen.screens.first?.frame.maxY ?? 0
        w.setFrameOrigin(CGPoint(x: p.x + 14, y: top - p.y - 42))
        arc.progress = progress; arc.needsDisplay = true
        if !w.isVisible { w.orderFrontRegardless() }
    }
    func hide() { if panel?.isVisible == true { panel?.orderOut(nil) } }
}

struct DeskView: View {
    @ObservedObject var model: DeskModel
    /// 100% is the starting speed. The scale is even in steps of "twice as fast", so low settings are easy to fine-tune.
    private func sensitivity(_ name: String, _ value: Binding<Double>) -> some View {
        let log = Binding(get: { log2(value.wrappedValue) }, set: { value.wrappedValue = pow(2, $0) })
        return HStack {
            Text(name).frame(width: 90, alignment: .leading)
            Slider(value: log, in: -2...4)
            Text("\(Int((value.wrappedValue * 100).rounded()))%").monospacedDigit().frame(width: 56, alignment: .trailing)
            Button("Reset") { value.wrappedValue = 1 }.controlSize(.small)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Your hand is the mouse").font(.title2.weight(.semibold))
                Spacer()
                Toggle("On", isOn: $model.enabled).toggleStyle(.switch)
            }
            Text("Slide your hand left and right. Push it toward the screen to go up, pull it back to go down. A quick swipe carries on by itself, and bringing your hand back is ignored. Move slowly to aim. Tap the desk to click.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TimelineView(.animation) { _ in
                let s = model.sample()
                VStack(alignment: .leading, spacing: 6) {
                    let m = model.seen
                    Text(m.text).font(.system(size: 34, weight: .bold)).foregroundStyle(m.fresh ? Color.primary : Color.secondary.opacity(0.5))
                    Text(model.tally).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    Text(s.isInterrupted ? "Paused: another app is using the mic for voice" : !s.isLocked ? "Locking on…" : s.isMoving ? "I see your hand moving" : "Waiting for your hand")
                        .font(.headline).foregroundStyle(s.isInterrupted ? .orange : s.isMoving ? .green : .primary)
                    GeometryReader { g in
                        let w = g.size.width, f = { (v: Double) in w * min(1, max(0, v / 35)) }
                        ZStack(alignment: .leading) {
                            Capsule().fill(.gray.opacity(0.2))
                            Capsule().fill(s.isMoving ? Color.green : Color.accentColor).frame(width: f(s.activity))
                        }
                    }.frame(height: 16)
                }
            }
            sensitivity("Left / right", $model.speedX)
            sensitivity("Up / down", $model.speedY)
            LabeledContent("Steadiness") { Slider(value: $model.steadiness, in: 2...12) }
            Toggle("Pull toward buttons and links", isOn: $model.magnetOn)
            Toggle("Click by resting on a button", isOn: $model.hoverClick)
            Toggle("Push in moves the pointer up", isOn: $model.pushIsUp)
            HStack {
                Circle().fill(model.clicksAllowed ? .green : .orange).frame(width: 10)
                Text(model.clicksAllowed ? "Clicking is on" : "Clicking needs Accessibility permission")
                if !model.clicksAllowed { Button("Allow clicks…") { model.askForClicks() } }
            }
            Text(model.status).font(.caption).foregroundStyle(.secondary)
        }
        .padding(20).frame(width: 460)
    }
}

final class DeskDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate {
    let model = DeskModel(), sonar = SonarEngine()
    var window: NSWindow?, timers: [Timer] = []

    func applicationDidFinishLaunching(_ n: Notification) {
        let host = NSHostingController(rootView: DeskView(model: model))
        let w = NSWindow(contentViewController: host)
        w.title = "EchoPoint"; w.styleMask = [.titled, .closable, .miniaturizable]; w.delegate = self
        w.center(); w.makeKeyAndOrderFront(nil); window = w
        NSApp.activate(ignoringOtherApps: true)
        let model = model
        sonar.onWindow = { model.ingest($0, $1) }
        do {
            try sonar.start()
            model.configure(sonar.config)
            sonar.onRestart = { model.configure($0) }
            model.status = String(format: "Inaudible sonar %.0f–%.1f kHz, %.0f updates/s. No camera.", sonar.config.bandLow / 1000, sonar.config.bandHigh / 1000, sonar.config.frameRate)
        } catch { model.status = "Could not start audio: \(error.localizedDescription)" }
        print(model.status); fflush(stdout)
        model.watchPhysicalMouse()
        if ProcessInfo.processInfo.environment["ECHOPOINT_SURVEY"] != nil { for s in [0.0, 6] { DispatchQueue.main.asyncAfter(deadline: .now() + s) { model.surveyTargets() } } }
        var last = ProcessInfo.processInfo.systemUptime
        let t = Timer(timeInterval: 1.0 / 120, repeats: true) { _ in
            let now = ProcessInfo.processInfo.systemUptime; model.tick(dt: min(0.05, max(0.001, now - last))); last = now
        }
        let h = Timer(timeInterval: 5, repeats: true) { _ in model.housekeeping() }
        for x in [t, h] { RunLoop.main.add(x, forMode: .common); timers.append(x) }
    }
    func windowWillClose(_ n: Notification) { sonar.stop(); NSApp.terminate(nil) }
}

func runDeskApp() -> Never {
    let app = NSApplication.shared, delegate = DeskDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    withExtendedLifetime(delegate) { app.run() }
    exit(0)
}
