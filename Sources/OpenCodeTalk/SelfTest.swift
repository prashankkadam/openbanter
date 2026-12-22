import AppKit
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

        await codePanel(line)

        let samples = (0..<16000).map { Float(sin(Double($0) * 0.1)) * 0.2 }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-talk-selftest.wav")
        let wrote = (try? Recorder.writeWav(samples, sampleRate: 16000, to: wav)) != nil
        let size = (try? Data(contentsOf: wav).count) ?? 0
        line(wrote && size == 44 + 32000, "recording file writer")
        try? FileManager.default.removeItem(at: wav)
    }

    /// Exercises the code panel against a throwaway project: tree, viewer, search, changes, and a failing run.
    @MainActor
    static func codePanel(_ line: (Bool, String) -> Void) async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("opencode-talk-selftest-project").path
        try? FileManager.default.removeItem(atPath: root)
        try? FileManager.default.createDirectory(atPath: root + "/pkg", withIntermediateDirectories: true)
        try? "import pkg.model\n\npkg.model.train(0)\n".write(toFile: root + "/train.py", atomically: true, encoding: .utf8)
        try? "".write(toFile: root + "/pkg/__init__.py", atomically: true, encoding: .utf8)
        try? "def train(steps):\n    # divide by the step count\n    return 100 / steps\n".write(toFile: root + "/pkg/model.py", atomically: true, encoding: .utf8)
        if let git = Tools.find("git") {
            _ = try? await Tools.run(git, ["-C", root, "init", "-q"])
            _ = try? await Tools.run(git, ["-C", root, "add", "train.py"])
            _ = try? await Tools.run(git, ["-C", root, "-c", "user.name=t", "-c", "user.email=t@t", "-c", "commit.gpgsign=false", "commit", "-q", "-m", "x"])
            try? "import pkg.model\n\npkg.model.train(0)  # changed\n".write(toFile: root + "/train.py", atomically: true, encoding: .utf8)
        }

        let bench = Workbench()
        bench.setRoot(root)
        line(bench.tree.map(\.name) == ["pkg", "train.py"], "file tree: \(bench.tree.map(\.name))")
        bench.open("pkg/model.py", line: 3)
        line(bench.openFile?.text.contains("100 / steps") == true && bench.openFile?.line == 3, "opened pkg/model.py at line 3")
        let colored = Highlighter.highlight(bench.openFile?.text ?? "", language: "py")
        var colors = Set<NSColor>()
        colored.enumerateAttribute(.foregroundColor, in: NSRange(location: 0, length: colored.length)) { value, _, _ in
            if let color = value as? NSColor { colors.insert(color) }
        }
        line(colors.count >= 3, "code coloring used \(colors.count) colors")
        bench.filter = "model"
        bench.updateFilter()
        line(bench.matches.map(\.name) == ["model.py"], "file search for \"model\": \(bench.matches.map(\.name))")

        await bench.refreshChanges()
        line(bench.changes.contains { $0.path == "train.py" } && bench.changes.contains { $0.path.hasPrefix("pkg/") },
             "changes: " + bench.changes.map { "\($0.statusWord) \($0.path)" }.joined(separator: ", "))
        if let change = bench.changes.first(where: { $0.path == "train.py" }) {
            await bench.showDiff(change)
            line(bench.diff?.text.contains("+pkg.model.train(0)  # changed") == true, "diff shows the edited line")
        }

        bench.command = "python3 train.py"
        bench.run()
        for _ in 0..<100 where bench.running { try? await Task.sleep(nanoseconds: 100_000_000) }
        line(bench.exitCode == 1 && bench.output.contains("ZeroDivisionError"), "ran a failing script: exit code \(bench.exitCode.map(String.init) ?? "none"), saw ZeroDivisionError")
        line(bench.locations.first?.label == "model.py:3", "error locations found: \(bench.locations.map(\.label))")
        let request = bench.debugRequest() ?? ""
        line(request.contains("ZeroDivisionError") && request.contains("pkg/model.py:3") && request.contains("run-"),
             "fix request built (\(request.count) characters, full output saved to a file)")

        bench.command = "sleep 30"
        bench.run()
        try? await Task.sleep(nanoseconds: 500_000_000)
        bench.stop()
        for _ in 0..<50 where bench.running { try? await Task.sleep(nanoseconds: 100_000_000) }
        line(!bench.running, "stop button ends a running command")
        try? FileManager.default.removeItem(atPath: root)
    }
}
