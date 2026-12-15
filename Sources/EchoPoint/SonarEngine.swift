import AVFoundation
import CoreAudio
import os
import SonarCore

/// Single-producer/single-consumer sample ring addressed by absolute sample index.
final class SampleRing: @unchecked Sendable {
    let capacity: Int
    private var buffer: [Float]
    private var written: Int64 = 0
    private let lock = OSAllocatedUnfairLock()

    init(capacity: Int) {
        self.capacity = capacity
        buffer = [Float](repeating: 0, count: capacity)
    }

    func append(_ samples: UnsafePointer<Float>, count: Int) {
        lock.withLock {
            var w = Int(written % Int64(capacity))
            for i in 0..<count {
                buffer[w] = samples[i]
                w += 1
                if w == capacity { w = 0 }
            }
            written += Int64(count)
        }
    }

    var totalWritten: Int64 { lock.withLock { written } }

    /// Copies `count` samples starting at absolute index `start`, or nil if they were overwritten.
    func copy(from start: Int64, count: Int) -> [Float]? {
        lock.withLock {
            guard start >= written - Int64(capacity), start + Int64(count) <= written else { return nil }
            var out = [Float](repeating: 0, count: count)
            var r = Int(start % Int64(capacity))
            for i in 0..<count {
                out[i] = buffer[r]
                r += 1
                if r == capacity { r = 0 }
            }
            return out
        }
    }
}

/// Plays the inaudible probe on both speakers, records the mic, and hands analysis windows to a worker thread.
final class SonarEngine: @unchecked Sendable {
    // The mic is read straight from Core Audio: one AVAudioEngine shares a single device between mic and speakers, so
    // pinning one breaks the other. Both built-in devices run on the same clock, so the echo phase stays stable.
    private var micDevice: AudioDeviceID?
    private var micProc: AudioDeviceIOProcID?
    private var player = AVAudioEngine()
    private var ring = SampleRing(capacity: 1 << 21)
    private var wake = DispatchSemaphore(value: 0)
    private var running = false
    private var generation = 0
    private var lastRestart = Date.distantPast
    private var observer: NSObjectProtocol?
    /// Main thread: the audio was rebuilt (device change or silent mic); trackers must start over.
    var onRestart: ((SonarConfig) -> Void)?
    private(set) var config = SonarConfig(sampleRate: 48_000)
    /// Worker thread: each analysis window, its absolute start index, every hop.
    var onWindow: (([Float], Int64) -> Void)?

    /// The iMac's own mic or speakers, never a nearby iPhone, laptop or headset that macOS may switch to.
    private static func builtIn(scope: AudioObjectPropertyScope) -> AudioDeviceID? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDevices, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return nil }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return nil }
        return ids.first { id in
            var t = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyTransportType, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            var transport: UInt32 = 0, n = UInt32(MemoryLayout<UInt32>.size), streams: UInt32 = 0
            guard AudioObjectGetPropertyData(id, &t, 0, nil, &n, &transport) == noErr, transport == kAudioDeviceTransportTypeBuiltIn else { return false }
            var st = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyStreams, mScope: scope, mElement: kAudioObjectPropertyElementMain)
            return AudioObjectGetPropertyDataSize(id, &st, 0, nil, &streams) == noErr && streams > 0
        }
    }

    private static func sampleRate(_ id: AudioDeviceID) -> Double? {
        var a = AudioObjectPropertyAddress(mSelector: kAudioDevicePropertyNominalSampleRate, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var rate = 0.0, n = UInt32(MemoryLayout<Double>.size)
        return AudioObjectGetPropertyData(id, &a, 0, nil, &n, &rate) == noErr && rate > 0 ? rate : nil
    }

    private static func pin(_ unit: AudioUnit?, to device: AudioDeviceID?) {
        guard let unit, var id = device else { return }
        let err = AudioUnitSetProperty(unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &id, UInt32(MemoryLayout<AudioDeviceID>.size))
        if err != noErr { print("could not pin audio device \(id): \(err)") }
    }

    /// Main thread. Rebuilds everything; at most once every 3 s.
    private func restart(_ why: String) {
        guard running, Date().timeIntervalSince(lastRestart) > 3 else { return }
        lastRestart = Date()
        print("audio restart: \(why)"); fflush(stdout)
        stop()
        player = AVAudioEngine(); ring = SampleRing(capacity: 1 << 21); wake = DispatchSemaphore(value: 0)
        do { try start(); onRestart?(config) } catch {
            print("audio restart failed: \(error.localizedDescription)"); fflush(stdout)
            running = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 4) { [weak self] in self?.restart("retry") }
        }
    }

    func start() throws {
        guard let mic = Self.builtIn(scope: kAudioObjectPropertyScopeInput), let micRate = Self.sampleRate(mic) else {
            throw NSError(domain: "EchoPoint", code: 1, userInfo: [NSLocalizedDescriptionKey: "the iMac microphone is not available"])
        }
        Self.pin(player.outputNode.audioUnit, to: Self.builtIn(scope: kAudioObjectPropertyScopeOutput))
        config = SonarConfig(sampleRate: micRate)
        let probe = ProbeSignal(config: config)
        let outRate = player.outputNode.outputFormat(forBus: 0).sampleRate
        let rate: Double
        let waves: [[Float]]
        if let l = probe.waveform(channel: 0, outputRate: outRate), let r = probe.waveform(channel: 1, outputRate: outRate) {
            rate = outRate; waves = [l, r]
        } else {
            rate = config.sampleRate
            waves = [probe.waveform(channel: 0, outputRate: rate)!, probe.waveform(channel: 1, outputRate: rate)!]
        }
        let period = waves[0].count
        let fadeStep = Float(1.0 / (0.3 * rate))
        var position = 0
        var fade: Float = 0
        let format = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 2)!
        let source = AVAudioSourceNode(format: format) { _, _, frames, abl in
            let buffers = UnsafeMutableAudioBufferListPointer(abl)
            let left = buffers[0].mData!.assumingMemoryBound(to: Float.self)
            let right = buffers[1].mData!.assumingMemoryBound(to: Float.self)
            for i in 0..<Int(frames) {
                let p = (position + i) % period
                fade = min(1, fade + fadeStep)
                left[i] = waves[0][p] * fade
                right[i] = waves[1][p] * fade
            }
            position = (position + Int(frames)) % period
            return noErr
        }
        player.attach(source)
        player.connect(source, to: player.mainMixerNode, format: format)
        let ring = self.ring, wake = self.wake
        var proc: AudioDeviceIOProcID?
        var err = AudioDeviceCreateIOProcIDWithBlock(&proc, mic, nil) { _, input, _, _, _ in
            let buffer = input.pointee.mBuffers
            guard let data = buffer.mData, buffer.mNumberChannels == 1 else { return }
            ring.append(data.assumingMemoryBound(to: Float.self), count: Int(buffer.mDataByteSize) / MemoryLayout<Float>.size)
            wake.signal()
        }
        if err == noErr { err = AudioDeviceStart(mic, proc) }
        guard err == noErr else { throw NSError(domain: NSOSStatusErrorDomain, code: Int(err)) }
        micDevice = mic
        micProc = proc
        try player.start()
        running = true
        generation += 1
        let mine = generation
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: nil, queue: .main) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { if let self, self.generation == mine, !self.player.isRunning { self.restart("device change") } }
        }
        let worker = Thread { [weak self] in self?.processLoop(mine) }
        worker.qualityOfService = .userInteractive
        worker.name = "EchoPoint.sonar"
        worker.start()
    }

    func stop() {
        running = false
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        if let d = micDevice, let p = micProc { AudioDeviceStop(d, p); AudioDeviceDestroyIOProcID(d, p) }
        micDevice = nil; micProc = nil
        player.stop()
    }

    private func processLoop(_ mine: Int) {
        let cfg = config, ring = self.ring, wake = self.wake
        var silent = 0.0
        var next: Int64 = 0
        // Optional local recording of the mic (raw float32) for replaying a live session with `--replay`.
        var recorder: FileHandle?
        if let path = ProcessInfo.processInfo.environment["ECHOPOINT_RECORD"],
           FileManager.default.createFile(atPath: mine == 1 ? path : path + ".\(mine)", contents: nil) {
            recorder = FileHandle(forWritingAtPath: mine == 1 ? path : path + ".\(mine)")
        }
        defer { try? recorder?.close() }
        while running && generation == mine {
            if wake.wait(timeout: .now() + 0.5) == .timedOut {
                silent += 0.5
                if silent > 2 { silent = 0; DispatchQueue.main.async { [weak self] in if self?.generation == mine { self?.restart("no mic data") } } }
            }
            while running && generation == mine {
                let available = ring.totalWritten
                if available - next > Int64(ring.capacity / 2) { next = available - Int64(cfg.window) }
                guard available - next >= Int64(cfg.window), let window = ring.copy(from: next, count: cfg.window) else { break }
                if let recorder { window.prefix(cfg.hop).withUnsafeBufferPointer { recorder.write(Data(buffer: $0)) } }
                silent = window.contains { $0 != 0 } ? 0 : silent + Double(cfg.hop) / cfg.sampleRate
                if silent > 1 { silent = 0; DispatchQueue.main.async { [weak self] in if self?.generation == mine { self?.restart("mic went silent") } } }
                onWindow?(window, next)
                next += Int64(cfg.hop)
            }
        }
    }
}
