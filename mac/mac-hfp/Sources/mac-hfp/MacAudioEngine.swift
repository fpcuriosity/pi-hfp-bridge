import AVFoundation
import Darwin

/// Native CoreAudio call audio with echo cancellation.
///
/// Uses AVAudioEngine's voice-processing I/O unit (Apple's AEC + noise suppression,
/// the same path FaceTime uses) so the Mac speaker doesn't echo back into the mic —
/// no headphones needed. Talks raw S16LE / 16 kHz mono PCM over UDP to audiobridge.py
/// on the Pi.
///   Pi -> Mac  :5002  (caller audio -> speaker, and the AEC reference)
///   Mac -> Pi  :5004  (mic, echo-cancelled)
final class MacAudioEngine {
    private let engine = AVAudioEngine()
    private var source: AVAudioSourceNode?
    private let rate: Double = 16000
    private let ring = PCMRing(capacity: 16000)   // ~1s of slack
    private let piHost: String
    private let rxPort: UInt16 = 5002
    private let txPort: UInt16 = 5004

    private var recvFD: Int32 = -1
    private var sendFD: Int32 = -1
    private var recvThread: Thread?
    private var running = false
    private var configObserver: NSObjectProtocol?
    private var restartPending = false

    var muted = false

    init(piHost: String) { self.piHost = piHost }

    // MARK: - lifecycle

    func start() {
        guard !running else { return }
        running = true
        openSockets()
        startReceiver()
        do {
            try configureEngine()
            try engine.start()
            observeConfigChanges()
            NSLog("mac-hfp: audio engine started (AEC, 16 kHz) -> \(piHost)")
        } catch {
            NSLog("mac-hfp: audio engine failed: \(error)")
            stop()
        }
    }

    func stop() {
        guard running else { return }
        running = false
        if let obs = configObserver { NotificationCenter.default.removeObserver(obs); configObserver = nil }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let s = source { engine.detach(s); source = nil }
        if recvFD >= 0 { close(recvFD); recvFD = -1 }
        if sendFD >= 0 { close(sendFD); sendFD = -1 }
        ring.reset()
        NSLog("mac-hfp: audio engine stopped")
    }

    /// Voice processing fires a configuration-change that stops the engine; we must
    /// restart it — but NOT synchronously on the notifying (engine) thread while
    /// AVAudioEngine is tearing itself down (that corrupts the heap). Hop to main,
    /// let the teardown settle, then restart. Debounced.
    private func observeConfigChanges() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: .main) { [weak self] _ in
            guard let self, self.running, !self.restartPending else { return }
            self.restartPending = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak self] in
                guard let self else { return }
                self.restartPending = false
                guard self.running, !self.engine.isRunning else { return }
                try? self.engine.start()
            }
        }
    }

    // MARK: - engine graph

    private func configureEngine() throws {
        let input = engine.inputNode
        // Enable Apple's voice-processing (AEC/NS/AGC).
        try input.setVoiceProcessingEnabled(true)

        // The main mixer defaults to 44.1 kHz, but the voice-processing output runs
        // at the hardware rate (48 kHz). That mismatch fails engine init (-10875)
        // the moment a node feeds the mixer, so pin mixer->output to the HW format.
        let hwFmt = engine.outputNode.inputFormat(forBus: 0)
        engine.connect(engine.mainMixerNode, to: engine.outputNode, format: hwFmt)

        // The VPIO unit only actually RUNS its I/O if the input node is wired into
        // the live graph (not just tapped). Route the mic through a silent mixer so
        // the input side is pulled, without monitoring it locally.
        let inFmt = input.outputFormat(forBus: 0)
        guard inFmt.channelCount > 0 else { throw NSError(domain: "mac-hfp", code: 1) }
        let silent = AVAudioMixerNode()
        engine.attach(silent)
        silent.outputVolume = 0
        engine.connect(input, to: silent, format: inFmt)
        engine.connect(silent, to: engine.mainMixerNode, format: silent.outputFormat(forBus: 0))

        // Float32 through the engine graph; Int16 only on the UDP wire.
        let floatFmt = AVAudioFormat(standardFormatWithSampleRate: rate, channels: 1)!
        let wireFmt = AVAudioFormat(commonFormat: .pcmFormatInt16,
                                    sampleRate: rate, channels: 1, interleaved: true)!

        // Playback: pull decoded PCM from the jitter ring. This is what the AEC
        // uses as its echo reference, so it must go through the engine output.
        let src = AVAudioSourceNode(format: floatFmt) { [ring] _, _, frameCount, ablPtr -> OSStatus in
            let abl = UnsafeMutableAudioBufferListPointer(ablPtr)
            guard let mData = abl[0].mData else { return noErr }
            let out = mData.assumingMemoryBound(to: Float.self)
            let n = Int(frameCount)
            var tmp = [Int16](repeating: 0, count: n)
            tmp.withUnsafeMutableBufferPointer { ring.read(into: $0.baseAddress!, count: n) }
            for i in 0..<n { out[i] = Float(tmp[i]) / 32768.0 }
            return noErr
        }
        source = src
        engine.attach(src)
        engine.connect(src, to: engine.mainMixerNode, format: floatFmt)

        // Capture: echo-cancelled mic -> convert to 16 kHz Int16 -> UDP to the Pi.
        // VPIO input is multi-channel (mic on ch0); downmixing an undefined layout
        // yields silence, so map straight from channel 0.
        let converter = AVAudioConverter(from: inFmt, to: wireFmt)
        converter?.channelMap = [0]
        input.installTap(onBus: 0, bufferSize: 1024, format: inFmt) { [weak self] buffer, _ in
            self?.sendMic(buffer, converter: converter, outFormat: wireFmt, inRate: inFmt.sampleRate)
        }
        engine.prepare()
    }

    private func sendMic(_ buffer: AVAudioPCMBuffer, converter: AVAudioConverter?,
                         outFormat: AVAudioFormat, inRate: Double) {
        guard !muted, sendFD >= 0, let converter else { return }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * rate / inRate) + 32
        guard let out = AVAudioPCMBuffer(pcmFormat: outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true; status.pointee = .haveData; return buffer
        }
        guard err == nil, out.frameLength > 0, let ch = out.int16ChannelData else { return }
        let byteCount = Int(out.frameLength) * MemoryLayout<Int16>.size
        withPiPeer { addr, len in
            _ = ch[0].withMemoryRebound(to: UInt8.self, capacity: byteCount) { p in
                sendto(sendFD, p, byteCount, 0, addr, len)
            }
        }
    }

    // MARK: - UDP

    private func openSockets() {
        sendFD = socket(AF_INET, SOCK_DGRAM, 0)
        recvFD = socket(AF_INET, SOCK_DGRAM, 0)
        var reuse: Int32 = 1
        setsockopt(recvFD, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = INADDR_ANY
        addr.sin_port = rxPort.bigEndian
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = bind(recvFD, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    /// Call `body` with a pointer to the Pi's sockaddr for sendto.
    private func withPiPeer(_ body: (UnsafePointer<sockaddr>, socklen_t) -> Void) {
        var addr = sockaddr_in()
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = txPort.bigEndian
        inet_pton(AF_INET, piHost, &addr.sin_addr)
        withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                body($0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
    }

    private func startReceiver() {
        let fd = recvFD
        let t = Thread { [ring] in
            var buf = [UInt8](repeating: 0, count: 4096)
            while true {
                let n = recv(fd, &buf, buf.count, 0)
                if n <= 0 { break }
                let sampleCount = n / MemoryLayout<Int16>.size
                buf.withUnsafeBytes { raw in
                    let p = raw.baseAddress!.assumingMemoryBound(to: Int16.self)
                    ring.write(p, count: sampleCount)
                }
            }
        }
        t.stackSize = 256 * 1024
        recvThread = t
        t.start()
    }
}

/// Thread-safe fixed-size circular buffer of Int16 PCM samples. Overwrites the
/// oldest samples on overflow (caps latency); yields silence on underrun.
final class PCMRing {
    private var storage: [Int16]
    private var head = 0
    private var count = 0
    private let capacity: Int
    private let lock = NSLock()

    init(capacity: Int) {
        self.capacity = capacity
        storage = [Int16](repeating: 0, count: capacity)
    }

    func write(_ src: UnsafePointer<Int16>, count n: Int) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<n {
            let tail = (head + count) % capacity
            storage[tail] = src[i]
            if count < capacity { count += 1 } else { head = (head + 1) % capacity }
        }
    }

    func read(into dst: UnsafeMutablePointer<Int16>, count n: Int) {
        lock.lock(); defer { lock.unlock() }
        for i in 0..<n {
            if count > 0 {
                dst[i] = storage[head]
                head = (head + 1) % capacity
                count -= 1
            } else {
                dst[i] = 0
            }
        }
    }

    func reset() {
        lock.lock(); defer { lock.unlock() }
        head = 0; count = 0
    }
}
