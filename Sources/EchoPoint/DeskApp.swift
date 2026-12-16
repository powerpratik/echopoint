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
    /// EchoPoint's own clicks can't switch it off: you would have no hand pointer left to switch it back on.
    @Published var enabled = true {
        didSet { if !enabled, ProcessInfo.processInfo.systemUptime - lastClick < 0.5 { DispatchQueue.main.async { self.enabled = true } } }
    }
    /// Pointer travel per hand movement, set separately for each direction.
    static let startingSpeed = 4.0
    @Published var speedX = DeskModel.savedSpeed("freeSpeedX") { didSet { UserDefaults.standard.set(speedX, forKey: "freeSpeedX") } }
    @Published var speedY = DeskModel.savedSpeed("freeSpeedY") { didSet { UserDefaults.standard.set(speedY, forKey: "freeSpeedY") } }
    private static func savedSpeed(_ key: String) -> Double {
        UserDefaults.standard.object(forKey: key) as? Double ?? startingSpeed
    }
    @Published var steadiness = UserDefaults.standard.object(forKey: "steadiness") as? Double ?? 7.0 { didSet { UserDefaults.standard.set(steadiness, forKey: "steadiness"); let v = steadiness; lock.withLock { wantedSteadiness = v } } }
    @Published var clicksAllowed = AXIsProcessTrusted()
    /// Every angle passes alike. Off brings back the older mode that straightens strokes.
    @Published var freeMove = UserDefaults.standard.object(forKey: "freeMove") as? Bool ?? true {
        didSet { UserDefaults.standard.set(freeMove, forKey: "freeMove"); let v = freeMove; lock.withLock { wantsFree = v }; stroke = StrokeControl() }
    }
    private var wantsFree = true
    /// What the stick view draws: pointer direction and speed (-1…1), and how fast each echo path is changing, m/s.
    private(set) var stick = CGPoint.zero
    var echoes: (left: Double, right: Double) { let s = sample(), k = 375.0; return (s.pathLeft * k, s.pathRight * k) }

    /// Pushing toward the screen moves the pointer up, like a mouse.
    @Published var pushIsUp = UserDefaults.standard.object(forKey: "pushIsUp") as? Bool ?? true { didSet { UserDefaults.standard.set(pushIsUp, forKey: "pushIsUp") } }

    @Published var magnetOn = UserDefaults.standard.object(forKey: "magnetOn") as? Bool ?? true { didSet { UserDefaults.standard.set(magnetOn, forKey: "magnetOn") } }

    /// Rest on a button for a moment to click it. Off until the user turns it on: it clicks by itself.
    @Published var hoverClick = UserDefaults.standard.bool(forKey: "hoverClick") { didSet { UserDefaults.standard.set(hoverClick, forKey: "hoverClick"); restClick.cancel(); ring.hide() } }
    /// Jab toward the screen and back to click. Experimental: in the first real session it recognized no jabs.
    @Published var pokeClick = UserDefaults.standard.bool(forKey: "pokeClick") { didSet { UserDefaults.standard.set(pokeClick, forKey: "pokeClick") } }
    private(set) var pokes = 0
    private var pokeHint = (text: "", at: -10.0)
    private var restClick = RestClick()
    /// Clicking on knocks. Off by default: any knock-like sound would click whatever the pointer is on.
    @Published var tapClick = UserDefaults.standard.bool(forKey: "tapClick") { didSet { UserDefaults.standard.set(tapClick, forKey: "tapClick") } }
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
    private var poker: PokeDetector?
    private var wantedSteadiness = 5.0
    private var pending = (x: 0.0, y: 0.0, taps: 0, pokes: 0, hint: PokeDetector.Verdict.none)
    private var latest = DeskSample()
    private var peak = 0.0
    private var interruptedFrames = 0
    private(set) var trail: [(CGPoint, Double)] = []

    // Main thread
    private var smoother = OneEuroPoint(minCutoff: 3, beta: 0.004)
    private var raw = CGPoint.zero, out = CGPoint.zero, carry = CGPoint.zero
    private var lastPhysical = -10.0, lastDrive = -10.0, lastClick = -10.0, clickCount = 1
    private var positions: [(Double, CGPoint)] = []
    var clicks = 0, taps5 = 0, movedPx = 0.0, movingTicks = 0, ticks = 0
    private var activities: [Double] = []
    private var monitors: [Any] = []

    init() { wantedSteadiness = steadiness; wantsFree = freeMove }

    // MARK: sonar thread
    func configure(_ cfg: SonarConfig) { lock.withLock { tracker = DeskTracker(config: cfg); taps = TapDetector(sampleRate: cfg.sampleRate); poker = PokeDetector(frameRate: cfg.frameRate) } }
    func ingest(_ window: [Float], _ start: Int64) {
        lock.withLock {
            guard let tracker else { return }
            tracker.steadiness = wantedSteadiness
            tracker.freeMovement = wantsFree
            let s = tracker.process(window: window, startIndex: start)
            let tap = taps?.process(window.suffix(tracker.config.hop)) ?? false
            latest = s; peak = max(peak, s.activity)
            pending.x += s.dx; pending.y += s.dy
            if s.isInterrupted { interruptedFrames += 1 }
            if tap, !s.isInterrupted { pending.taps += 1 }
            let before = poker?.verdicts
            if poker?.process(s) == true { pending.pokes += 1 }
            if let p = poker, p.verdicts != before { pending.hint = p.last }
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
        let (p, s) = lock.withLock { () -> ((x: Double, y: Double, taps: Int, pokes: Int, hint: PokeDetector.Verdict), DeskSample) in
            defer { pending = (0, 0, 0, 0, .none) }; return (pending, latest)
        }
        ticks += 1; if s.isMoving { movingTicks += 1 }
        activities.append(s.activity)
        let typing = CGEventSource.secondsSinceLastEventType(.combinedSessionState, eventType: .keyDown) < 0.7
        let physical = now - lastPhysical < 0.5
        taps5 += p.taps
        guard enabled, !physical, !typing else { positions.removeAll(); magnet = TargetMagnet(); rest = RestSpot(); stroke = StrokeControl(); cancelHover(); stick = .zero; trim(now); return }

        pokes += p.pokes
        if p.hint != .none { pokeHint = (Self.hint(p.hint), now) }
        // Meters of hand motion → pixels, with mild acceleration: slow is precise, fast crosses the screen.
        let before = stroke.swipes
        stroke.straighten = !freeMove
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
        let f = smoother.filter(x: raw.x, y: raw.y, dt: dt), next = CGPoint(x: f.x, y: f.y)
        var step = CGPoint(x: next.x - out.x, y: next.y - out.y)
        out = next
        let pace = hypot(step.x, step.y) / max(dt, 0.001), reach = pace / (pace + 500)   // soft limit, so slow moves still show
        stick = pace > 1 ? CGPoint(x: step.x / dt / pace * reach, y: step.y / dt / pace * reach) : .zero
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
        if tapClick, p.taps > 0, now - lastDrive < 4 { click(now); restClick.clicked() }
        if pokeClick, p.pokes > 0 { click(now); stroke = StrokeControl(); restClick.clicked() }
        hover(now)
        trim(now)
    }

    private static func hint(_ v: PokeDetector.Verdict) -> String {
        switch v {
        case .poke: "Poke!"
        case .tooSlow: "Almost a poke: make it quicker"
        case .notStillBefore: "Almost a poke: hold still first"
        case .notStillAfter: "Almost a poke: stop afterwards"
        case .sideways: "Almost a poke: go straight toward the screen"
        case .tooFaint: "Almost a poke: jab a little harder or closer"
        case .none: ""
        }
    }
    var pokeLine: (text: String, fresh: Bool) {
        let fresh = ProcessInfo.processInfo.systemUptime - pokeHint.at < 2
        return ("Pokes: \(pokes)" + (fresh ? "   " + pokeHint.text : ""), fresh)
    }

    private func cancelHover() { restClick.cancel(); ring.hide() }

    /// Counts down only while your hand is resting. Moving off, or touching the real mouse, cancels.
    private func hover(_ now: Double) {
        guard hoverClick, magnetOn, clicksAllowed, let c = CGEvent(source: nil)?.location else { return cancelHover() }
        let hit = restClick.update(target: magnet.held, pointer: c, moving: stroke.motion != .none, now: now)
        if let p = restClick.progress { ring.show(at: c, progress: p) } else { ring.hide() }
        if hit { click(now) }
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
        positions.removeAll { now - $0.0 > 1.2 }; trail.removeAll { now - $0.1 > 1.5 }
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
        // Click where the pointer last rested: reaching down to tap, or poking, nudges it off the spot.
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
        print(String(format: "locked=%@ on=%@ activity50/95/max=%.1f/%.1f/%.1f moving=%.0f%% moved=%.0fpx taps=%d pokes=%d clicks=%d seen=%@ held=%.0f%% targets=%d lookups=%d/%.0fms interrupted=%d hover=%@ free=%@ steadiness=%.1f speedX=%.2f speedY=%.2f clicksAllowed=%@",
                     sample().isLocked ? "yes" : "no", enabled ? "yes" : "no", q(0.5), q(0.95), pk, 100 * Double(movingTicks) / Double(max(1, ticks)),
                     movedPx, taps5, pokes, clicks, tally.replacingOccurrences(of: "  ·  ", with: "/").replacingOccurrences(of: " ", with: ""), 100 * Double(pullTicks) / Double(max(1, ticks)), finder.stats.count, finder.stats.lookups, finder.stats.ms, cut, hoverClick ? "yes" : "no", freeMove ? "yes" : "no", steadiness, speedX, speedY, clicksAllowed ? "yes" : "no"))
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

/// Shows the hand as a game-controller stick, next to the two echo speeds it is worked out from.
struct StickView: View {
    let stick: CGPoint, left: Double, right: Double
    var body: some View {
        HStack(spacing: 18) {
            Canvas { g, size in
                let r = min(size.width, size.height) / 2 - 3, c = CGPoint(x: size.width / 2, y: size.height / 2)
                let ring = Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r))
                g.fill(ring, with: .color(.gray.opacity(0.12))); g.stroke(ring, with: .color(.gray.opacity(0.5)), lineWidth: 1.5)
                let p = CGPoint(x: c.x + stick.x * r, y: c.y + stick.y * r)
                var line = Path(); line.move(to: c); line.addLine(to: p)
                g.stroke(line, with: .color(.accentColor), style: StrokeStyle(lineWidth: 5, lineCap: .round))
                g.fill(Path(ellipseIn: CGRect(x: p.x - 9, y: p.y - 9, width: 18, height: 18)), with: .color(.accentColor))
            }.frame(width: 110, height: 110)
            VStack(alignment: .leading, spacing: 8) {
                Text("What the mic measures").font(.caption).foregroundStyle(.secondary)
                echo("Left echo", left); echo("Right echo", right)
                Text("Left bar: path getting shorter. Right bar: longer.").font(.caption2).foregroundStyle(.secondary)
            }
        }
    }
    private func echo(_ name: String, _ v: Double) -> some View {
        HStack {
            Text(name).font(.caption).frame(width: 64, alignment: .leading)
            Canvas { g, size in
                let mid = size.width / 2, w = min(1, abs(v) / 0.5) * mid
                g.fill(Path(CGRect(x: 0, y: size.height / 2 - 1, width: size.width, height: 2)), with: .color(.gray.opacity(0.3)))
                g.fill(Path(CGRect(x: v < 0 ? mid - w : mid, y: 1, width: w, height: size.height - 2)), with: .color(v < 0 ? .orange : .teal))
                g.fill(Path(CGRect(x: mid - 1, y: 0, width: 2, height: size.height)), with: .color(.gray))
            }.frame(height: 12)
        }
    }
}

struct DeskView: View {
    @ObservedObject var model: DeskModel
    /// 100% is the starting speed. The scale is even in steps of "twice as fast", so low settings are easy to fine-tune.
    private func sensitivity(_ name: String, _ value: Binding<Double>) -> some View {
        let log = Binding(get: { log2(value.wrappedValue / DeskModel.startingSpeed) }, set: { value.wrappedValue = DeskModel.startingSpeed * pow(2, $0) })
        return HStack {
            Text(name).frame(width: 90, alignment: .leading)
            Slider(value: log, in: -3...2)
            Text("\(Int((value.wrappedValue / DeskModel.startingSpeed * 100).rounded()))%").monospacedDigit().frame(width: 56, alignment: .trailing)
            Button("Reset") { value.wrappedValue = DeskModel.startingSpeed }.controlSize(.small)
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("Your hand is the mouse").font(.title2.weight(.semibold))
                Spacer()
                Toggle("On", isOn: $model.enabled).toggleStyle(.switch)
            }
            Text("Move your hand freely: the pointer follows its direction, like a controller stick. Left and right are sideways. Push toward the screen or pull back for up and down. To click, turn on “Click by resting on a button” and hold still on it until the ring fills.")
                .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            TimelineView(.animation) { _ in
                let s = model.sample()
                VStack(alignment: .leading, spacing: 6) {
                    let m = model.seen, e = model.echoes
                    StickView(stick: model.stick, left: e.left, right: e.right)
                    Text(m.text).font(.system(size: 22, weight: .bold)).foregroundStyle(m.fresh ? Color.primary : Color.secondary.opacity(0.5))
                    Text(model.tally).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    let k = model.pokeLine
                    if model.pokeClick { Text(k.text).font(.headline.monospacedDigit()).foregroundStyle(k.fresh ? Color.accentColor : Color.secondary) }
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
            Toggle("Move freely in any direction", isOn: $model.freeMove)
            Toggle("Pull toward buttons and links", isOn: $model.magnetOn)
            Toggle("Click by resting on a button", isOn: $model.hoverClick).disabled(!model.magnetOn)
            Toggle("Click by tapping the desk (less reliable)", isOn: $model.tapClick)
            Toggle("Click by poking (experimental)", isOn: $model.pokeClick)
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
