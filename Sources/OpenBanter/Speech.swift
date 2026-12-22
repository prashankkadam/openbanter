import AVFoundation

/// Turns a recording into text with the local whisper program.
enum Transcriber {
    static func transcribe(_ wav: URL, settings: VoiceSettings) async throws -> String {
        guard let whisper = Tools.find("whisper-cli") else {
            throw VoiceError.message("whisper-cli is not installed")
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
        return condensed ?? String(plain(reply).prefix(300))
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

/// Speaks text through the local Kokoro voice service.
final class Speaker: NSObject, AVAudioPlayerDelegate {
    private var player: AVAudioPlayer?
    private var finish: (() -> Void)?
    private var task: Task<Void, Never>?

    var isSpeaking: Bool { player?.isPlaying == true || task != nil }

    /// Speaks the text, then calls `done` once (also when stopped or when the voice service is down).
    @MainActor
    func speak(_ text: String, settings: VoiceSettings, done: @escaping () -> Void) {
        stop()
        finish = done
        task = Task { @MainActor [weak self] in
            guard let self else { return }
            let audio = await Speaker.synthesize(text, settings: settings)
            guard !Task.isCancelled else { return }
            self.task = nil
            guard let audio, let player = try? AVAudioPlayer(data: audio) else {
                self.complete()
                return
            }
            self.player = player
            player.delegate = self
            if !player.play() { self.complete() }
        }
    }

    @MainActor
    func stop() {
        task?.cancel()
        task = nil
        player?.stop()
        player = nil
        complete()
    }

    @MainActor
    private func complete() {
        let callback = finish
        finish = nil
        callback?()
    }

    static func synthesize(_ text: String, settings: VoiceSettings) async -> Data? {
        guard let url = URL(string: settings.kokoroURL) else { return nil }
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
        else { return nil }
        return data
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor in
            self.player = nil
            self.complete()
        }
    }
}
