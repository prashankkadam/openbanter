import AVFoundation

/// Listens to the microphone, waits for speech, and stops by itself after a pause.
/// Hands back a 16 kHz mono recording of what was said.
final class Recorder {
    enum Event {
        case speechStarted
        case level(Float)
        case finished(URL)
        /// A short pause in the middle of listening: what was said so far, for judging whether the person is done.
        case paused(id: Int, audio: URL)
        case failed(String)
    }

    private let engine = AVAudioEngine()
    private let queue = DispatchQueue(label: "recorder")
    private var converter: AVAudioConverter?
    private let targetFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000, channels: 1, interleaved: false)!

    private var samples: [Float] = []
    private var preRoll: [[Float]] = []
    private var inSpeech = false
    private var loudRun = 0
    private var silence: Double = 0
    private var noiseFloor: Float = 0.004
    private var heard: Double = 0
    private var running = false
    private var peak: Float = 0
    private var sinceReport: Double = 0
    private var buffersSeen = 0

    private var pauseSeconds: Double = 1.5
    /// How long a pause must last before asking whether the person is done. Nil means never ask.
    private var checkAfter: Double?
    private var checkedThisPause = false
    private var pauseID = 0
    private var usesMicrophone = true
    private var onEvent: ((Event) -> Void)?

    static func requestAccess() async -> Bool {
        switch AVCaptureDevice.authorizationStatus(for: .audio) {
        case .authorized: return true
        case .notDetermined: return await AVCaptureDevice.requestAccess(for: .audio)
        default: return false
        }
    }

    /// True while a spoken reply is playing: the microphone hears the reply too, so only something clearly
    /// louder than it, and lasting, counts as the person talking.
    private var overSpeech = false

    func start(pauseSeconds: Double, checkAfter: Double? = nil, overSpeech: Bool = false, onEvent: @escaping (Event) -> Void) {
        reset(pauseSeconds: pauseSeconds, checkAfter: checkAfter, onEvent: onEvent)
        queue.sync { self.overSpeech = overSpeech }
        usesMicrophone = true
        beginMicrophone(onEvent: onEvent)
    }

    private func reset(pauseSeconds: Double, checkAfter: Double?, onEvent: @escaping (Event) -> Void) {
        queue.sync {
            self.pauseSeconds = pauseSeconds
            self.checkAfter = checkAfter
            self.checkedThisPause = false
            self.pauseID = 0
            self.onEvent = onEvent
            self.samples = []
            self.preRoll = []
            self.inSpeech = false
            self.loudRun = 0
            self.silence = 0
            self.heard = 0
            self.running = true
            self.peak = 0
            self.sinceReport = 0
            self.buffersSeen = 0
        }
    }

    /// Feeds sound in directly, with no microphone. Used by the self-check.
    func startWithoutMicrophone(pauseSeconds: Double, checkAfter: Double?, overSpeech: Bool = false, onEvent: @escaping (Event) -> Void) {
        reset(pauseSeconds: pauseSeconds, checkAfter: checkAfter, onEvent: onEvent)
        queue.sync { self.overSpeech = overSpeech }
        usesMicrophone = false
    }

    func feed(_ chunk: [Float]) {
        queue.sync { if running { consume(chunk) } }
    }

    private func beginMicrophone(onEvent: @escaping (Event) -> Void) {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else {
            onEvent(.failed("No microphone found"))
            return
        }
        Log.write("recorder: start, mic format \(format.sampleRate) Hz, \(format.channelCount) ch, pause \(pauseSeconds)s")
        converter = AVAudioConverter(from: format, to: targetFormat)
        input.removeTap(onBus: 0)
        input.installTap(onBus: 0, bufferSize: 4096, format: format) { [weak self] buffer, _ in
            self?.queue.async { self?.process(buffer) }
        }
        do {
            engine.prepare()
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            Log.write("recorder: engine failed to start: \(error)")
            onEvent(.failed("Could not start the microphone: \(error.localizedDescription)"))
        }
    }

    /// Stops listening without producing a recording.
    func cancel() {
        queue.sync { running = false; onEvent = nil }
        teardown()
    }

    /// Ends the current recording right away instead of waiting for a pause.
    func finishNow() {
        queue.async { [weak self] in
            guard let self, self.running, self.inSpeech else { return }
            self.finish()
        }
    }

    /// Ends the recording because the person sounded finished, but only if they have not started talking again
    /// since the pause with this id. Returns whether it ended.
    func finishIfStillPaused(_ id: Int) -> Bool {
        queue.sync {
            guard running, inSpeech, checkedThisPause, pauseID == id else { return false }
            finish()
            return true
        }
    }

    private func teardown() {
        guard usesMicrophone else { return }
        engine.inputNode.removeTap(onBus: 0)
        if engine.isRunning { engine.stop() }
    }

    private func process(_ buffer: AVAudioPCMBuffer) {
        guard running, let converter else { return }
        let ratio = targetFormat.sampleRate / buffer.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
        guard let output = AVAudioPCMBuffer(pcmFormat: targetFormat, frameCapacity: capacity) else { return }
        var supplied = false
        var error: NSError?
        converter.convert(to: output, error: &error) { _, status in
            if supplied {
                status.pointee = .noDataNow
                return nil
            }
            supplied = true
            status.pointee = .haveData
            return buffer
        }
        guard error == nil, output.frameLength > 0, let channel = output.floatChannelData?[0] else {
            if buffersSeen == 0 { Log.write("recorder: could not convert audio: \(String(describing: error)), frames \(output.frameLength)") }
            buffersSeen += 1
            return
        }
        consume(Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength))))
    }

    private func consume(_ chunk: [Float]) {
        let seconds = Double(chunk.count) / targetFormat.sampleRate

        var sum: Float = 0
        for sample in chunk { sum += sample * sample }
        let level = (sum / Float(max(chunk.count, 1))).squareRoot()
        // Speech at normal volume measures 0.03 to 0.1 here; a quiet room about 0.002.
        // Short clicks (keyboard, a breath, a chair) reach 0.006 to 0.012, so the bar sits above them.
        // Over a spoken reply the bar is much higher, and it follows how loudly the reply reaches the microphone.
        let waitingOverSpeech = overSpeech && !inSpeech
        let threshold = waitingOverSpeech ? max(0.05, noiseFloor * 2.5) : max(0.012, noiseFloor * 4)
        let loud = level > threshold

        buffersSeen += 1
        peak = max(peak, level)
        sinceReport += seconds
        if sinceReport >= 1 {
            Log.write(String(format: "recorder: loudest %.4f, needs %.4f, background %.4f, %@", peak, threshold, noiseFloor, inSpeech ? "in speech" : "waiting"))
            sinceReport = 0
            peak = 0
        }
        let callbackForLevel = onEvent
        let shown = min(1, level / 0.1)
        DispatchQueue.main.async { callbackForLevel?(.level(shown)) }

        if !inSpeech {
            if !loud { noiseFloor = noiseFloor * 0.9 + level * 0.1 }
            preRoll.append(chunk)
            if preRoll.count > 6 { preRoll.removeFirst() }
            loudRun = loud ? loudRun + 1 : 0
            if loudRun >= (waitingOverSpeech ? 5 : 3) {
                if overSpeech {
                    // From here on it is an ordinary recording; the reply is about to go quiet.
                    overSpeech = false
                    noiseFloor = 0.004
                }
                inSpeech = true
                loudRun = 0
                silence = 0
                samples = preRoll.flatMap { $0 }
                heard = Double(samples.count) / targetFormat.sampleRate
                preRoll = []
                Log.write("recorder: speech started")
                let callback = onEvent
                DispatchQueue.main.async { callback?(.speechStarted) }
            }
            return
        }

        samples.append(contentsOf: chunk)
        heard += seconds
        // One loud blip does not count as talking again: the pause timer only
        // restarts when the sound lasts (two buffers in a row, about a fifth of a second).
        loudRun = loud ? loudRun + 1 : 0
        if loudRun >= 2 {
            silence = 0
            if checkedThisPause {
                checkedThisPause = false
                pauseID += 1
            }
        } else {
            silence += seconds
        }
        if silence >= pauseSeconds || heard >= 180 {
            finish()
        } else if let checkAfter, !checkedThisPause, silence >= checkAfter {
            checkedThisPause = true
            let id = pauseID
            let soFar = samples
            let callback = onEvent
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-so-far.wav")
            if (try? Recorder.writeWav(soFar, sampleRate: 16000, to: url)) != nil {
                Log.write(String(format: "recorder: short pause after %.1fs heard, asking whether that was all", heard))
                DispatchQueue.main.async { callback?(.paused(id: id, audio: url)) }
            }
        }
    }

    private func finish() {
        Log.write(String(format: "recorder: finished after %.1fs heard", heard))
        running = false
        let callback = onEvent
        onEvent = nil
        // Drop most of the trailing silence; a little is kept so the last word is not clipped.
        let keepTail = Int(0.4 * targetFormat.sampleRate)
        let silentSamples = Int(silence * targetFormat.sampleRate)
        let cut = max(0, silentSamples - keepTail)
        let audio = Array(samples.prefix(max(0, samples.count - cut)))
        samples = []
        DispatchQueue.main.async { [weak self] in
            self?.teardown()
            do {
                let url = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-input.wav")
                try Recorder.writeWav(audio, sampleRate: 16000, to: url)
                callback?(.finished(url))
            } catch {
                callback?(.failed("Could not save the recording: \(error.localizedDescription)"))
            }
        }
    }

    static func writeWav(_ samples: [Float], sampleRate: Int, to url: URL) throws {
        var data = Data()
        let byteCount = samples.count * 2
        func append<T: FixedWidthInteger>(_ value: T) {
            withUnsafeBytes(of: value.littleEndian) { data.append(contentsOf: $0) }
        }
        data.append(contentsOf: Array("RIFF".utf8))
        append(UInt32(36 + byteCount))
        data.append(contentsOf: Array("WAVEfmt ".utf8))
        append(UInt32(16))
        append(UInt16(1))
        append(UInt16(1))
        append(UInt32(sampleRate))
        append(UInt32(sampleRate * 2))
        append(UInt16(2))
        append(UInt16(16))
        data.append(contentsOf: Array("data".utf8))
        append(UInt32(byteCount))
        data.reserveCapacity(44 + byteCount)
        for sample in samples {
            let clamped = max(-1, min(1, sample))
            append(Int16(clamped * 32767))
        }
        try data.write(to: url, options: .atomic)
    }
}
