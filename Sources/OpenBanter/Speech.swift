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

/// The small local model used to tidy what was said and to shorten long replies before speaking.
enum LocalModel {
    static let cleanupPrompt = """
    You clean up a raw speech-to-text transcription into a clear, well-punctuated message for a coding assistant.
    - Fix punctuation, capitalization and grammar. Remove filler words (um, uh, you know).
    - Keep the meaning and every technical term. Fix speech mix-ups of software words (Jason -> JSON, bullion -> boolean, get -> Git, cash -> cache, doc -> Docker).
    - Do not answer the message and do not add anything. Output only the cleaned text.
    """

    static func complete(system: String, user: String, settings: VoiceSettings) async -> String? {
        guard let url = URL(string: settings.llmEndpoint.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions") else {
            return nil
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 30
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try? JSONSerialization.data(withJSONObject: [
            "model": settings.llmModel,
            "max_tokens": 1024,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": user],
            ],
        ])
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

    /// Tidies a transcript. Falls back to the raw words if the model is down or starts answering.
    static func cleanUp(_ raw: String, settings: VoiceSettings) async -> String {
        guard let cleaned = await complete(
            system: cleanupPrompt,
            user: "Clean up this speech-to-text transcription:\n\n\(raw)",
            settings: settings
        ) else { return raw }
        return cleaned.count > Int(Double(raw.count) * 1.5) + 40 ? raw : cleaned
    }

    /// What to say out loud for a reply: short ones as written, long ones condensed.
    static func spokenVersion(of reply: String, settings: VoiceSettings) async -> String {
        if reply.count <= 350 && !reply.contains("```") {
            return plain(reply)
        }
        let condensed = await complete(
            system: settings.speakPrompt,
            user: "Convert for text-to-speech:\n\n\(reply)",
            settings: settings
        )
        return condensed ?? trimmed(reply)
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

    /// Without the helper model: drop the code, then keep the opening sentences.
    static func trimmed(_ reply: String) -> String {
        let withoutCode = reply.replacingOccurrences(of: "```[\\s\\S]*?(```|$)", with: " ", options: .regularExpression)
        let text = plain(withoutCode).replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
        var spoken = ""
        text.enumerateSubstrings(in: text.startIndex..., options: .bySentences) { sentence, _, _, stop in
            guard let sentence else { return }
            if !spoken.isEmpty && spoken.count + sentence.count > 300 { stop = true; return }
            spoken += sentence
        }
        spoken = spoken.trimmingCharacters(in: .whitespacesAndNewlines)
        if spoken.count > 400 { spoken = String(spoken.prefix(400)) }
        return spoken.isEmpty ? "Done. The details are on screen." : spoken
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

    /// Speaks the text, then calls `done` once (also when stopped).
    @MainActor
    func speak(_ text: String, settings: VoiceSettings, done: @escaping () -> Void) {
        stop()
        finish = done
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let audio = await Speaker.synthesize(text, settings: settings)
            guard !Task.isCancelled else { return }
            self.task = nil
            if let audio, let player = try? AVAudioPlayer(data: audio) {
                self.player = player
                player.delegate = self
                if !player.play() { self.complete() }
                return
            }
            self.usingSystem = true
            self.system.speak(Speaker.utterance(text, language: settings.language))
        }
    }

    @MainActor
    func stop() {
        task?.cancel()
        task = nil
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
            self.complete()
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
