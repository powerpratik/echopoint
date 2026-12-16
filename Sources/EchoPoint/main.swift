import AppKit
import SwiftUI
import SonarCore

/// `EchoPoint --replay <mic.f32> <sampleRate>` runs the tracker and lean detector over a raw float32 recording and prints CSV.
func runReplay(path: String, rate: Double) -> Never {
    guard let data = FileManager.default.contents(atPath: path) else { print("cannot read \(path)"); exit(1) }
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    var cfg = SonarConfig(sampleRate: rate)
    if let h = ProcessInfo.processInfo.environment["HOPS"], let v = Int(h) { cfg.hopsPerPeriod = v }
    let tracker = HeadTracker(config: cfg)
    var lean = LeanDetector()
    print("t,lateral,depth,cohL,cohR,leaning,lean,event")
    var start = 0
    while start + cfg.window <= samples.count {
        let s = tracker.process(window: Array(samples[start..<(start + cfg.window)]), startIndex: Int64(start))
        let t = (Double(start) + Double(cfg.window) / 2) / rate
        let l = s.isLocked ? lean.update(depth: s.depth, dt: Double(cfg.hop) / rate) : LeanState.idle
        let ev = l.event == .leanIn ? 1 : (l.event == .sitBack ? -1 : 0)
        print(String(format: "%.4f,%.6f,%.6f,%.3f,%.3f,%d,%.6f,%d", t, s.lateral, s.depth, s.left.coherence, s.right.coherence, l.isLeaning ? 1 : 0, l.lean, ev))
        start += cfg.hop
    }
    exit(0)
}

/// `EchoPoint --desk-replay <mic.f32> <sampleRate>` runs the desk-hand tracker and tap detector and prints CSV.
func runDeskReplay(path: String, rate: Double) -> Never {
    guard let data = FileManager.default.contents(atPath: path) else { print("cannot read \(path)"); exit(1) }
    let samples = data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
    let cfg = SonarConfig(sampleRate: rate)
    let tracker = DeskTracker(config: cfg)
    let env = ProcessInfo.processInfo.environment
    if let v = env["STEADY"].flatMap(Double.init) { tracker.steadiness = v }
    if let v = env["BREAK"].flatMap(Double.init) { tracker.breakaway = v }
    if let v = env["STROKE"].flatMap(Double.init) { tracker.strokeSteadiness = v; tracker.freeSteadiness = v }
    if let v = env["VGAIN"].flatMap(Double.init) { tracker.verticalGain = v }
    var control = StrokeControl()
    if env["OLD"] != nil { tracker.freeMovement = false; control.straighten = true }
    if let v = env["DEAD"].flatMap(Double.init) { tracker.freeDeadZone = v }
    if let v = env["HEAD"].flatMap(Double.init) { tracker.headingTime = v }
    if let v = env["ACROSS"].flatMap(Double.init) { tracker.acrossShare = v }
    if let v = env["RATIO"]?.split(separator: ",").compactMap({ Double($0) }), v.count == 4 { (control.sidewaysFrom, control.sidewaysFull, control.depthFull, control.depthGone) = (v[0], v[1], v[2], v[3]) }
    if let v = env["GATE_NEAR"].flatMap(Double.init) { tracker.gateNear = v }
    if let v = env["GATE_FAR"].flatMap(Double.init) { tracker.gateFar = v }
    var taps = TapDetector(sampleRate: rate)
    print("t,dx,dy,activity,moving,tap,interrupted,poke" + (env["RAW"] != nil ? ",pathL,pathR" : ""))
    var pokes = PokeDetector(frameRate: cfg.frameRate)
    let raw = env["RAW"] != nil
    var seenVerdicts = 0
    var start = 0
    while start + cfg.window <= samples.count {
        let s = tracker.process(window: Array(samples[start..<(start + cfg.window)]), startIndex: Int64(start))
        let tap = taps.process(samples[(start + cfg.window - cfg.hop)..<(start + cfg.window)])
        let o = env["DEPTH"] != nil ? control.process(dx: s.dx, dy: s.dy, dt: 1 / tracker.config.frameRate) : (dx: s.dx, dy: s.dy)
        print(String(format: "%.4f,%.7f,%.7f,%.2f,%d,%d,%d,%d", Double(start + cfg.window) / rate, o.dx, o.dy, s.activity, s.isMoving ? 1 : 0, tap ? 1 : 0, s.isInterrupted ? 1 : 0, pokes.process(s) ? 1 : 0) + (raw ? String(format: ",%.7f,%.7f", s.quickLeft, s.quickRight) : ""))
        if env["POKES"] != nil, pokes.verdicts != seenVerdicts {
            seenVerdicts = pokes.verdicts
            fputs(String(format: "%.2f %@\n", Double(start + cfg.window) / rate, pokes.last.rawValue), stderr)
        }
        start += cfg.hop
    }
    exit(0)
}

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--replay"), args.count > i + 2, let rate = Double(args[i + 2]) { runReplay(path: args[i + 1], rate: rate) }
if let i = args.firstIndex(of: "--desk-replay"), args.count > i + 2, let rate = Double(args[i + 2]) { runDeskReplay(path: args[i + 1], rate: rate) }
runDeskApp()
