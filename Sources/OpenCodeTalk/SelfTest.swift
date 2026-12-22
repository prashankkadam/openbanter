import Foundation

/// `OpenCodeTalk --selftest [recording.wav]` checks every outside piece the app depends on
/// without opening a window, using the microphone or playing sound.
enum SelfTest {
    static func run() async {
        func line(_ ok: Bool, _ text: String) { print((ok ? "ok    " : "FAIL  ") + text) }
        let settings = VoiceSettings.load()
        print("pause before sending: \(settings.pauseSeconds)s, cleanup model: \(settings.llmModel), voice: \(settings.kokoroVoice)")

        do {
            let client = try await OpenCodeClient.connect()
            line(true, "connected to OpenCode at \(client.baseURL.absoluteString)")
            let sessions = try await client.listSessions()
            line(!sessions.isEmpty, "conversations found: \(sessions.count)")
            if let first = sessions.first {
                let items = try await client.listMessages(sessionID: first.id)
                let users = items.filter { $0.role == .user }.count
                let replies = items.filter { $0.role == .assistant }.count
                line(true, "newest conversation \"\(first.title)\": \(users) messages from you, \(replies) replies")
                let pending = try await client.listPermissions(sessionID: first.id)
                line(true, "permission prompts waiting: \(pending.count)")
            }
            let models = try await client.listModels()
            line(!models.isEmpty, "models available: \(models.count)")
        } catch {
            line(false, error.localizedDescription)
        }

        line(Tools.find("whisper-cli") != nil, "speech-to-text program found")
        line(FileManager.default.fileExists(atPath: settings.whisperModelPath), "speech model file found")

        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--selftest"), index + 1 < args.count {
            let start = Date()
            if let text = try? await Transcriber.transcribe(URL(fileURLWithPath: args[index + 1]), settings: settings) {
                line(!text.isEmpty, String(format: "transcribed in %.1fs: %@", Date().timeIntervalSince(start), text))
            } else {
                line(false, "transcription failed")
            }
        }

        var start = Date()
        let cleaned = await LocalModel.cleanUp("um so can you uh open the jason file and check the bullion flag", settings: settings)
        line(!cleaned.isEmpty, String(format: "cleanup in %.2fs: %@", Date().timeIntervalSince(start), cleaned))

        start = Date()
        let long = String(repeating: "I updated `src/retryHandler.ts` to add backoff and raised the retry limit. ", count: 6) + "\n```ts\nconst x = 1\n```"
        let spoken = await LocalModel.spokenVersion(of: long, settings: settings)
        line(spoken.count < long.count, String(format: "long reply shortened in %.2fs to: %@", Date().timeIntervalSince(start), spoken))

        start = Date()
        let audio = await Speaker.synthesize("The build finished and all tests passed.", settings: settings)
        line((audio?.count ?? 0) > 1000, String(format: "voice service made %d bytes of audio in %.2fs (not played)", audio?.count ?? 0, Date().timeIntervalSince(start)))

        let samples = (0..<16000).map { Float(sin(Double($0) * 0.1)) * 0.2 }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-talk-selftest.wav")
        let wrote = (try? Recorder.writeWav(samples, sampleRate: 16000, to: wav)) != nil
        let size = (try? Data(contentsOf: wav).count) ?? 0
        line(wrote && size == 44 + 32000, "recording file writer")
        try? FileManager.default.removeItem(at: wav)
    }
}
