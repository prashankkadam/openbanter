import AVFoundation

/// Turns a recording into text with the local whisper program.
enum Transcriber {
    /// The copy carried inside the app; when run straight from a development build, one installed on the Mac.
    static var program: String? {
        let inside = Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/whisper-cli").path
        if FileManager.default.isExecutableFile(atPath: inside) { return inside }
        return Tools.find("whisper-cli")
    }

    static func transcribe(_ wav: URL, settings: VoiceSettings) async throws -> String {
        guard let whisper = program else {
            throw VoiceError.message("The speech-to-text program is missing from this copy of the app")
        }
        guard FileManager.default.fileExists(atPath: settings.whisperModelPath) else {
            throw VoiceError.message("The speech model file is missing")
        }
        let result = try await Tools.run(whisper, [
            "-m", settings.whisperModelPath, "-f", wav.path, "-l", settings.language, "-np", "-nt",
        ])
        guard result.status == 0 else {
            throw VoiceError.message(result.errorOutput.split(separator: "\n").last.map(String.init) ?? "Transcription failed")
        }
        return result.output
            .replacingOccurrences(of: "\\[.*?\\]", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\(.*?\\)", with: "", options: .regularExpression)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

enum VoiceError: LocalizedError {
    case message(String)
    var errorDescription: String? {
        if case .message(let text) = self { return text }
        return nil
    }
}

/// The small local model used to tidy what was said.
enum LocalModel {
    static let cleanupPrompt = """
    You clean up a raw speech-to-text transcription into a clear, well-punctuated message for a coding assistant.
    - Fix punctuation, capitalization and grammar. Remove filler words (um, uh, you know).
    - Keep the meaning and every technical term. Fix speech mix-ups of software words (Jason -> JSON, bullion -> boolean, get -> Git, cash -> cache, doc -> Docker).
    - Do not answer the message and do not add anything. Output only the cleaned text.
    """

    static func complete(system: String, user: String, settings: VoiceSettings, timeout: TimeInterval = 30, maxTokens: Int = 1024) async -> String? {
        guard let url = URL(string: settings.llmEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = timeout
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        var body: [String: Any] = [
            "model": settings.llmModel,
            "max_tokens": maxTokens,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ]
        // One-word judgments should come out the same every time.
        if maxTokens < 100 { body["temperature"] = 0 }
        request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choices = json["choices"] as? [[String: Any]],
              let message = choices.first?["message"] as? [String: Any],
              let text = (message["content"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else { return nil }
        return text
    }

    static let finishedPrompt = """
    You judge whether a spoken message is a complete sentence or was cut off in the middle.
    A message is CUTOFF when its last words need something after them to make sense.
    Reply with exactly one word: COMPLETE or CUTOFF.
    
    Examples:
    "Can you open the config file and check the retry flag?" -> COMPLETE
    "Run the tests." -> COMPLETE
    "Why is the build failing" -> COMPLETE
    "I think the bug is in the parser" -> COMPLETE
    "Show me what changed" -> COMPLETE
    "Can you look at the function that handles" -> CUTOFF
    "I was thinking that maybe we could change the way the" -> CUTOFF
    "So first open the file and then" -> CUTOFF
    "What I want is" -> CUTOFF
    "Write a script that takes" -> CUTOFF
    "The reason it breaks is that it" -> CUTOFF
    """

    private static let trailingWords: Set<String> = ["and", "or", "but", "so", "because", "then", "to", "the", "a", "an", "of", "in", "on", "for", "with",
                                                     "that", "which", "is", "are", "was", "if", "when", "like", "um", "uh", "er", "hmm", "also", "plus", "my", "this"]

    /// Whether the words heard so far sound like a whole thought. Nil means it could not be judged
    /// (no helper model), and the caller should keep waiting for the normal pause.
    static func soundsFinished(_ heard: String, settings: VoiceSettings) async -> Bool? {
        let text = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        let words = text.lowercased().replacingOccurrences(of: "[^a-z0-9' ]", with: " ", options: .regularExpression).split(separator: " ")
        // Obvious cases need no model: too little said, or a sentence left hanging.
        guard words.count >= 2, let last = words.last else { return false }
        if trailingWords.contains(String(last)) || text.hasSuffix(",") || text.hasSuffix("...") || text.hasSuffix("…") { return false }
        // A question the speech-to-text heard as a question is a whole thought.
        if text.hasSuffix("?") { return true }
        // The helper leans towards "cut off" when unsure: a wrong "cut off" only means waiting out the normal pause,
        // while a wrong "complete" would interrupt the person.
        let quoted = text.replacingOccurrences(of: "\"", with: "'")
        guard let answer = await complete(system: finishedPrompt, user: "\"\(quoted)\" ->", settings: settings, timeout: 6, maxTokens: 5) else { return nil }
        return answer.uppercased().hasPrefix("COMPLETE")
    }

    /// Tidies a transcript. Falls back to the raw words if the model is down or starts answering.
    static func cleanUp(_ raw: String, settings: VoiceSettings) async -> String {
        guard let cleaned = await complete(
            system: cleanupPrompt,
            user: "Clean up this speech-to-text transcription:\n\n\(raw)",
            settings: settings
        ) else { return raw }
        return cleaned.count > Int(Double(raw.count) * 1.5) + 40 ? raw : cleaned
    }

    /// What to say out loud for a reply: the reply as written, minus formatting marks.
    /// Blocks of code are not read out; a short line says they are on screen.
    static func spokenVersion(of reply: String) -> String {
        let withoutCode = reply.replacingOccurrences(of: "```[\\s\\S]*?(```|$)", with: "\nThe code is on screen.\n", options: .regularExpression)
        let text = plain(withoutCode)
        return text.isEmpty ? "Done. The details are on screen." : text
    }

    /// Whether the helper model is there to be used.
    static func isReady(settings: VoiceSettings) async -> Bool {
        guard let url = URL(string: settings.llmEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/models") else {
            return false
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 3
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = json["data"] as? [[String: Any]]
        else { return false }
        let wanted = settings.llmModel
        return list.contains { entry in
            let id = entry["id"] as? String ?? ""
            return id == wanted || id.hasPrefix(wanted + ":")
        }
    }

    static func plain(_ markdown: String) -> String {
        markdown
            .replacingOccurrences(of: "`([^`]*)`", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "\\[([^\\]]+)\\]\\([^)]*\\)", with: "$1", options: .regularExpression)
            .replacingOccurrences(of: "(?m)^\\s*[-*#>]+\\s*", with: "", options: .regularExpression)
            .replacingOccurrences(of: "[*_~|]", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// Speaks text. Uses the natural voice service when one is running on this Mac,
/// and the Mac's own voice otherwise, so speaking works with nothing installed.
final class Speaker: NSObject, AVAudioPlayerDelegate, AVSpeechSynthesizerDelegate {
    private var player: AVAudioPlayer?
    private var finish: (() -> Void)?
    private var task: Task<Void, Never>?
    private lazy var system: AVSpeechSynthesizer = {
        let synthesizer = AVSpeechSynthesizer()
        synthesizer.delegate = self
        return synthesizer
    }()
    private var usingSystem = false

    private var pieces: [String] = []
    private var settings = VoiceSettings()
    /// The sound for the next piece, being made while the current one plays.
    private var ahead: Task<Data?, Never>?

    /// Cuts text into short pieces at sentence ends, so the first words can be heard
    /// while the rest is still being turned into sound.
    nonisolated static func pieces(_ text: String) -> [String] {
        var out: [String] = []
        var current = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, _ in
            guard let sentence, !sentence.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
            // The first piece is a single sentence so speech starts quickly; later ones are a little longer.
            let limit = out.isEmpty ? 0 : 240
            if !current.isEmpty && current.count + sentence.count > limit {
                out.append(current.trimmingCharacters(in: .whitespacesAndNewlines))
                current = ""
            }
            current += sentence
        }
        let last = current.trimmingCharacters(in: .whitespacesAndNewlines)
        if !last.isEmpty { out.append(last) }
        return out.isEmpty ? [text] : out
    }

    /// Speaks the text, then calls `done` once (also when stopped).
    @MainActor
    func speak(_ text: String, settings: VoiceSettings, done: @escaping () -> Void) {
        stop()
        finish = done
        self.settings = settings
        pieces = Speaker.pieces(text)
        playNext()
    }

    @MainActor
    private func playNext() {
        guard let piece = pieces.first else { complete(); return }
        let settings = self.settings
        let making = ahead ?? Task { await Speaker.synthesize(piece, settings: settings) }
        ahead = nil
        task = Task { @MainActor [weak self] in
            let audio = await making.value
            guard let self, !Task.isCancelled else { return }
            self.task = nil
            self.pieces.removeFirst()
            if let audio, let player = try? AVAudioPlayer(data: audio) {
                self.player = player
                player.delegate = self
                if let following = self.pieces.first {
                    self.ahead = Task { await Speaker.synthesize(following, settings: settings) }
                }
                if !player.play() { self.player = nil; self.playNext() }
                return
            }
            // No natural voice: the Mac's own voice says this piece and everything after it.
            let rest = ([piece] + self.pieces).joined(separator: " ")
            self.pieces = []
            self.usingSystem = true
            self.system.speak(Speaker.utterance(rest, language: settings.language))
        }
    }

    @MainActor
    func stop() {
        task?.cancel()
        task = nil
        ahead?.cancel()
        ahead = nil
        pieces = []
        player?.stop()
        player = nil
        if usingSystem {
            usingSystem = false
            system.stopSpeaking(at: .immediate)
        }
        complete()
    }

    @MainActor
    private func complete() {
        let callback = finish
        finish = nil
        callback?()
    }

    // MARK: The natural voice service

    /// After the service fails to answer, do not ask it again for a while, so speech starts without a wait.
    private static var skipServiceUntil = Date.distantPast

    static func naturalVoiceAvailable(settings: VoiceSettings) async -> Bool {
        guard let speech = URL(string: settings.kokoroURL) else { return false }
        var request = URLRequest(url: speech.deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("models"))
        request.timeoutInterval = 2
        guard let (_, response) = try? await URLSession.shared.data(for: request) else { return false }
        return (response as? HTTPURLResponse)?.statusCode == 200
    }

    static func synthesize(_ text: String, settings: VoiceSettings) async -> Data? {
        guard Date() > skipServiceUntil, let url = URL(string: settings.kokoroURL) else { return nil }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": "kokoro",
            "voice": settings.kokoroVoice,
            "input": text,
            "response_format": "wav",
        ])
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200
        else {
            skipServiceUntil = Date().addingTimeInterval(60)
            return nil
        }
        return data
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.player = nil
            self.playNext()
        }
    }

    // MARK: The Mac's own voice

    /// The best voice installed for the language: a premium or enhanced one if the person downloaded any, else the standard one.
    static func systemVoice(language: String) -> AVSpeechSynthesisVoice? {
        let better = AVSpeechSynthesisVoice.speechVoices()
            .filter { $0.language.hasPrefix(language) && $0.quality != .default }
            .sorted { ($0.quality.rawValue, $0.language == "en-US" ? 1 : 0) > ($1.quality.rawValue, $1.language == "en-US" ? 1 : 0) }
        if let voice = better.first { return voice }
        let preferred = Locale.preferredLanguages.first { $0.hasPrefix(language) } ?? (language == "en" ? "en-US" : language)
        return AVSpeechSynthesisVoice(language: preferred) ?? AVSpeechSynthesisVoice(language: language)
    }

    static func utterance(_ text: String, language: String) -> AVSpeechUtterance {
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = systemVoice(language: language)
        return utterance
    }

    /// Writes the Mac's voice saying the text into a sound file, without playing it. Used by the self-check.
    /// Gives up after a few seconds if the system voice does not answer.
    static func writeSystemVoice(_ text: String, language: String, to url: URL) async -> Bool {
        let synthesizer = AVSpeechSynthesizer()
        let lock = NSLock()
        var file: AVAudioFile?
        var frames: AVAudioFramePosition = 0
        var finished = false
        return await withCheckedContinuation { (continuation: CheckedContinuation<Bool, Never>) in
            func end(_ ok: Bool) {
                lock.lock()
                let first = !finished
                finished = true
                file = nil
                lock.unlock()
                if first { continuation.resume(returning: ok) }
            }
            synthesizer.write(utterance(text, language: language)) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 {
                    end(frames > 0)
                    return
                }
                lock.lock()
                if !finished {
                    if file == nil {
                        file = try? AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                                commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try? file?.write(from: pcm)
                    frames += AVAudioFramePosition(pcm.frameLength)
                }
                lock.unlock()
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 8) {
                _ = synthesizer
                end(false)
            }
        }
    }

    func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in
            guard self.usingSystem else { return }
            self.usingSystem = false
            self.complete()
        }
    }
}
