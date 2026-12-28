import AppKit
import Foundation

/// `OpenBanter --selftest [recording.wav]` checks every outside piece the app depends on
/// without opening a window, using the microphone or playing sound.
enum SelfTest {
    /// OpenCode's list is incomplete for a moment after it wakes up. The menu must not stay that way.
    @MainActor
    private static func modelList(_ line: (Bool, String) -> Void) async {
        func model(_ provider: String, _ id: String) -> ModelInfo { ModelInfo(json: ["id": id, "providerID": provider, "name": id])! }
        let early = [model("opencode", "small")]
        let full = early + [model("anthropic", "claude-opus-5-6"), model("fireworks", "other")]
        var answer = early
        let app = AppState()
        app.selfTestCatalog = .init(models: { answer }, defaultModel: { answer.last }, agents: { [] })

        await app.refreshCatalog()
        let before = app.models
        answer = full
        app.handle(ServerEvent(type: "model.updated", data: [:]))
        try? await Task.sleep(nanoseconds: 1_000_000_000)
        line(before == early && app.models == full && app.defaultModel == full.last && app.modelsWithRoom.count == 1,
             "a model list that was incomplete at the start fills in when OpenCode says it changed")

        // The announcement can also come before the app is listening.
        let missed = AppState()
        answer = early
        missed.selfTestCatalog = app.selfTestCatalog
        await missed.loadCatalog()
        let first = missed.models
        answer = full
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        line(first == early && missed.models == full, "it also fills in by itself when no announcement arrives")

        answer = early
        let again = Task { await app.refreshCatalog() }
        try? await Task.sleep(nanoseconds: 300_000_000)
        answer = full
        await again.value
        let kept = app.models == full
        answer = early
        await app.refreshCatalog()
        line(kept && app.models == early, "a passing gap does not empty the menu, but a provider that is really gone is removed")
    }

    static func run() async {
        func line(_ ok: Bool, _ text: String) { print((ok ? "ok    " : "FAIL  ") + text) }
        setvbuf(stdout, nil, _IOLBF, 0) // so a long check can be followed when its output goes to a file
        // The self-check uses its own folder for the `ob` command, so it never disturbs a running copy of the app.
        // The self-check must not end the real app's running copies of Claude Code.
        AppState.endsLeftoverCopies = false
        ControlServer.folder = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest-control-\(UUID().uuidString.prefix(8))")
        Handover.folderOverride = ControlServer.folder.appendingPathComponent("handovers", isDirectory: true)
        AppState.savesLinks = false
        defer { try? FileManager.default.removeItem(at: ControlServer.folder) }
        if let index = CommandLine.arguments.firstIndex(of: "--snapshots"), index + 1 < CommandLine.arguments.count {
            await snapshots(to: CommandLine.arguments[index + 1])
            return
        }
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
            // OpenCode may only just have woken up, and then its first answers are empty or incomplete.
            var models = try await client.listModels()
            for _ in 0..<5 where models.isEmpty {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                models = try await client.listModels()
            }
            line(!models.isEmpty, "models available: \(models.count)")
            let fallback = try? await client.defaultModel()
            line(fallback != nil, "default model for new conversations: \(fallback?.name ?? "none"), effort levels: \(fallback?.efforts ?? [])")

        await modelList(line)
        await handover(line)
        if CommandLine.arguments.contains(where: { $0.hasPrefix("--handover-") }) {
            await handoverLive(line, folder: FileManager.default.currentDirectoryPath)
            return
        }
        await claudeRoute(line)
        } catch {
            line(false, error.localizedDescription)
        }

        line(Transcriber.program != nil, "speech-to-text program found (\(Transcriber.program?.contains("/Contents/Helpers/") == true ? "built into the app" : "installed on this Mac"))")
        await setupChecks(line)
        line(FileManager.default.fileExists(atPath: settings.whisperModelPath), "speech model file found")

        let args = CommandLine.arguments
        if let index = args.firstIndex(of: "--selftest"), index + 1 < args.count, !args[index + 1].hasPrefix("--") {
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
        let heard = " um so can you uh open the jason file, damn it "
        let savedTidy = UserDefaults.standard.object(forKey: "tidy-words")
        UserDefaults.standard.removeObject(forKey: "tidy-words")
        let offByDefault = !VoiceSettings.tidyWords
        UserDefaults.standard.set(savedTidy, forKey: "tidy-words")
        line(offByDefault && AppState.wordsToSend(heard, tidied: nil) == "um so can you uh open the jason file, damn it"
             && AppState.wordsToSend(heard, tidied: "Open the JSON file.") == "Open the JSON file." && AppState.wordsToSend(heard, tidied: "  ") == heard.trimmingCharacters(in: .whitespaces),
             "what you say is sent exactly as heard unless you turn tidying on (it is off by default)")

        start = Date()
        let long = String(repeating: "I updated `src/retryHandler.ts` to add backoff and raised the retry limit. ", count: 6) + "\n```ts\nconst x = 1\n```"
        let spoken = LocalModel.spokenVersion(of: long)
        let parts = Speaker.pieces(spoken)
        line(spoken.contains("raised the retry limit") && !spoken.contains("const x") && !spoken.contains("`") && Date().timeIntervalSince(start) < 0.5,
             "a long reply is read as written, with no wait and no code (\(spoken.count) characters)")
        line(parts.count >= 3 && parts.joined(separator: " ").count >= spoken.count - parts.count && parts[0].count < 120,
             "it is spoken in \(parts.count) short pieces, the first one \(parts[0].count) characters, so speech starts quickly")

        start = Date()
        let audio = await Speaker.synthesize("The build finished and all tests passed.", settings: settings)
        line((audio?.count ?? 0) > 1000, String(format: "voice service made %d bytes of audio in %.2fs (not played)", audio?.count ?? 0, Date().timeIntervalSince(start)))

        await codePanel(line)
        await extrasChecks(line)
        await moreChecks(line)
        if CommandLine.arguments.contains("--extras-live") { await extrasLive(line) }
        if CommandLine.arguments.contains("--more-live") { await moreLive(line) }

        let samples = (0..<16000).map { Float(sin(Double($0) * 0.1)) * 0.2 }
        let wav = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest.wav")
        let wrote = (try? Recorder.writeWav(samples, sampleRate: 16000, to: wav)) != nil
        let size = (try? Data(contentsOf: wav).count) ?? 0
        line(wrote && size == 44 + 32000, "recording file writer")
        try? FileManager.default.removeItem(at: wav)
    }

    /// Checks the Claude Code route: a pretend limit to exercise the switch to the API key,
    /// Questions, usage, to-do lists, tools, agents, pictures and talking over a reply: the parts that need no assistant.
    @MainActor
    static func moreChecks(_ line: (Bool, String) -> Void) async {
        // The shapes below are what Claude Code and OpenCode really send.
        let claudeInput: [String: Any] = ["questions": [
            ["question": "Which colour?", "header": "Colour", "multiSelect": false,
             "options": [["label": "Red", "description": "Choose red"], ["label": "Blue", "description": "Choose blue"]]],
            ["question": "Which sizes?", "header": "Size", "multiSelect": true, "options": [["label": "S"], ["label": "M"], ["label": "L"]]],
        ]]
        let fromClaude = QuestionAsk.fromClaude(requestID: "r1", sessionID: "s", input: claudeInput)
        let picked: [String: Set<String>] = ["Which colour?": ["Blue"], "Which sizes?": ["L", "S"]]
        let answers = fromClaude.map { QuestionSheet.answers(for: $0, picked: picked, typed: ["Which sizes?": " XL "]) } ?? [:]
        let reply = fromClaude?.claudeReply(answers)["answers"] as? [String: String]
        line(fromClaude?.questions.count == 2 && fromClaude?.questions[1].multiple == true && fromClaude?.questions[0].choices.map(\.label) == ["Red", "Blue"]
             && reply == ["Which colour?": "Blue", "Which sizes?": "S, L, XL"] && QuestionAsk.fromClaude(requestID: "r", sessionID: "s", input: [:]) == nil,
             "a question from Claude Code is read with its choices, and the answers go back under each question")
        let needsAll = fromClaude.map { !QuestionSheet.complete($0, picked: ["Which colour?": ["Blue"]], typed: [:]) && QuestionSheet.complete($0, picked: picked, typed: [:]) } ?? false
        let ownWords = fromClaude.map { QuestionSheet.answers(for: $0, picked: picked, typed: ["Which colour?": "Green"])["Which colour?"] == ["Green"] } ?? false
        line(needsAll && ownWords && fromClaude?.spoken.contains("Which colour? The choices are: Red, Blue. There are 2 questions.") == true,
             "an answer can be sent only when every question has one; typing your own replaces a single pick")
        let form: [String: Any] = ["id": "frm_1", "sessionID": "ses_1", "title": "Questions", "metadata": ["kind": "question"], "fields": [
            ["key": "q0", "title": "Colour", "description": "Which colour?", "type": "string", "custom": true,
             "options": [["value": "Red", "label": "Red", "description": "The colour red"], ["value": "Blue", "label": "Blue"]]],
            ["key": "q1", "title": "How many?", "type": "number"], ["key": "secret", "type": "string", "hidden": true],
        ]]
        let fromOpenCode = QuestionAsk.fromOpenCode(form)
        let sent = fromOpenCode?.openCodeReply(["q0": ["Blue"], "q1": ["3"]])
        let readWell = fromOpenCode?.questions.map(\.key) == ["q0", "q1"] && fromOpenCode?.questions[0].text == "Which colour?" && fromOpenCode?.questions[0].header == "Colour"
        let secondField = fromOpenCode?.questions.last?.text == "How many?" && fromOpenCode?.questions.last?.allowsOther == true
        line(readWell && secondField && sent?["q0"] as? String == "Blue" && sent?["q1"] as? String == "3" && fromOpenCode?.title == "The assistant has a question",
             "a question from OpenCode is read the same way, and hidden fields are left out")

        let report: [String: Any] = ["totalTokens": 32158, "maxTokens": 1_000_000, "percentage": 3, "categories": [
            ["id": "system_prompt", "name": "System prompt", "tokens": 3575, "kind": "used"], ["id": "tools", "name": "System tools", "tokens": 13402, "kind": "used"],
            ["id": "deferred", "name": "MCP tools (deferred)", "tokens": 181_382, "kind": "deferred"], ["id": "free", "name": "Free space", "tokens": 0, "kind": "used"]]]
        var usage = UsageInfo.fromClaude(report, into: UsageInfo(cost: 0.42, billed: false))
        let tokens: [String: Any] = ["input": 2, "output": 3, "reasoning": 0, "cache": ["read": 11907, "write": 280]]
        let readsUsage = usage.percent == 3 && usage.short == "3% full" && usage.cost == 0.42 && usage.parts.map(\.name) == ["System tools", "System prompt"]
        let formats = UsageInfo.size(ofTokens: tokens) == 12192 && UsageInfo.count(32158) == "32k" && UsageInfo.count(1_000_000) == "1.0M" && UsageInfo.money(0.004) == "under 1¢"
        line(readsUsage && formats, "how full a conversation is reads correctly for both assistants (\(usage.short), \(UsageInfo.count(usage.used ?? 0)) of \(UsageInfo.count(usage.limit ?? 0)))")
        usage.used = 990_000
        line(usage.percent == 99 && UsageInfo(cost: 0.2).short == "$0.20" && UsageInfo(cost: 0.2, billed: false).short == "Usage" && UsageInfo().short == "Usage", "the toolbar shows the fullness, or the cost when fullness is not known")

        let claudeTools = ToolServer.fromClaude([["name": "docs", "status": "connected", "tools": [1, 2, 3], "config": ["headers": ["Authorization": "x"]]],
                                                 ["name": "dd", "status": "failed", "error": "getaddrinfo ENOTFOUND"], ["name": "v", "status": "needs-auth"], ["name": "p", "status": "pending"]])
        let openTools = ToolServer.fromOpenCode([["name": "voicemode", "status": ["status": "disabled"]], ["name": "x", "status": ["status": "needs_auth", "error": "sign in"]]])
        let states = claudeTools.map(\.state) == [.connected, .failed, .needsSignIn, .starting] && claudeTools[0].tools == 3 && openTools.map(\.state) == [.off, .needsSignIn]
        line(states && ToolServer.summary(claudeTools) == "1 of 4 connected, 2 need attention" && StatusPopover.words(claudeTools[1]).contains("ENOTFOUND"),
             "connected tools are listed with their state: \(ToolServer.summary(claudeTools))")

        let list = TodoItem.from(toolInput: ["todos": [["content": "one", "status": "completed", "activeForm": "Doing one"], ["content": "two", "status": "in_progress"], ["content": "three", "status": "pending"]]]) ?? []
        let namesTools = TodoItem.isTodoTool("TodoWrite") && TodoItem.isTodoTool("todowrite") && !TodoItem.isTodoTool("Write") && TodoItem.from(toolInput: ["path": "a"]) == nil
        line(list.map(\.state) == [.done, .doing, .waiting] && TodoItem.summary(list) == "To-do: 1 of 3 done · now: two" && namesTools,
             "an assistant's to-do list is read from its to-do tool (\(TodoItem.summary(list)))")

        let agents = AgentChoice.from([["id": "build", "name": "Build", "mode": "primary", "hidden": false, "description": "The default agent.\nMore"],
                                       ["id": "general", "name": "General", "mode": "subagent", "hidden": false], ["id": "title", "name": "Title", "mode": "primary", "hidden": true],
                                       ["id": "plan", "name": "Plan", "mode": "primary", "hidden": false]])
        line(agents.map(\.id) == ["build", "plan"] && agents[0].summary == "The default agent.", "only the agents a person can pick are offered: \(agents.map(\.name).joined(separator: ", "))")

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest-pictures-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: folder.appendingPathComponent("out dir"), withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for name in ["chart.png", "out dir/loss curve.jpg", "notes.txt"] { try? Data([1]).write(to: folder.appendingPathComponent(name)) }
        let text = "I saved the chart to `chart.png` and ![the curve](<out dir/loss curve.jpg>). Also see \(folder.path)/chart.png, missing.png, notes.txt and ![logo](https://example.com/logo.svg)."
        let found = ReplyPictures.find(in: text, folder: folder.path)
        let rightOnes = found.filter(\.isFileURL).map(\.lastPathComponent).sorted() == ["chart.png", "loss curve.jpg"] && found.contains { $0.host == "example.com" }
        line(found.count == 3 && rightOnes && ReplyPictures.find(in: "version 2.png is not here, nor is a.png", folder: folder.path).isEmpty,
             "pictures a reply points at are found once each, and files that are not there are ignored: \(found.map(\.lastPathComponent))")

        // Talking over a reply: the reply itself reaching the microphone must not count; a clearly louder voice must.
        final class Ears { var started = 0 }
        let ears = Ears()
        let echo = (0..<1360).map { Float(sin(Double($0) * 0.3)) * 0.035 }
        let voice = (0..<1360).map { Float(sin(Double($0) * 0.3)) * 0.3 }
        let over = Recorder()
        over.startWithoutMicrophone(pauseSeconds: 2, checkAfter: nil, overSpeech: true) { event in if case .speechStarted = event { ears.started += 1 } }
        for _ in 0..<40 { over.feed(echo) }
        for _ in 0..<2 { over.feed(voice) }
        for _ in 0..<10 { over.feed(echo) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let duringReply = ears.started
        for _ in 0..<8 { over.feed(voice) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        let afterTalking = ears.started
        over.cancel()
        let normal = Recorder()
        let plainEars = Ears()
        normal.startWithoutMicrophone(pauseSeconds: 2, checkAfter: nil) { event in if case .speechStarted = event { plainEars.started += 1 } }
        for _ in 0..<6 { normal.feed(echo) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        normal.cancel()
        line(duringReply == 0 && afterTalking == 1 && plainEars.started == 1,
             "while a reply is read out, the reply's own sound and a short noise do not interrupt it; someone talking over it does (\(duringReply), \(afterTalking), \(plainEars.started))")
    }

    /// The real Claude Code and the real OpenCode: a question answered, usage, tools, agent choice, undo and branch.
    /// Sends a handful of short messages to each.
    @MainActor
    static func moreLive(_ line: (Bool, String) -> Void) async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest-more-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        // A git project, because OpenCode keeps copies of files only in those.
        try? "base\n".write(to: scratch.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        for arguments in [["init", "-q"], ["add", "-A"], ["-c", "commit.gpgsign=false", "-c", "user.name=check", "-c", "user.email=check@example.com", "commit", "-qm", "base"]] {
            _ = try? await Tools.run("/usr/bin/git", ["-C", scratch.path] + arguments, timeout: 20)
        }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: scratch.appendingPathComponent(name).path) }
        func base() -> String { (try? String(contentsOf: scratch.appendingPathComponent("base.txt"), encoding: .utf8)) ?? "" }
        let app = AppState()
        let savedChoice = UserDefaults.standard.object(forKey: "use-claude-code")
        defer { UserDefaults.standard.set(savedChoice, forKey: "use-claude-code") }
        app.useClaudeCode = true
        await app.start()
        app.selfTestAllowsEverything = true
        func settle(_ id: String, _ limit: Int = 1800) async {
            try? await Task.sleep(nanoseconds: 300_000_000)
            for _ in 0..<limit where app.busy.contains(id) && app.question == nil {
                if app.permission != nil { app.answerPermission("always") }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        let asking = "Ask me exactly one multiple-choice question using your question tool: \"Which colour?\" with the options Red and Blue. Then reply with only the answer I picked."
        let changing = "Create a file named undo-me.txt containing the word one, and change base.txt to say changed. Reply with only: done"

        if ClaudeTurn.binary != nil {
            let id = app.createClaudeConversation(directory: scratch.path, model: "claude-haiku-5-5", effort: "low")
            app.selectedID = id
            await app.selfTestSay(id, asking)
            await settle(id)
            let ask = app.question
            let labels = ask?.questions.first?.choices.map(\.label) ?? []
            line(ask?.questions.first?.text.lowercased().contains("colour") == true && labels == ["Red", "Blue"] && app.busy.contains(id),
                 "Claude Code: its question came up with its choices, and it waited (\(ask?.questions.first?.text ?? "none"): \(labels))")
            if let key = ask?.questions.first?.key { app.answerQuestion([key: ["Blue"]]) }
            await settle(id)
            line((app.selfTestReplies(id).last ?? "").contains("Blue") && app.question == nil, "Claude Code: the answer reached it and it carried on: \(app.selfTestReplies(id).last ?? "")")

            for _ in 0..<150 where app.usage[id]?.used == nil || app.usage[id]?.cost == nil { try? await Task.sleep(nanoseconds: 100_000_000) }
            let usage = app.usage[id]
            let sized = (usage?.used ?? 0) > 1000 && (usage?.limit ?? 0) >= 100_000 && !(usage?.parts.isEmpty ?? true)
            line(sized && (usage?.cost ?? 0) > 0 && usage?.billed == false,
                 "Claude Code: usage shows \(usage?.short ?? "nothing"), \(UsageInfo.count(usage?.used ?? 0)) of \(UsageInfo.count(usage?.limit ?? 0)), worth \(UsageInfo.money(usage?.cost ?? 0)) if it were billed [\(usage?.parts.count ?? -1) parts, cost \(usage?.cost ?? -1), billed \(String(describing: usage?.billed))]")
            app.loadTools()
            for _ in 0..<300 where app.toolsLoading { try? await Task.sleep(nanoseconds: 100_000_000) }
            let tools = app.tools[id] ?? []
            line(!tools.isEmpty, "Claude Code: connected tools listed: \(ToolServer.summary(tools))")

            // Claude Code keeps copies only of files it edits with its own tools, so the request says to use them.
            await app.selfTestSay(id, "Using your Write and Edit tools (not shell commands): create a file named undo-me.txt containing the word one, and change base.txt to say changed. Reply with only: done")
            await settle(id)
            let made = exists("undo-me.txt") && base().contains("changed")
            // The harder case: the copy has gone away, so one is started just to undo.
            app.endCopy(of: id)
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            let result = await app.undoLastReply(id)
            let back = !exists("undo-me.txt") && base().contains("base")
            line(made && back && result.contains("undo-me.txt"), "Claude Code: undo put the files back, even after its copy had gone: \(result)")
            await app.selfTestSay(id, "Did I undo anything just now, according to the app? Reply with only yes or no.")
            await settle(id)
            line((app.selfTestReplies(id).last ?? "").lowercased().contains("yes") && app.claudeStarts[id] == 2,
                 "Claude Code: it was told about the undo with the next message, in the same copy: \(app.selfTestReplies(id).last ?? "")")

            // A name given in the app must reach Claude Code, so the session is found by that name in a terminal.
            let given = "banter-check-\(UUID().uuidString.prefix(6))"
            let startsBefore = app.claudeStarts[id] ?? 0
            await app.rename(id, to: given)
            await settle(id)
            var recorded = false
            for _ in 0..<100 where !recorded {
                try? await Task.sleep(nanoseconds: 200_000_000)
                recorded = ClaudeHistory.file(for: id).flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }?.contains("\"customTitle\":\"\(given)\"") ?? false
            }
            line(recorded && app.claudeStarts[id] == startsBefore && !app.busy.contains(id) && app.sessions.first { $0.id == id }?.title == given,
                 "Claude Code: a name given in the app reaches Claude Code's own record, so a terminal shows it too (\(given))")

            let before = app.selfTestReplies(id).count
            if let copy = await app.branch(id) {
                let forked = app.selfTestIsFork(copy)
                await app.selfTestSay(copy, "Reply with only the colour I picked earlier.")
                await settle(copy)
                let remembered = (app.selfTestReplies(copy).last ?? "").contains("Blue") && app.selfTestReplies(id).count == before
                line(forked && copy != id && remembered && !app.selfTestIsFork(copy) && ClaudeHistory.file(for: copy) != nil && app.selectedID == copy,
                     "Claude Code: a branch remembered the history and left the original untouched: \(app.selfTestReplies(copy).last ?? "")")
                app.selfTestForget(copy)
            } else {
                line(false, "Claude Code: a branch was made")
            }
            app.selfTestForget(id)
        } else {
            line(false, "Claude Code is installed")
        }

        // OpenCode.
        app.useClaudeCode = false
        await app.newConversation(in: scratch.path)
        guard let id = app.selectedID, !app.isClaudeConversation(id) else { line(false, "OpenCode: a new conversation started"); return }
        await app.send(asking)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await settle(id)
        let ask = app.question
        let labels = ask?.questions.first?.choices.map(\.label) ?? []
        line(ask?.questions.first?.text.lowercased().contains("colour") == true && labels == ["Red", "Blue"],
             "OpenCode: its question came up with its choices (\(ask?.questions.first?.text ?? "none"): \(labels))")
        if let key = ask?.questions.first?.key { app.answerQuestion([key: ["Blue"]]) }
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await settle(id)
        await app.reloadMessages()
        line((app.selfTestOpenCodeReplies().last ?? "").contains("Blue") && app.question == nil, "OpenCode: the answer reached it and it carried on: \(app.selfTestOpenCodeReplies().last ?? "")")

        await app.selfTestRefreshUsage(id)
        let usage = app.usage[id]
        line((usage?.used ?? 0) > 500 && (usage?.limit ?? 0) >= 10_000 && (usage?.cost ?? 0) > 0,
             "OpenCode: usage shows \(usage?.short ?? "nothing"), \(UsageInfo.count(usage?.used ?? 0)) of \(UsageInfo.count(usage?.limit ?? 0)), \(UsageInfo.money(usage?.cost ?? 0)) so far")
        app.loadTools()
        for _ in 0..<100 where app.toolsLoading { try? await Task.sleep(nanoseconds: 100_000_000) }
        line(app.tools[id] != nil, "OpenCode: connected tools listed: \(ToolServer.summary(app.tools[id] ?? []))")

        let names = app.agents.map(\.id)
        if let plan = app.agents.first(where: { $0.id == "plan" }), let build = app.agents.first(where: { $0.id == "build" }) {
            app.chooseAgent(plan)
            for _ in 0..<50 where app.agentOf[id] != "plan" { try? await Task.sleep(nanoseconds: 100_000_000) }
            let onPlan = app.agentOf[id] == "plan" && app.planFirst && app.currentAgentName == "Plan"
            app.chooseAgent(build)
            for _ in 0..<50 where app.agentOf[id] != "build" { try? await Task.sleep(nanoseconds: 100_000_000) }
            try? await Task.sleep(nanoseconds: 300_000_000)
            line(onPlan && app.agentOf[id] == "build" && !app.planFirst && app.offersAgents, "OpenCode: the agent can be chosen from \(names), and Plan first follows the choice")
        } else {
            line(false, "OpenCode: agents listed (\(names))")
        }

        // Start from a clean folder, whatever the Claude Code half left behind.
        try? FileManager.default.removeItem(at: scratch.appendingPathComponent("undo-me.txt"))
        try? "base\n".write(to: scratch.appendingPathComponent("base.txt"), atomically: true, encoding: .utf8)
        await app.send(changing)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await settle(id)
        await app.reloadMessages()
        let made = exists("undo-me.txt")
        let beforeUndo = app.items.count
        if let copy = await app.branch(id) {
            try? await Task.sleep(nanoseconds: 800_000_000)
            await app.reloadMessages()
            let mine = app.items.filter { $0.role == .user }.count
            line(copy != id && app.selectedID == copy && mine == 2 && app.sessions.contains { $0.id == copy },
                 "OpenCode: a branch started with the same history (\(mine) messages of yours)")
            await app.delete(copy)
        } else {
            line(false, "OpenCode: a branch was made")
        }
        app.selectedID = id
        try? await Task.sleep(nanoseconds: 800_000_000)
        let result = await app.undoLastReply(id)
        let back = !exists("undo-me.txt") && base().contains("base")
        line(made && back && app.items.count < beforeUndo && result.contains("undo-me.txt"), "OpenCode: undo removed the last exchange and put the files back: \(result)")
        await app.delete(id)
    }

    /// Helpers, slash commands and plan review: the parts that need no assistant.
    @MainActor
    static func extrasChecks(_ line: (Bool, String) -> Void) {
        // The messages below are the shapes Claude Code really sends.
        func system(_ subtype: String, _ more: [String: Any]) -> [String: Any] {
            ["type": "system", "subtype": subtype].merging(more) { $1 }
        }
        var list: [HelperTask] = []
        func take(_ message: [String: Any]) { if let update = HelperUpdate.from(message) { list = update.applied(to: list) } }
        take(system("task_started", ["task_id": "a1", "description": "Find the retry code", "subagent_type": "Explore", "task_type": "local_agent", "is_backgrounded": true, "prompt": "Look for retries"]))
        take(system("task_started", ["task_id": "b1", "description": "ls", "task_type": "local_bash", "is_backgrounded": false]))
        take(system("task_started", ["task_id": "c1", "description": "inner", "task_type": "local_agent", "owned_by_subagent": true]))
        take(system("task_progress", ["task_id": "a1", "description": "Reading retry.py", "usage": ["tool_uses": 3]]))
        take(system("task_progress", ["task_id": "zz", "description": "never seen starting"]))
        let midway = list
        take(system("task_notification", ["task_id": "a1", "status": "completed", "summary": "short", "handback_report": ["text": "Retries live in retry.py"]]))
        line(midway.count == 1 && midway[0].title == "Find the retry code" && midway[0].kind == "Explore" && midway[0].background
             && midway[0].status == .working && midway[0].detail == "Reading retry.py" && midway[0].steps == 3,
             "a helper agent is listed with what it is doing; plain commands and a helper's own helpers are left out")
        line(list.count == 1 && list[0].status == .done && list[0].report == "Retries live in retry.py" && list[0].ended != nil && list[0].isRecent(),
             "when a helper finishes, its row shows done and keeps its report")
        line(HelperUpdate.status("killed") == .stopped && HelperUpdate.status("failed") == .failed && HelperUpdate.status("running") == .working
             && HelpersStrip.summary(list + [HelperTask(id: "w", title: "x", kind: "general")]) == "1 helper working · 1 finished",
             "helper states read correctly (\(HelpersStrip.summary(list + [HelperTask(id: "w", title: "x", kind: "general")])))")

        let parsed = SlashCommand.parse("/review  the last change ")
        line(parsed?.name == "review" && parsed?.rest == "the last change" && SlashCommand.parse("/usr/bin/python3 is slow") == nil
             && SlashCommand.parse("/") == nil && SlashCommand.parse("what about /plan") == nil && SlashCommand.parse("/plugin:do-it now")?.name == "plugin:do-it",
             "a slash command is told apart from an ordinary message, including one that starts with a file path")
        let fromClaude = SlashCommand.fromClaude([
            ["name": "review", "description": "Review a pull request (user)", "descriptionEnding": " (user)", "argumentHint": "[pr]"],
            ["name": "compact", "description": "Claude Code's own compact"], ["name": "", "description": "nameless"],
            ["name": "preview", "description": "Preview"],
        ])
        let all = SlashCommand.merged(fromClaude)
        line(fromClaude.count == 3 && fromClaude[0].summary == "Review a pull request" && fromClaude[0].hint == "[pr]"
             && all.map(\.name) == ["plan", "compact", "undo", "branch", "review", "preview"],
             "the assistant's own commands are listed after the app's own, without repeats")
        line(SlashCommand.matches(for: "/", in: all).count == 6 && SlashCommand.matches(for: "/re", in: all).map(\.name) == ["review", "preview"]
             && SlashCommand.matches(for: "/review ", in: all).isEmpty && SlashCommand.matches(for: "review", in: all).isEmpty,
             "typing a slash offers the matching commands, and the list goes away once the command is chosen")

        line(Spoken.unspoken(["a", "b", "c"], total: 5, already: 4) == ["c"] && Spoken.unspoken(["a", "b"], total: 2, already: nil) == ["a", "b"]
             && Spoken.unspoken(["a"], total: 3, already: 3).isEmpty && Spoken.unspoken(["a", "b"], total: 1, already: 4) == ["a", "b"],
             "a reply that arrives in parts is read aloud once, never repeated")
        line(String(PlanReviewView.rendered("1. **Add** the file\n2. Run it").characters).contains("Add the file"), "a plan is shown with its formatting")
    }

    /// The real Claude Code and the real OpenCode: their command lists, a helper agent, and a plan that is
    /// changed once and then approved. Sends a handful of short messages to each.
    @MainActor
    static func extrasLive(_ line: (Bool, String) -> Void) async {
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest-extras-\(UUID().uuidString.prefix(6))")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }
        func exists(_ name: String) -> Bool { FileManager.default.fileExists(atPath: scratch.appendingPathComponent(name).path) }
        let app = AppState()
        let savedChoice = UserDefaults.standard.object(forKey: "use-claude-code")
        defer { UserDefaults.standard.set(savedChoice, forKey: "use-claude-code") }
        app.useClaudeCode = true
        await app.start()
        app.selfTestAllowsEverything = true
        app.selfTestPlanAnswer = true
        func settle(_ id: String, _ limit: Int = 1800) async {
            for _ in 0..<limit where app.busy.contains(id) && app.planReview == nil {
                if app.permission != nil { app.answerPermission("always") }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        func waitForPlan(_ limit: Int = 1800) async -> String {
            for _ in 0..<limit where app.planReview == nil {
                if app.permission != nil { app.answerPermission("always") }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            return app.planReview?.plan ?? ""
        }

        // Claude Code.
        if ClaudeTurn.binary != nil {
            let id = app.createClaudeConversation(directory: scratch.path, model: "claude-sonnet-5-6", effort: "low")
            app.selectedID = id
            try? await Task.sleep(nanoseconds: 300_000_000)
            app.draft = "/"
            app.loadSlashCommands()
            for _ in 0..<300 where app.selfTestCommands(id).count <= 2 { try? await Task.sleep(nanoseconds: 100_000_000) }
            let commands = app.selfTestCommands(id)
            line(commands.count > 5 && commands.prefix(2).map(\.name) == ["plan", "compact"] && app.slashMatches.count == commands.count,
                 "Claude Code: typing a slash lists \(commands.count) commands before any message is sent (\(commands.dropFirst(2).prefix(4).map(\.name).joined(separator: ", ")), ...)")
            app.draft = ""

            await app.selfTestSay(id, "Use one helper agent (the Agent tool) to run the shell command `echo HELPER-5512` and report its output. Then reply with only what it reported.")
            var sawWorking = false
            for _ in 0..<1800 where app.busy.contains(id) {
                if app.selfTestHelpers(id).contains(where: { $0.status == .working }) { sawWorking = true }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            let helpers = app.selfTestHelpers(id)
            let detail = helpers.first == nil ? "" : await app.helperTranscript(helpers[0])
            line(sawWorking && helpers.count == 1 && helpers[0].status == .done && detail.contains("HELPER-5512") && (app.selfTestReplies(id).last ?? "").contains("HELPER-5512"),
                 "Claude Code: a helper agent showed as working, then done, with its report (\(helpers.first?.title ?? "none"), \(helpers.first?.kind ?? "")): \(detail.suffix(60).replacingOccurrences(of: "\n", with: " "))")

            await app.setPlanMode(id, true)
            await app.selfTestSay(id, "Create a file named alpha.txt containing the word hello.")
            let first = await waitForPlan()
            line(first.lowercased().contains("alpha") && !exists("alpha.txt") && app.busy.contains(id),
                 "Claude Code: with Plan first on, it showed a plan and changed nothing while waiting: \(first.prefix(90).replacingOccurrences(of: "\n", with: " "))")
            app.answerPlan(approve: false, changes: "Name the file beta.txt instead of alpha.txt.")
            try? await Task.sleep(nanoseconds: 500_000_000)
            let second = await waitForPlan()
            line(second.lowercased().contains("beta") && !exists("alpha.txt") && !exists("beta.txt"),
                 "Claude Code: asked for a change, it came back with a new plan and still changed nothing: \(second.prefix(90).replacingOccurrences(of: "\n", with: " "))")
            app.answerPlan(approve: true)
            await settle(id)
            line(exists("beta.txt") && !exists("alpha.txt") && !app.planFirst && app.claudeStarts[id] == 1,
                 "Claude Code: once approved it did the work (beta.txt made), in the same single copy, and Plan first turned itself off")
            print("      notes: \(app.selfTestNotes(id).suffix(5))")
            app.selfTestForget(id)
        } else {
            line(false, "Claude Code is installed")
        }

        // OpenCode.
        app.useClaudeCode = false
        await app.newConversation(in: scratch.path)
        guard let id = app.selectedID, !app.isClaudeConversation(id) else { line(false, "OpenCode: a new conversation started"); return }
        app.draft = "/"
        app.loadSlashCommands()
        for _ in 0..<100 where app.selfTestCommands(id).isEmpty { try? await Task.sleep(nanoseconds: 100_000_000) }
        let commands = app.selfTestCommands(id)
        line(commands.count >= 2 && commands.prefix(2).map(\.name) == ["plan", "compact"],
             "OpenCode: typing a slash lists \(commands.count) commands (\(commands.prefix(6).map(\.name).joined(separator: ", ")))")
        app.draft = ""

        await app.send("Use the task tool to start one subagent whose only job is to run the shell command `echo HELPER-6623` and report the output. Then reply with only what it reported.")
        var sawWorking = false
        for _ in 0..<1800 where app.busy.contains(id) {
            if app.permission != nil { app.answerPermission("always") }
            if app.selfTestHelpers(id).contains(where: { $0.status == .working }) { sawWorking = true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        await app.refreshOpenCodeHelpers(id)
        let helpers = app.selfTestHelpers(id)
        let detail = helpers.first == nil ? "" : await app.helperTranscript(helpers[0])
        line(sawWorking && helpers.count == 1 && helpers[0].status == .done && detail.contains("HELPER-6623"),
             "OpenCode: a helper agent showed as working, then done, with what it said (\(helpers.first?.title ?? "none"), \(helpers.first?.kind ?? "")): \(detail.suffix(60).replacingOccurrences(of: "\n", with: " "))")

        await app.send("/plan Create a file named gamma.txt containing the word hello.")
        let first = await waitForPlan()
        line(first.lowercased().contains("gamma") && !exists("gamma.txt") && app.planFirst,
             "OpenCode: /plan showed a plan and changed nothing while waiting: \(first.prefix(90).replacingOccurrences(of: "\n", with: " "))")
        app.answerPlan(approve: false, changes: "Name the file delta.txt instead of gamma.txt.")
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let second = await waitForPlan()
        line(second.lowercased().contains("delta") && !exists("gamma.txt") && !exists("delta.txt"),
             "OpenCode: asked for a change, it came back with a new plan and still changed nothing: \(second.prefix(90).replacingOccurrences(of: "\n", with: " "))")
        app.answerPlan(approve: true)
        try? await Task.sleep(nanoseconds: 2_000_000_000)
        await settle(id)
        line(exists("delta.txt") && !exists("gamma.txt") && !app.planFirst,
             "OpenCode: once approved it did the work (delta.txt made) and Plan first turned itself off")
        await app.delete(id)
    }

    /// and (only with --claude-live) two real one-line messages.
    @MainActor
    static func claudeRoute(_ line: (Bool, String) -> Void) async {
        // Claude Code route. Uses the cheapest model and a one-line question.
        let limitWords = ["You've hit your session limit · resets 3:45pm", "You've hit your weekly limit · resets Dec 28", "Claude AI usage limit reached|1798761600"]
        line(limitWords.allSatisfy(ClaudeTurn.looksLikeLimit) && !ClaudeTurn.looksLikeLimit("The file has no limit on size."), "recognises Claude Code's limit messages")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest-claude-\(UUID().uuidString.prefix(6))").path
        defer {
            try? FileManager.default.removeItem(atPath: scratch)
            // Claude Code's records of these throwaway conversations, which it files under the folder's name.
            let mark = (scratch as NSString).lastPathComponent
            for name in (try? FileManager.default.contentsOfDirectory(atPath: ClaudeHistory.root)) ?? [] where name.hasSuffix(mark) {
                try? FileManager.default.removeItem(atPath: ClaudeHistory.root + "/" + name)
            }
        }
        try? FileManager.default.createDirectory(atPath: scratch, withIntermediateDirectories: true)
        let app = AppState()
        // The self-check exercises the Claude Code route whatever the saved setting is, then puts the setting back.
        let savedChoice = UserDefaults.standard.object(forKey: "use-claude-code")
        defer { UserDefaults.standard.set(savedChoice, forKey: "use-claude-code") }
        app.useClaudeCode = true
        await app.start()
        if ClaudeTurn.binary == nil {
            line(false, "Claude Code is installed")
        } else if CommandLine.arguments.contains("--background-live") {
            // The real Claude Code with a helper agent working in the background: the conversation must carry on meanwhile.
            let id = app.createClaudeConversation(directory: scratch, model: "claude-sonnet-5-6", effort: "low")
            app.selectedID = id
            app.selfTestAllowsEverything = true
            func copies() async -> Int {
                let found = try? await Tools.run("/usr/bin/pgrep", ["-P", "\(ProcessInfo.processInfo.processIdentifier)", "-f", id], timeout: 10)
                return (found?.output ?? "").split(separator: "\n").count
            }
            func settle(_ limit: Int = 900) async { for _ in 0..<limit where app.busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) } }
            let began = Date()
            await app.selfTestSay(id, "Start one background agent (it must run in the background, do not wait for it). Its only job: run the shell command `sleep 40; echo BG-DONE-7741` and report the output. As soon as it is started, reply to me with exactly: STARTED. Later, when the agent finishes, tell me the output it reported.")
            await settle()
            let firstReply = app.selfTestReplies(id).last ?? ""
            let firstAfter = Date().timeIntervalSince(began)
            line(firstReply.uppercased().contains("STARTED") && firstAfter < 38 && !firstReply.contains("BG-DONE-7741"),
                 String(format: "with an agent working in the background, the reply came back after %.0fs, without waiting for the agent: %@", firstAfter, String(firstReply.prefix(80))))
            await app.selfTestSay(id, "While that runs: reply with exactly: STILL TALKING")
            await settle()
            let second = app.selfTestReplies(id).last ?? ""
            let secondAfter = Date().timeIntervalSince(began)
            let duringCopies = await copies()
            line(second.uppercased().contains("STILL TALKING") && duringCopies == 1 && app.claudeStarts[id] == 1,
                 String(format: "the conversation carried on while the agent worked (answered at %.0fs, copies running: %d, started: %d): %@", secondAfter, duringCopies, app.claudeStarts[id] ?? 0, String(second.prefix(60))))
            // The agent's result should arrive by itself, as a new reply in the same conversation.
            var reported = ""
            for _ in 0..<1500 {
                if let found = app.selfTestReplies(id).last(where: { $0.contains("BG-DONE-7741") }) { reported = found; break }
                try? await Task.sleep(nanoseconds: 100_000_000)
            }
            await settle()
            line(!reported.isEmpty && app.claudeStarts[id] == 1,
                 String(format: "when the agent finished, its result arrived by itself after %.0fs, in the same copy: %@", Date().timeIntervalSince(began), String(reported.prefix(100))))
            print("      notes: \(app.selfTestNotes(id).suffix(6))")
            app.selfTestForget(id)
        } else if CommandLine.arguments.contains("--copies-live") {
            // The real Claude Code: messages piled on while it works must reach one copy.
            let id = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
            app.selectedID = id
            func copies() async -> Int {
                let found = try? await Tools.run("/usr/bin/pgrep", ["-P", "\(ProcessInfo.processInfo.processIdentifier)", "-f", id], timeout: 10)
                return (found?.output ?? "").split(separator: "\n").count
            }
            func settle() async { for _ in 0..<900 where app.busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) } }
            var most = 0
            await app.selfTestSay(id, "Run the shell command `sleep 6; echo ok`, then reply with exactly: DONE")
            for extra in ["One more thing: end your reply with the word BANANA.", "And also include the word CHERRY."] {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                most = max(most, await copies())
                await app.selfTestSay(id, extra)
                most = max(most, await copies())
            }
            await settle()
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            await settle()
            let said = app.selfTestReplies(id).joined(separator: " | ")
            line(most == 1 && app.claudeStarts[id] == 1, "real Claude Code: three messages, two sent while it was working, reached one copy (most alive at once: \(most), started: \(app.claudeStarts[id] ?? 0))")
            line(said.uppercased().contains("BANANA") && said.uppercased().contains("CHERRY"), "it took the later messages into its work: \(said.prefix(160))")
            await app.selfTestSay(id, "Reply with exactly: STILL HERE")
            await settle()
            let later = app.selfTestReplies(id).last ?? ""
            let nowAlive = await copies()
            line(later.uppercased().contains("STILL HERE") && app.claudeStarts[id] == 1 && nowAlive == 1, "a later message reached that same copy: \(later)")
            await app.selfTestSay(id, "Run the shell command `sleep 60; echo ok`, then reply FINISHED")
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            app.interrupt()
            await settle()
            let stoppedAlive = app.selfTestIsRunning(id)
            await app.selfTestSay(id, "Reply with exactly: AFTER STOP")
            await settle()
            let afterStop = app.selfTestReplies(id).last ?? ""
            line(stoppedAlive && afterStop.uppercased().contains("AFTER STOP") && app.claudeStarts[id] == 1,
                 "Stop ended the reply, not the copy; the next message was answered by the same one: \(afterStop) (started: \(app.claudeStarts[id] ?? 0))")
            app.selfTestForget(id)
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            let leftAlive = await copies()
            line(leftAlive == 0, "removing the conversation ended its copy")
        } else if CommandLine.arguments.contains("--claude-live") {
            let first = await app.selfTestClaude(directory: scratch, model: "claude-haiku-5-5", text: "Reply with exactly: hello there", onKey: false)
            line(first.reply.lowercased().contains("hello there") && !first.paid, "Claude Code on the subscription answered: \(first.reply) \(first.notes)")
            let second = await app.selfTestClaude(directory: scratch, model: "claude-haiku-5-5", text: "Reply with exactly: hello there", onKey: true)
            line(second.reply.lowercased().contains("hello there") && second.paid, "Claude Code on the API key answered: \(second.reply); notes: \(second.notes)")
            // A session started outside the app (as a terminal would), then continued from the app.
            let outside = UUID().uuidString.lowercased()
            var done = false
            let turn = ClaudeTurn()
            turn.start(.init(directory: scratch, conversationID: outside, continues: false, model: "claude-haiku-5-5", effort: "low",
                             prompt: "Remember the word pineapple. Reply with only: ok", extraInstructions: nil, apiKey: nil)) { event in
                if case .finished = event { done = true }
            }
            for _ in 0..<900 where !done { try? await Task.sleep(nanoseconds: 100_000_000) }
            let continued = await app.selfTestContinue(outside, text: "Which word did I ask you to remember? Reply with only that word.")
            line(continued.listed && continued.earlier >= 2 && continued.reply.lowercased().contains("pineapple"),
                 "a session started outside the app was listed, showed its \(continued.earlier) earlier messages, and continued here: \(continued.reply)")
        } else {
            print("skip  live Claude Code messages (add --claude-live to send a few one-line messages)")
        }
        // Claude Code sessions started in a terminal.
        var begun = Date()
        let listed = await Task.detached { ClaudeHistory.recent() }.value
        line(!listed.isEmpty && listed.allSatisfy { !$0.title.isEmpty && FileManager.default.fileExists(atPath: $0.directory) },
             String(format: "found %d Claude Code sessions from outside the app in %.1fs", listed.count, Date().timeIntervalSince(begun)))
        if let biggest = listed.max(by: { ((try? FileManager.default.attributesOfItem(atPath: $0.file))?[.size] as? Int ?? 0) < ((try? FileManager.default.attributesOfItem(atPath: $1.file))?[.size] as? Int ?? 0) }) {
            let size = ((try? FileManager.default.attributesOfItem(atPath: biggest.file))?[.size] as? Int ?? 0) / 1_000_000
            begun = Date()
            let loaded = await Task.detached { ClaudeHistory.load(biggest.file) }.value
            let said = loaded.lines.filter { $0.role == "user" }.count
            let replies = loaded.lines.filter { $0.role == "assistant" }.count
            line(said > 0 && replies > 0 && loaded.model != nil,
                 String(format: "read the largest one (%d MB) in %.1fs: %d of your messages, %d replies shown, model %@", size, Date().timeIntervalSince(begun), said, replies, loaded.model ?? "unknown"))
        }
        if let named = listed.first(where: { $0.named }) {
            line(true, "a session with a name you gave it is listed under that name: \(named.title)")
        } else {
            print("note  none of your sessions has a given name yet (rename one with /rename in Claude Code to see it)")
        }
        await app.refreshTerminalSessions(force: true)
        if let one = app.sessions.first(where: { $0.isClaude }) {
            let before = one.title
            await app.rename(one.id, to: "Renamed in the self-check")
            let changed = app.sessions.first { $0.id == one.id }?.title == "Renamed in the self-check"
            app.forgetName(one.id)
            line(changed && app.sessions.first { $0.id == one.id }?.title == before, "renamed a Claude Code conversation and put the name back")
        }
        // The OpenCode side, on the throwaway conversation made during setup.
        if let scratch = app.sessions.first(where: { !$0.isClaude && $0.directory.contains("scratchpad/oc-test") }) {
            let before = scratch.title
            await app.rename(scratch.id, to: "Renamed in the self-check")
            let changed = app.sessions.first { $0.id == scratch.id }?.title == "Renamed in the self-check"
            await app.rename(scratch.id, to: before)
            line(changed && app.sessions.first { $0.id == scratch.id }?.title == before, "renamed an OpenCode conversation and put the name back (\(before))")
        }
        let tagged = app.sessions.filter(\.isClaude).count
        line(tagged >= listed.count && app.sessions.contains { !$0.isClaude }, "the conversation list holds \(tagged) Claude Code and \(app.sessions.count - tagged) OpenCode conversations")

        // A pretend Claude Code that says the limit is reached unless it is given an API key.
        let pretend = scratch + "/pretend-claude"
        let script = """
        #!/bin/sh
        read line
        if [ -z "$ANTHROPIC_API_KEY" ]; then
          echo '{"type":"system","subtype":"init","apiKeySource":"none"}'
          echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":4102444800,"rateLimitType":"five_hour"}}'
          echo '{"type":"result","subtype":"success","is_error":true,"result":"You have hit your session limit","total_cost_usd":0}'
        else
          echo '{"type":"system","subtype":"init","apiKeySource":"ANTHROPIC_API_KEY"}'
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"answered on the key"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"answered on the key","total_cost_usd":0.02}'
        fi
        """
        try? script.write(toFile: pretend, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: pretend)
        ClaudeTurn.binaryOverride = pretend
        AppState.savesFallbackMode = false
        let yourSetting = app.fallbackMode
        app.fallbackMode = "auto"
        let switched = await app.selfTestClaude(directory: scratch, model: "claude-haiku-5-5", text: "hi", onKey: false)
        line(switched.reply == "answered on the key" && switched.paid && switched.notes.contains { $0.contains("continuing on your API key") } && switched.notes.contains { $0.contains("cost about") },
             "limit reached (pretend): switched to the API key and said so; notes: \(switched.notes)")
        let stayed = await app.selfTestClaude(directory: scratch, model: "claude-haiku-5-5", text: "hi again", onKey: false)
        line(stayed.reply == "answered on the key" && stayed.paid, "while the limit lasts, the next message goes straight to the API key")
        ClaudeTurn.binaryOverride = nil

        app.selfTestForgetLimits()

        // The same, with a limit on one kind of model only, and the question asked first.
        let picky = scratch + "/pretend-picky"
        let pickyScript = """
        #!/bin/sh
        case "$*" in *haiku*) limited=1;; esac
        while read line; do
        case "$line" in *control_request*) continue;; esac
        if [ -n "$limited" ] && [ -z "$ANTHROPIC_API_KEY" ]; then
          echo '{"type":"system","subtype":"init","apiKeySource":"none"}'
          echo '{"type":"rate_limit_event","rate_limit_info":{"status":"rejected","resetsAt":4102444800}}'
          echo '{"type":"result","subtype":"success","is_error":true,"result":"your Haiku limit resets later. Switch to another model to continue.","total_cost_usd":0}'
        else
          who=subscription; [ -n "$ANTHROPIC_API_KEY" ] && who=key
          echo '{"type":"system","subtype":"init","apiKeySource":"none"}'
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"answered on the '$who'"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"ok","total_cost_usd":0.02}'
        fi
        done
        """
        try? pickyScript.write(toFile: picky, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: picky)
        ClaudeTurn.binaryOverride = picky
        app.fallbackMode = "ask"
        func finish(_ id: String) async { for _ in 0..<200 where app.busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) } }
        var asked = 0
        var offeredLimited = false
        var pick: ([ModelInfo]) -> AppState.LimitAnswer = { _ in .stop }
        app.selfTestLimitAnswer = { choices in
            asked += 1
            offeredLimited = choices.contains { $0.modelID.contains("haiku") }
            return pick(choices)
        }
        let halted = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
        await app.selfTestSay(halted, "hi"); await finish(halted)
        line(asked == 1 && app.selfTestReplies(halted).isEmpty && app.selfTestNotes(halted).contains { $0.contains("Nothing was sent on the API key") },
             "limit reached: it asks first, and stopping sends nothing on the API key")
        let sonnet = app.createClaudeConversation(directory: scratch, model: "claude-sonnet-5-6", effort: "low")
        await app.selfTestSay(sonnet, "hi"); await finish(sonnet)
        line(asked == 1 && app.selfTestReplies(sonnet) == ["answered on the subscription"], "a limit on one kind of model leaves the others on the subscription")
        let room = ModelInfo(json: ["id": "claude-opus-5-6", "providerID": "anthropic", "name": "Opus"])!
        pick = { _ in .model(room) }
        await app.selfTestSay(halted, "hi again"); await finish(halted)
        line(asked == 2 && !offeredLimited && app.selfTestReplies(halted) == ["answered on the subscription"] && app.selfTestModel(halted) == "claude-opus-5-6" && app.selfTestCosts(halted).onKey == nil,
             "choosing another model carries on with it on the subscription; the limited kind is not offered [asked \(asked), offered limited \(offeredLimited), replies \(app.selfTestReplies(halted)), model \(app.selfTestModel(halted) ?? "none"), on key \(app.selfTestCosts(halted).onKey ?? 0), notes \(app.selfTestNotes(halted))]")
        pick = { _ in .key }
        let paying = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
        await app.selfTestSay(paying, "hi"); await finish(paying)
        let askedForKey = asked
        line(asked == 3 && app.selfTestReplies(paying) == ["answered on the key"] && abs((app.selfTestCosts(paying).onKey ?? 0) - 0.02) < 0.0001,
             "the API key is used only after a yes, and what it cost is counted as billed [asked \(asked), offered limited \(offeredLimited), replies \(app.selfTestReplies(paying)), model \(app.selfTestModel(paying) ?? "none"), on key \(app.selfTestCosts(paying).onKey ?? 0), notes \(app.selfTestNotes(paying))]")
        pick = { _ in .stop }
        let another = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
        await app.selfTestSay(another, "hi"); await finish(another)
        line(asked == askedForKey + 1 && app.selfTestReplies(another).isEmpty, "a yes in one conversation does not cover another")
        for id in [halted, sonnet, paying, another] { app.selfTestForget(id) }
        app.selfTestLimitAnswer = nil
        app.selfTestForgetLimits()
        app.fallbackMode = yourSetting
        AppState.savesFallbackMode = true
        ClaudeTurn.binaryOverride = nil

        // Everyone is moved to "ask first" once, and a later choice is kept.
        if let store = UserDefaults(suiteName: "openbanter-selfcheck") {
            store.removePersistentDomain(forName: "openbanter-selfcheck")
            store.set("auto", forKey: "claude-fallback")
            let first = AppState.savedFallbackMode(store)
            store.set("auto", forKey: "claude-fallback")
            let later = AppState.savedFallbackMode(store)
            store.removePersistentDomain(forName: "openbanter-selfcheck")
            line(first == "ask" && later == "auto", "the setting starts at \"ask me first\", and your own later choice is kept")
        }

        // Continuing a conversation must not count its earlier cost again.
        var continued = RunningCost(continuingFrom: 176.72)
        let one1 = continued.reply(reportedTotal: 177.72), two2 = continued.reply(reportedTotal: 178.22)
        var restarted = RunningCost(continuingFrom: 10), unknown = RunningCost(continuingFrom: nil), brandNew = RunningCost()
        let zeroed = restarted.reply(reportedTotal: 2), blind = unknown.reply(reportedTotal: 50), start = brandNew.reply(reportedTotal: 0.5)
        line(abs((one1.reply ?? 0) - 1) < 0.001 && abs((two2.reply ?? 0) - 0.5) < 0.001 && abs(two2.total - 178.22) < 0.001
             && zeroed.reply == 2 && zeroed.total == 12 && blind.reply == nil && blind.total == 50 && start.reply == 0.5,
             "a continued conversation counts only what is new, never its earlier total again")
        let record = scratch + "/cost-record.jsonl"
        try? "{\"type\":\"cost-state\",\"totalCostUSD\":1.5}\n{\"type\":\"cost-state\",\"totalCostUSD\":2.5}\n{\"type\":\"user\"}\n".write(toFile: record, atomically: true, encoding: .utf8)
        line(ClaudeHistory.recordedCost(in: record) == 2.5, "Claude Code's own latest total is read from its record")
        let mixed = UsageInfo(cost: 176.72, billed: false, onKey: 0.9).costLines
        line(mixed.count == 2 && mixed[0].contains("Billed to your API key: about $0.90") && mixed[1].contains("not a bill"), "what is billed is shown apart from what the subscription covers")

        // One copy per conversation, however many messages are sent and however fast.
        // The stand-in notes every time it is started, and answers each message after a second.
        let launches = scratch + "/launches.txt"
        let steady = scratch + "/pretend-steady"
        let steadyScript = """
        #!/bin/sh
        echo "start $$ $*" >> '\(launches)'
        n=0
        while read line; do
          case "$line" in *control_request*) continue;; esac
          echo '{"type":"system","subtype":"init","apiKeySource":"none"}'
          sleep 1
          n=$((n+1))
          echo '{"type":"assistant","message":{"content":[{"type":"text","text":"reply '$n' from '$$'"}]}}'
          echo '{"type":"result","subtype":"success","is_error":false,"result":"ok","total_cost_usd":0}'
        done
        echo "end $$" >> '\(launches)'
        """
        try? steadyScript.write(toFile: steady, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: steady)
        ClaudeTurn.binaryOverride = steady
        func started() -> Int { ((try? String(contentsOfFile: launches, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.hasPrefix("start") }.count }
        func ended() -> Int { ((try? String(contentsOfFile: launches, encoding: .utf8)) ?? "").split(separator: "\n").filter { $0.hasPrefix("end") }.count }
        func alive() async -> Int {
            let found = try? await Tools.run("/usr/bin/pgrep", ["-f", steady], timeout: 10)
            return (found?.output ?? "").split(separator: "\n").count
        }
        func settle(_ id: String) async { for _ in 0..<200 where app.busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) } }
        let one = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
        // Five messages, each sent while the one before is still being answered.
        var most = 0
        for word in ["first", "second", "third", "fourth", "fifth"] {
            await app.selfTestSay(one, word)
            try? await Task.sleep(nanoseconds: 300_000_000)
            most = max(most, await alive())
        }
        await settle(one)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        await settle(one)
        let afterBurst = app.selfTestReplies(one)
        let samePid: Bool = Set(afterBurst.compactMap { $0.split(separator: " ").last }).count == 1
        line(started() == 1 && most == 1 && app.claudeStarts[one] == 1,
             "five messages sent on top of each other reached one copy of Claude Code: \(started()) started, never more than \(most) alive")
        line(afterBurst.count == 5 && samePid, "all five were answered, by that same copy (\(afterBurst.count) replies)")
        // Later messages, with it idle in between, still reach the same copy.
        await app.selfTestSay(one, "later")
        await settle(one)
        line(started() == 1 && app.selfTestIsRunning(one), "a message sent later reaches the copy that is already there; nothing new is started")
        // A change that needs a fresh start (another model) ends the old copy before the new one begins.
        app.selfTestSetModel(one, "claude-sonnet-5-6")
        await app.selfTestSay(one, "new model")
        let duringSwitch = await alive()
        await settle(one)
        line(started() == 2 && ended() == 1 && duringSwitch == 1, "changing the model ends the old copy first, then starts one: \(started()) started, \(ended()) ended, \(duringSwitch) alive")
        // The same change while it is busy does not replace it mid-work.
        await app.selfTestSay(one, "busy now")
        app.selfTestSetModel(one, "claude-haiku-5-5")
        await app.selfTestSay(one, "while busy")
        let whileBusy = await alive()
        await settle(one)
        try? await Task.sleep(nanoseconds: 1_300_000_000)
        await settle(one)
        line(started() == 2 && whileBusy == 1, "a message sent while it is working never starts a second copy, even after a settings change")
        // Left idle, the copy is let go; the next message starts it again, alone.
        AppState.idleSeconds = 1.5
        await app.selfTestSay(one, "then idle")
        await settle(one)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let goneWhenIdle: Bool = !app.selfTestIsRunning(one)
        let aliveWhenIdle = await alive()
        AppState.idleSeconds = 1800
        await app.selfTestSay(one, "back again")
        let afterReturn = await alive()
        await settle(one)
        line(goneWhenIdle && aliveWhenIdle == 0 && afterReturn == 1, "an idle copy is let go, and the next message starts exactly one again")
        // A copy that lingers after being let go (as a real one does over background work) is ended before another starts.
        let lingering = scratch + "/pretend-lingering"
        try? (steadyScript + "\nsleep 30\n").replacingOccurrences(of: "pretend-steady", with: "pretend-lingering").write(toFile: lingering, atomically: true, encoding: .utf8)
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lingering)
        ClaudeTurn.binaryOverride = lingering
        func lingerers() async -> Int {
            let found = try? await Tools.run("/usr/bin/pgrep", ["-f", lingering], timeout: 10)
            return (found?.output ?? "").split(separator: "\n").count
        }
        let slow = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
        AppState.idleSeconds = 1.5
        await app.selfTestSay(slow, "work, then linger")
        await settle(slow)
        try? await Task.sleep(nanoseconds: 3_000_000_000)
        let stillThere = await lingerers()
        AppState.idleSeconds = 1800
        await app.selfTestSay(slow, "are you alone")
        let afterNext = await lingerers()
        await settle(slow)
        line(stillThere == 1 && afterNext == 1 && app.claudeStarts[slow] == 2, "a copy that lingers after going idle is ended before the next one starts: \(stillThere) lingering, then \(afterNext) alive")
        app.selfTestForget(slow)
        ClaudeTurn.binaryOverride = steady

        // Two conversations each get their own, and deleting or quitting ends them.
        let two = app.createClaudeConversation(directory: scratch, model: "claude-haiku-5-5", effort: "low")
        await app.selfTestSay(two, "other conversation")
        let bothAlive = await alive()
        await settle(one); await settle(two)
        app.selfTestForget(two)
        try? await Task.sleep(nanoseconds: 600_000_000)
        let afterDelete = await alive()
        app.endAllCopies()
        try? await Task.sleep(nanoseconds: 600_000_000)
        let afterQuit = await alive()
        line(bothAlive == 2 && afterDelete == 1 && afterQuit == 0, "two conversations have one copy each; deleting one ends its copy, and quitting ends them all (\(bothAlive), \(afterDelete), \(afterQuit))")
        app.selfTestForget(one)
        ClaudeTurn.binaryOverride = nil
        // Telling this app's own copies from one open in a terminal.
        let ps = """
          101 /Users/x/.local/bin/claude -p --output-format stream-json --input-format stream-json --verbose --permission-prompt-tool stdio --model m --resume abc-123
          102 /Users/x/.local/bin/claude -p --output-format stream-json --input-format stream-json --permission-prompt-tool stdio --resume abc-123
          103 claude --resume abc-123
          104 /Users/x/.local/bin/claude -p --input-format stream-json --permission-prompt-tool stdio --resume other-999
          105 vim abc-123.txt
        """
        let found = ClaudeTurn.copies(of: "abc-123", in: ps, except: 101)
        line(found.leftovers == [102] && found.inTerminal, "leftover copies from an earlier run are told apart from the app's current one and from a terminal's")
        try? FileManager.default.removeItem(atPath: scratch)
    }

    /// Exercises the code panel against a throwaway project: tree, viewer, search, changes, and a failing run.
    @MainActor
    static func codePanel(_ line: (Bool, String) -> Void) async {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-selftest-project").path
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
        line(bench.tree.map(\.name).filter { $0 != ".git" } == ["pkg", "train.py"] && bench.tree.contains { $0.name == ".git" }, "file tree, hidden folders included: \(bench.tree.map(\.name))")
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

        bench.open("train.py")
        await bench.detectInterpreter()
        line(bench.interpreter != nil, "found a Python: \(bench.interpreter?.label ?? "none") at \(bench.interpreter?.path ?? "")")
        func settle(_ done: @escaping () -> Bool) async {
            for _ in 0..<150 where !done() { try? await Task.sleep(nanoseconds: 100_000_000) }
        }
        let script = Workbench.real(root + "/train.py")
        let model = Workbench.real(root + "/pkg/model.py")

        bench.start(script, debug: false)
        await settle { !bench.running }
        line(bench.exitCode == 1 && bench.output.contains("ZeroDivisionError"), "play button ran a failing script: exit code \(bench.exitCode.map(String.init) ?? "none"), saw ZeroDivisionError")
        line(bench.locations.first?.label == "model.py:3", "error locations found: \(bench.locations.map(\.label))")
        let request = bench.debugRequest() ?? ""
        line(request.contains("ZeroDivisionError") && request.contains("pkg/model.py:3") && request.contains("run-"),
             "fix request built (\(request.count) characters, full output saved to a file)")

        // A script that loops, to exercise the debugger.
        try? "import pkg.model\n\ntotal = 0\nfor i in range(3):\n    total += pkg.model.train(i + 1)\nprint('total', total)\n".write(toFile: script, atomically: true, encoding: .utf8)
        bench.toggleBreakpoint(model, line: 3)
        bench.start(script, debug: true)
        await settle { bench.runState == .paused }
        line(bench.runState == .paused && bench.stack.first?.line == 3 && bench.stack.first?.function == "train" && bench.stack.count == 2,
             "debug: paused at the breakpoint, \(bench.pauseNote); calls: \(bench.stack.map { "\($0.function):\($0.line)" })")
        line(bench.variables.first { $0.name == "steps" }?.value == "1", "debug: variables read: " + bench.variables.map { "\($0.name)=\($0.value)" }.joined(separator: ", "))
        line(bench.openFile?.path == model && bench.executionLine(in: model) == 3, "debug: the paused line is shown in pkg/model.py")
        bench.evaluate("100 / steps + 1")
        await settle { !bench.evaluations.isEmpty }
        line(bench.evaluations.last?.result == "101.0", "debug: tried an expression, got \(bench.evaluations.last?.result ?? "nothing")")
        bench.selectFrame(1)
        await settle { bench.variables.contains { $0.name == "total" } }
        line(bench.variables.contains { $0.name == "total" && $0.value == "0" } && bench.executionLine(in: script) == 5,
             "debug: looked at the caller, total=\(bench.variables.first { $0.name == "total" }?.value ?? "?") on line \(bench.executionLine(in: script) ?? 0)")
        func step(_ action: () -> Void) async {
            let before = bench.pauses
            action()
            await settle { bench.pauses > before || !bench.running }
        }
        await step { bench.stepOut() }
        line(bench.stack.first?.function == "<module>", "debug: step out returned to the caller at line \(bench.stack.first?.line ?? 0)")
        bench.toggleBreakpoint(model, line: 3)
        await step { bench.stepOver() }
        let afterOne = bench.stack.first?.line ?? 0
        await step { bench.stepOver() }
        line(bench.stack.first?.function == "<module>" && afterOne != bench.stack.first?.line,
             "debug: step over moved line by line: line \(afterOne), then line \(bench.stack.first?.line ?? 0)")
        if bench.stack.first?.line != 5 { await step { bench.stepOver() } }
        await step { bench.stepInto() }
        line(bench.stack.first?.function == "train", "debug: step into entered train with steps=\(bench.variables.first { $0.name == "steps" }?.value ?? "?")")
        bench.resume()
        await settle { !bench.running }
        line(bench.exitCode == 0 && bench.output.contains("total 183.3"), "debug: breakpoint removed, ran to the end: \(bench.output.trimmingCharacters(in: .whitespacesAndNewlines))")

        try? "import pkg.model\n\npkg.model.train(0)\n".write(toFile: script, atomically: true, encoding: .utf8)
        bench.clearBreakpoints()
        bench.start(script, debug: true)
        await settle { bench.runState == .paused }
        line(bench.pauseNote.contains("first line"), "debug: with no breakpoints it waits on the first line")
        await step { bench.resume() }
        line(bench.pauseNote.contains("ZeroDivisionError") && bench.stack.first?.line == 3 && bench.variables.contains { $0.name == "steps" && $0.value == "0" },
             "debug: \(bench.pauseNote), variables still readable")
        bench.stop()
        await settle { !bench.running }
        line(!bench.running, "debug: stop ends the session")
        bench.clearBreakpoints()

        try? "import time\ntime.sleep(30)\n".write(toFile: script, atomically: true, encoding: .utf8)
        bench.start(script, debug: false)
        try? await Task.sleep(nanoseconds: 700_000_000)
        bench.stop()
        await settle { !bench.running }
        line(!bench.running, "stop button ends a running program")

        // Environment chosen by a settings file.
        if let python = bench.interpreter?.path {
            _ = try? await Tools.run(python, ["-m", "venv", "--without-pip", root + "/.venv"])
            bench.open("train.py")
            await bench.detectInterpreter()
            line(bench.interpreter?.label.hasSuffix(".venv") == true && bench.interpreter?.isEnvironment == true, "a .venv folder in the project is picked up: \(bench.interpreter?.label ?? "none")")
            try? "import sys\nprint('prefix', sys.prefix)\n".write(toFile: script, atomically: true, encoding: .utf8)
            bench.start(script, debug: false)
            await settle { !bench.running }
            line(bench.output.contains("/.venv"), "the program ran inside that environment")
        }

        // A hidden folder created by something else (such as a new environment) shows up too.
        try? FileManager.default.createDirectory(atPath: root + "/.cache-test", withIntermediateDirectories: true)
        await settle { bench.tree.contains { $0.name == ".cache-test" } }
        line(bench.tree.contains { $0.name == ".cache-test" } && bench.tree.contains { $0.name == ".venv" }, "hidden folders such as .venv are listed, and new ones appear on their own")
        try? FileManager.default.removeItem(atPath: root + "/.cache-test")

        // A file created by something else shows up by itself.
        try? "x".write(toFile: root + "/appeared.txt", atomically: true, encoding: .utf8)
        await settle { bench.tree.contains { $0.name == "appeared.txt" } }
        line(bench.tree.contains { $0.name == "appeared.txt" }, "a file added outside the app appears in the list on its own")
        try? FileManager.default.removeItem(atPath: root + "/appeared.txt")
        await settle { !bench.tree.contains { $0.name == "appeared.txt" } }
        line(!bench.tree.contains { $0.name == "appeared.txt" }, "and disappears again when it is deleted")

        // A conversation opened on a folder of many projects: each file uses its own project.
        let inner = root + "/many/projA"
        try? FileManager.default.createDirectory(atPath: inner + "/src/.git".replacingOccurrences(of: "/src/.git", with: "/.git"), withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(atPath: inner + "/src", withIntermediateDirectories: true)
        try? "import os\nprint('cwd', os.getcwd())\n".write(toFile: inner + "/src/job.py", atomically: true, encoding: .utf8)
        let job = Workbench.real(inner + "/src/job.py")
        let found = Workbench.projectRoot(for: job)
        line(found == Workbench.real(inner), "project of many/projA/src/job.py is its own git folder: \(bench.relative(found))")
        bench.open(job)
        await bench.detectInterpreter()
        line(bench.interpreter?.isEnvironment == false, "the outer folder's .venv is not used for it: \(bench.interpreter?.label ?? "none")")
        let ask = bench.environmentRequest()
        line(ask.contains(found + "/.venv") && ask.contains(job), "environment request names that project's folder and the file")
        bench.start(job, debug: false)
        await settle { !bench.running }
        line(bench.output.contains("cwd " + found), "the file runs from its project's top folder")

        // Rendered file kinds.
        let markdown = Markdown.body("# Title\n\nSome **bold** and `code` and a [link](other.md).\n\n- one\n- two\n  - nested\n\n| a | b |\n|---|--:|\n| 1 | 2 |\n\n```python\nx = 1 < 2\n```\n")
        let wanted = ["<h1 id=\"title\">Title</h1>", "<strong>bold</strong>", "<code>code</code>", "<a href=\"other.md\">link</a>",
                      "<ul>", "<li>nested</li>", "<th>a</th>", "<td style=\"text-align:right\">2</td>", "x = 1 &lt; 2"]
        let missing = wanted.filter { !markdown.contains($0) }
        line(missing.isEmpty, "Markdown rendering" + (missing.isEmpty ? " (headings, bold, code, links, lists, tables)" : " is missing \(missing)"))
        let notebook = """
        {"cells":[{"cell_type":"markdown","source":["# Notes\\n","text"]},
        {"cell_type":"code","execution_count":2,"source":"print(1)","outputs":[
          {"output_type":"stream","name":"stdout","text":["1\\n"]},
          {"output_type":"display_data","data":{"image/png":"aGVsbG8=","text/plain":"<Figure>"}},
          {"output_type":"execute_result","data":{"text/html":"<table><tr><td>df</td></tr></table>"}},
          {"output_type":"error","ename":"ValueError","evalue":"bad","traceback":["\\u001b[31mValueError\\u001b[0m: bad"]}]}],
        "metadata":{},"nbformat":4,"nbformat_minor":5}
        """
        try? notebook.write(toFile: root + "/n.ipynb", atomically: true, encoding: .utf8)
        bench.open("n.ipynb")
        var shown = ""
        if case .web(let html, _) = bench.openFile?.preview { shown = html }
        let parts = ["<h1 id=\"notes\">Notes</h1>", "[2]", "print(1)", "data:image/png;base64,aGVsbG8=", "<td>df</td>", "ValueError: bad"]
        let absent = parts.filter { !shown.contains($0) }
        line(absent.isEmpty && !shown.contains("[31m"), "notebook rendering" + (absent.isEmpty ? " (text, code, printed output, picture, table, error)" : " is missing \(absent)"))
        try? "name,score\n\"Smith, J\",3\nLee,4\n".write(toFile: root + "/d.csv", atomically: true, encoding: .utf8)
        bench.open("d.csv")
        if case .web(let html, _) = bench.openFile?.preview {
            line(html.contains("2 rows, 2 columns") && html.contains("<td>Smith, J</td>"), "table rendering for csv files")
        } else {
            line(false, "table rendering for csv files")
        }
        try? "%PDF-1.4".write(toFile: root + "/p.pdf", atomically: true, encoding: .utf8)
        try? "<h1>x</h1>".write(toFile: root + "/w.html", atomically: true, encoding: .utf8)
        try? Data([0x89, 0x50, 0x4E, 0x47]).write(to: URL(fileURLWithPath: root + "/i.png"))
        bench.open("p.pdf")
        let pdf = bench.openFile?.preview == .pdf
        bench.open("w.html")
        let web = bench.openFile?.preview == .page
        bench.open("i.png")
        let picture = bench.openFile?.preview == .quickLook
        line(pdf && web && picture, "PDF, web page and picture files go to their viewers")
        try? FileManager.default.removeItem(atPath: root)
    }

    /// Checks for the parts that make the app work straight from a download.
    @MainActor
    static func setupChecks(_ line: (Bool, String) -> Void) async {
        let settings = VoiceSettings.load()
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-setup-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // The Mac's own voice, written to a file and fed back through speech-to-text.
        let spokenFile = scratch.appendingPathComponent("mac-voice.wav")
        var wrote = await Speaker.writeSystemVoice("The build finished and all tests passed.", language: settings.language, to: spokenFile)
        var how = "the app's own way"
        if !wrote {
            // Without a window the system voice may not answer the app; the `say` command uses the same voices.
            _ = try? await Tools.run("/usr/bin/say", ["-o", spokenFile.path, "--data-format=LEI16@16000", "The build finished and all tests passed."], timeout: 20)
            wrote = FileManager.default.fileExists(atPath: spokenFile.path)
            how = "through the say command; the app's own way did not answer without a window"
        }
        let voiceName = Speaker.systemVoice(language: settings.language)?.name ?? "none"
        line(wrote, "this Mac's own voice (\(voiceName)) made speech without the voice service (\(how))")
        if wrote, SpeechModel.isReady {
            let heard = (try? await Transcriber.transcribe(spokenFile, settings: settings)) ?? ""
            line(heard.lowercased().contains("tests passed"), "speech-to-text understood the Mac's voice: \(heard)")
        }

        line(LocalModel.spokenVersion(of: "```\ncode only\n```") == "The code is on screen.", "a reply that is only code gets a plain spoken line")

        let ready = await LocalModel.isReady(settings: settings)
        // Knowing when someone has finished talking.
        var noHelperFirst = settings
        noHelperFirst.llmEndpoint = "http://127.0.0.1:9/v1"
        let hanging = await LocalModel.soundsFinished("So what I want you to do is", settings: settings)
        let comma = await LocalModel.soundsFinished("Open the config file,", settings: settings)
        let question = await LocalModel.soundsFinished("Can you open the config file and check the retry flag?", settings: noHelperFirst)
        line(hanging == false && comma == false && question == true, "a sentence left hanging, and a plain question, are recognised without asking any model")
        if ready {
            var start = Date()
            let whole = await LocalModel.soundsFinished("Looks good, ship it", settings: settings)
            let wholeTime = Date().timeIntervalSince(start)
            start = Date()
            let partial = await LocalModel.soundsFinished("I was thinking that maybe we could change the way the", settings: settings)
            let midway = await LocalModel.soundsFinished("Can you look at the function that handles", settings: settings)
            line(whole == true, String(format: "the helper says a complete request is finished (%.2fs)", wholeTime))
            line(partial == false && midway == false, "the helper says a half-said sentence is not finished: \(String(describing: partial)), \(String(describing: midway))")
        }
        var noHelper = settings
        noHelper.llmEndpoint = "http://127.0.0.1:9/v1"
        let unknown = await LocalModel.soundsFinished("Delete the old migration files", settings: noHelper)
        line(unknown == nil, "without the helper the app cannot tell, so it waits for the full pause")

        final class Heard { var pauses: [Int] = []; var finished = 0 }
        let got = Heard()
        let recorder = Recorder()
        recorder.startWithoutMicrophone(pauseSeconds: 5, checkAfter: 0.9) { event in
            if case .paused(let id, _) = event { got.pauses.append(id) }
            if case .finished = event { got.finished += 1 }
        }
        let loudSound = (0..<1600).map { Float(sin(Double($0) * 0.3)) * 0.2 }
        let quiet = [Float](repeating: 0, count: 1600)
        func play(_ sound: [Float], tenths: Int) { for _ in 0..<tenths { recorder.feed(sound) } }
        play(loudSound, tenths: 10); play(quiet, tenths: 11)
        try? await Task.sleep(nanoseconds: 150_000_000)
        let firstPause = got.pauses
        play(loudSound, tenths: 5)
        let stale = recorder.finishIfStillPaused(0)
        play(quiet, tenths: 11)
        try? await Task.sleep(nanoseconds: 150_000_000)
        let secondPause = got.pauses
        let ended = recorder.finishIfStillPaused(1)
        try? await Task.sleep(nanoseconds: 300_000_000)
        line(firstPause == [0] && secondPause == [0, 1], "listening notices each short pause once: \(secondPause)")
        line(!stale && ended && got.finished == 1, "a turn is ended early only if the person has not started talking again")
        let plain = Recorder()
        got.pauses = []; got.finished = 0
        plain.startWithoutMicrophone(pauseSeconds: 2, checkAfter: nil) { event in
            if case .paused(let id, _) = event { got.pauses.append(id) }
            if case .finished = event { got.finished += 1 }
        }
        for _ in 0..<10 { plain.feed(loudSound) }
        for _ in 0..<21 { plain.feed(quiet) }
        try? await Task.sleep(nanoseconds: 300_000_000)
        line(got.pauses.isEmpty && got.finished == 1, "with the option off, nothing changes: the turn ends after the chosen pause")

        var absent = settings
        absent.llmModel = "no-such-model-for-openbanter"
        let notReady = await LocalModel.isReady(settings: absent)
        line(!notReady, "helper model check: \(settings.llmModel) is \(ready ? "ready" : "not installed"); a made-up model is reported missing")

        let setup = Setup()
        await setup.refresh()
        let names = Assistant.allCases.map { "\($0.name) \(setup.found[$0] != nil ? "yes" : "no")" }.joined(separator: ", ")
        line(setup.found[.openCode] != nil, "assistants found on this Mac: \(names)")
        line(setup.naturalVoice || true, "replies will be spoken with \(setup.naturalVoice ? "the natural voice service" : "this Mac's own voice")")

        // A folder the account cannot write to, the way an old sudo install leaves one behind.
        let fakeHome = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-home-\(UUID().uuidString)").path
        let lockedFolder = fakeHome + "/.local/state"
        try? FileManager.default.createDirectory(atPath: lockedFolder, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o555], ofItemAtPath: lockedFolder)
        let claudeSaid = "✘ Couldn't install Claude Code\n\nEACCES: permission denied, mkdir '\(lockedFolder)/claude'\n\nTry running with --force"
        let openCodeSaid = "Error: EACCES: permission denied, mkdir '\(lockedFolder)/opencode'"
        let outside = "EACCES: permission denied, mkdir '/usr/local/thing'"
        line(Setup.blockedFolder(in: claudeSaid, home: fakeHome) == lockedFolder && Setup.blockedFolder(in: openCodeSaid, home: fakeHome) == lockedFolder,
             "a \"permission denied\" from Claude Code's installer or from OpenCode is traced to the folder that is locked")
        line(Setup.blockedFolder(in: outside, home: fakeHome) == nil && Setup.blockedFolder(in: "all fine", home: fakeHome) == nil,
             "errors about folders outside the home folder, or no error, are left alone")
        line(Setup.firstBlocked(among: Setup.usualFolders(home: fakeHome)) == lockedFolder, "a locked folder is noticed at start, before anything fails")
        let fix: String = Setup.fixCommand(for: lockedFolder)
        let fixLooksRight: Bool = fix.hasPrefix("sudo chown -R") && fix.contains(lockedFolder)
        line(fixLooksRight, "the fix is offered as a command that can be copied")
        try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: lockedFolder)
        line(Setup.blockedFolder(in: claudeSaid, home: fakeHome) == nil && Setup.firstBlocked(among: Setup.usualFolders(home: fakeHome)) == nil,
             "once the folder is writable again, the warning goes away")
        try? FileManager.default.removeItem(atPath: fakeHome)
        line(Setup.firstBlocked(among: Setup.usualFolders()) == nil, "no locked folders on this Mac")
        let broad: Bool = AppState.isTooBroad("/Users/someone", home: "/Users/someone") && AppState.isTooBroad("/Users/someone/", home: "/Users/someone")
            && AppState.isTooBroad("/Users", home: "/Users/someone") && AppState.isTooBroad("/", home: "/Users/someone")
        let narrow: Bool = !AppState.isTooBroad("/Users/someone/Repos/app", home: "/Users/someone") && !AppState.isTooBroad("/Users/someone-else", home: "/Users/someone")
            && !AppState.isTooBroad("/Volumes/Work/app", home: "/Users/someone")
        line(broad && narrow, "choosing the whole home folder (or above it) for a conversation is flagged; a project folder is not")
        let plist = Bundle.main.infoDictionary ?? [:]
        let explained = ["NSDesktopFolderUsageDescription", "NSDocumentsFolderUsageDescription", "NSDownloadsFolderUsageDescription", "NSAppleMusicUsageDescription", "NSPhotoLibraryUsageDescription"]
            .allSatisfy { (plist[$0] as? String)?.contains("folder you chose") == true }
        line(explained, "macOS permission prompts for Desktop, Documents, Downloads, Music and Photos carry a reason")

        let good = await setup.runInstaller(named: "Stand-in", command: "echo fetching; echo done")
        line(good == 0 && setup.installLog.contains("fetching") && setup.installLog.contains("done") && setup.installing == nil,
             "an installer's output is collected and shown")
        let bad = await setup.runInstaller(named: "Stand-in", command: "echo broken >&2; exit 3")
        line(bad == 3 && setup.installLog.contains("broken"), "a failing installer is reported as failed")

        // The downloader: a good file is kept, a file that does not match is thrown away.
        let source = scratch.appendingPathComponent("source.bin")
        try? Data(repeating: 7, count: 300_000).write(to: source)
        let hash = Downloader.sha256(of: source) ?? ""
        let kept = scratch.appendingPathComponent("models/kept.bin").path
        let ok = await setup.downloadSpeechModel(from: source, to: kept, sha256: hash)
        line(ok && FileManager.default.fileExists(atPath: kept), "a download that matches its fingerprint is kept")
        let refused = scratch.appendingPathComponent("models/refused.bin").path
        let wrong = await setup.downloadSpeechModel(from: source, to: refused, sha256: String(repeating: "0", count: 64))
        line(!wrong && !FileManager.default.fileExists(atPath: refused) && setup.speechModelProblem != nil,
             "a download that does not match is thrown away")

        // Pictures and files in a message. A private clipboard is used, so yours is not touched.
        let board = NSPasteboard(name: NSPasteboard.Name("openbanter-selftest-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        let picture = NSImage(size: NSSize(width: 40, height: 20), flipped: false) { rect in
            NSColor.orange.setFill(); rect.fill(); return true
        }
        board.clearContents()
        board.setData(picture.tiffRepresentation, forType: .tiff)
        let pasted = Attachment.fromPasteboard(board)
        line(pasted.count == 1 && pasted[0].isPicture && pasted[0].url.pathExtension == "png" && FileManager.default.fileExists(atPath: pasted[0].url.path),
             "a copied picture (like a screenshot) becomes an attachment saved as a PNG file")
        let noteFile = scratch.appendingPathComponent("note.txt")
        try? "The secret word is MARMALADE.".write(to: noteFile, atomically: true, encoding: .utf8)
        board.clearContents()
        board.writeObjects([noteFile as NSURL])
        let copiedFile = Attachment.fromPasteboard(board)
        line(copiedFile.count == 1 && !copiedFile[0].isPicture && copiedFile[0].url.path == noteFile.path, "a copied file becomes an attachment that points at the file itself")
        board.clearContents()
        board.setString("just words", forType: .string)
        line(Attachment.fromPasteboard(board).isEmpty, "copied text is left alone, to be pasted as text")
        let blocks = ClaudeTurn.content(text: "look", attachments: pasted.map(\.url) + [noteFile])
        let hasPicture = blocks.contains { ($0["type"] as? String) == "image" && (($0["source"] as? [String: Any])?["media_type"] as? String) == "image/png" }
        let words = blocks.last?["text"] as? String ?? ""
        line(blocks.count == 2 && hasPicture && words.contains(noteFile.path), "for Claude Code, pictures go in the message and other files are named for it to open")
        let fromOpenCode = ChatItem.items(fromMessage: ["id": "m1", "type": "user", "text": "", "files": [["name": "shot.png"]]])
        line(fromOpenCode.first?.attachments == ["shot.png"], "a sent message shows the names of its attachments")
        for item in pasted { try? FileManager.default.removeItem(at: item.url.deletingLastPathComponent()) }

        if CommandLine.arguments.contains("--attach-live") {
            // A real picture with words in it, sent through each assistant. Costs a few cents.
            let wordsPicture = scratch.appendingPathComponent("words.png")
            let drawn = NSImage(size: NSSize(width: 640, height: 200), flipped: false) { rect in
                NSColor.white.setFill(); rect.fill()
                ("PINEAPPLE 42" as NSString).draw(at: NSPoint(x: 40, y: 60), withAttributes: [.font: NSFont.boldSystemFont(ofSize: 72), .foregroundColor: NSColor.black])
                return true
            }
            if let tiff = drawn.tiffRepresentation, let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) { try? png.write(to: wordsPicture) }
            let ask = "Two files are attached. Reply with only: the secret word from the text file, then the words shown in the picture."
            let live = AppState()
            let saved = live.useClaudeCode
            live.useClaudeCode = true
            await live.start()
            let viaClaude = await live.selfTestClaude(directory: scratch.path, model: "claude-haiku-5-5", text: ask, onKey: false, files: [noteFile, wordsPicture])
            line(viaClaude.reply.uppercased().contains("MARMALADE") && viaClaude.reply.uppercased().contains("PINEAPPLE"),
                 "Claude Code read an attached text file and picture: \(viaClaude.reply) \(viaClaude.notes)")
            live.useClaudeCode = false
            await live.newConversation(in: scratch.path)
            if let id = live.selectedID {
                live.attach([noteFile, wordsPicture])
                await live.send(ask)
                for _ in 0..<600 where live.busy.contains(id) { try? await Task.sleep(nanoseconds: 200_000_000) }
                await live.reloadMessages()
                let reply = live.items.filter { $0.role == .assistant }.map(\.text).joined(separator: " ")
                let shown = live.items.first { $0.role == .user }?.attachments ?? []
                line(reply.uppercased().contains("MARMALADE") && reply.uppercased().contains("PINEAPPLE") && shown == ["note.txt", "words.png"],
                     "OpenCode read an attached text file and picture: \(reply); shown as \(shown)")
                await live.delete(id)
            }
            live.useClaudeCode = saved
        }

        await controlChecks(line, scratch: scratch)

        // A new conversation in a chosen folder shows that folder's files; then it can be re-pointed and deleted.
        let project = scratch.appendingPathComponent("project")
        let other = scratch.appendingPathComponent("other")
        try? FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        try? FileManager.default.createDirectory(at: other, withIntermediateDirectories: true)
        try? "print('hi')".write(to: project.appendingPathComponent("hello.py"), atomically: true, encoding: .utf8)
        try? "x".write(to: other.appendingPathComponent("notes.txt"), atomically: true, encoding: .utf8)
        let state = AppState()
        let before = state.useClaudeCode
        state.useClaudeCode = false
        await state.start()
        let idsBefore = Set(state.sessions.map(\.id))
        await state.newConversation(in: project.path)
        try? await Task.sleep(nanoseconds: 1_500_000_000)
        let made = state.selectedID
        let listed = state.workbench.tree.map(\.name)
        line(made.map { id in !idsBefore.contains(id) && state.sessions.filter { $0.id == id }.count == 1 } == true && listed.contains("hello.py"),
             "a new conversation in a chosen folder shows that folder's files: \(listed)")
        if let made {
            state.setFilesFolder(made, to: other.path)
            try? await Task.sleep(nanoseconds: 800_000_000)
            let shown = state.workbench.tree.map(\.name)
            let stillWorksIn = state.selected?.directory ?? ""
            line(shown.contains("notes.txt") && Workbench.real(stillWorksIn) == Workbench.real(project.path)
                 && state.folder(for: made) == other.path && AppState.folderNote(other.path).contains(other.path),
                 "a conversation can be pointed at another folder: Files shows it, its label names it, and the assistant is told to work there")
            state.setFilesFolder(made, to: nil)
            line(state.folder(for: made) == state.selected?.directory, "and it can be sent back to the folder it started in")
            await state.delete(made)
            try? await Task.sleep(nanoseconds: 800_000_000)
            await state.refreshSessions()
            line(!state.sessions.contains { $0.id == made },
                 "deleting a conversation removes it, from OpenCode too")
        }
        state.useClaudeCode = before

        if CommandLine.arguments.contains("--download-live") {
            let start = Date()
            let target = scratch.appendingPathComponent("live/\(SpeechModel.fileName)").path
            let fetched = await setup.downloadSpeechModel(to: target)
            let size = (try? FileManager.default.attributesOfItem(atPath: target)[.size] as? Int64) ?? 0
            line(fetched && size == SpeechModel.bytes, String(format: "real speech model downloaded and verified: %d MB in %.0fs", Int(size / 1_000_000), Date().timeIntervalSince(start)))
        }
        if CommandLine.arguments.contains("--helper-live") {
            await setup.installHelper()
            line(setup.helperReady, "helper install ran to the end: \(setup.helperStatus ?? "ready")")
        }
    }

    /// The `ob` command end to end: the real script, over the real local door, driving the debugger and the browser.
    @MainActor
    static func controlChecks(_ line: (Bool, String) -> Void, scratch: URL) async {
        let site = scratch.appendingPathComponent("site")
        try? FileManager.default.createDirectory(at: site, withIntermediateDirectories: true)
        try? "def add(a, b):\n    return a + b\n\ntotal = 1234\nfor i in range(3):\n    total = add(total, i + 1)\nprint('total', total)\n"
            .write(to: site.appendingPathComponent("loop.py"), atomically: true, encoding: .utf8)
        try? """
        <!doctype html><html><head><title>Test page</title></head><body>
        <h1 id="out">waiting</h1>
        <input id="name" name="name" placeholder="Your name">
        <button onclick="document.getElementById('out').textContent = 'pressed-7781 ' + document.getElementById('name').value">Press me</button>
        <script>console.error("deliberate problem 42");</script>
        </body></html>
        """.write(to: site.appendingPathComponent("page.html"), atomically: true, encoding: .utf8)

        let app = AppState()
        app.workbench.setRoot(site.path)
        app.startControl()
        for _ in 0..<50 where !FileManager.default.fileExists(atPath: ControlServer.command) { try? await Task.sleep(nanoseconds: 100_000_000) }
        line(FileManager.default.isExecutableFile(atPath: ControlServer.command), "the ob command was written for assistants to use")
        func ob(_ arguments: String) async -> String {
            let result = try? await Tools.run("/bin/sh", ["-c", "cd '\(site.path)' && '\(ControlServer.command)' \(arguments)"], timeout: 150)
            return (result?.output ?? "") + (result?.errorOutput ?? "")
        }
        let help = await ob("help")
        line(help.contains("ob debug start") && help.contains("ob browser open"), "ob help lists the debugger and browser commands")
        let details = (try? Data(contentsOf: ControlServer.folder.appendingPathComponent("control.json"))).flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
        if let port = details?["port"] as? Int {
            let stranger = try? await Tools.run("/usr/bin/curl", ["-s", "-o", "/dev/null", "-w", "%{http_code}", "-H", "X-OpenBanter-Token: wrong", "--data-urlencode", "a=help", "http://127.0.0.1:\(port)/"], timeout: 20)
            line(stranger?.output == "403", "a request without the right pass is refused")
        }

        // Debugger, driven the way an assistant would.
        let set = await ob("debug break loop.py:6")
        let paused = await ob("debug start loop.py")
        let onBlank = await ob("debug break loop.py:3")
        let pastEnd = await ob("debug break loop.py:40")
        try? "# only a note\nx = 1\n".write(to: site.appendingPathComponent("note.py"), atomically: true, encoding: .utf8)
        let onComment = await ob("debug break note.py:1")
        let listed = await ob("debug breaks")
        line(onBlank.contains("No breakpoint set") && onBlank.contains("next line with code is 4") && pastEnd.contains("only 7 lines")
             && onComment.contains("a comment") && !listed.contains("loop.py:3") && !listed.contains("note.py"),
             "a breakpoint on an empty line, a comment, or past the end of the file is refused with the reason")
        line(set.contains("Breakpoint set at loop.py:6") && paused.contains("Paused at a breakpoint") && paused.contains("total: int") && paused.contains("1234"),
             "ob set a breakpoint and started the debugger; it paused with total = 1234")
        let sum = await ob("debug eval 'total + 1'")
        line(sum.contains("1235"), "ob evaluated an expression at the paused line: \(sum.trimmingCharacters(in: .whitespacesAndNewlines))")
        let inside = await ob("debug into")
        line(inside.contains("add") && inside.contains("a: int"), "ob stepped into the function and saw its variables")
        _ = await ob("debug out")
        _ = await ob("debug clear")
        let ended = await ob("debug continue")
        line(ended.contains("exit code 0") && ended.contains("total 1240"), "ob ran it to the end and read the output")

        // The same debugger by short spoken commands.
        app.workbench.open(site.appendingPathComponent("loop.py").path)
        let none = await app.quickCommand("what does this function do")
        let mark = await app.quickCommand("put a breakpoint on line 6")
        let begun = await app.quickCommand("debug it")
        let next = await app.quickCommand("next")
        let unmark = await app.quickCommand("remove the breakpoint on line 6")
        let rest = await app.quickCommand("continue")
        line(none == nil && mark == "Breakpoint on line 6." && begun == "Line 6." && next == "Line 5." && unmark == "Breakpoint removed from line 6." && rest == "The program finished.",
             "spoken quick commands: \(mark ?? "-") / \(begun ?? "-") / \(next ?? "-") / \(unmark ?? "-") / \(rest ?? "-"); an ordinary sentence is left for the assistant")

        // Browser.
        let opened = await ob("browser open page.html")
        line(opened.contains("Page: Test page") && opened.contains("deliberate problem 42"), "ob opened a page and reported its title and its console error: \(opened.replacingOccurrences(of: "\n", with: " | ").prefix(200))")
        let items = await ob("browser elements")
        _ = await ob("browser type '#name' Ada")
        let clicked = await ob("browser click 'text=Press me'")
        let words = await ob("browser text")
        line(items.contains("Press me") && clicked.contains("Clicked <button>") && words.contains("pressed-7781 Ada"),
             "ob listed the page's controls, typed into a field and clicked a button; the page now says: \(words.split(separator: "\n").first.map(String.init) ?? "")")
        let ghostClick = await ob("browser click 'text=No such button anywhere'")
        let ghostType = await ob("browser type '#nope' hello")
        let ghostWait = await ob("browser wait '#never-appears' 1")
        let ghostHtml = await ob("browser html '#nope'")
        let realWait = await ob("browser wait '#out' 2")
        line(ghostClick.contains("Nothing matches") && !ghostClick.contains("Clicked") && ghostType.contains("Nothing matches")
             && ghostWait.contains("did not appear") && ghostHtml.contains("Nothing matches") && realWait.contains("It is there"),
             "clicking, typing into or waiting for something that is not on the page says so: \(ghostClick.prefix(60)) / \(ghostWait.prefix(60))")
        let broken = await ob("browser open http://127.0.0.1:9/")
        line(broken.contains("Could not load http://127.0.0.1:9/") && !broken.contains("Test page") && !broken.contains("page.html"),
             "a page that fails to load is reported without the previous page's name: \(broken.replacingOccurrences(of: "\n", with: " | ").prefix(160))")
        _ = await ob("browser open page.html")
        let value = await ob("browser eval 'document.title.length'")
        line(value.trimmingCharacters(in: .whitespacesAndNewlines) == "9", "ob ran code in the page")
        let shot = await ob("browser screenshot")
        let file = shot.split(separator: "\n").last.map(String.init) ?? ""
        let size = ((try? FileManager.default.attributesOfItem(atPath: file))?[.size] as? Int) ?? 0
        line(size > 1000, "ob saved a picture of the page (\(size / 1000) KB)")
        if size > 0 { try? FileManager.default.removeItem(atPath: file) }
        line(BrowserModel.url(from: "localhost:3000", relativeTo: "")?.absoluteString == "http://localhost:3000"
             && BrowserModel.url(from: "example.com/a", relativeTo: "")?.absoluteString == "https://example.com/a"
             && BrowserModel.url(from: "page.html", relativeTo: site.path)?.isFileURL == true
             && BrowserModel.url(from: "two words", relativeTo: "") == nil, "the address bar understands local servers, sites and files")
        app.assistantControl = false
        let refused = await ob("debug status")
        app.assistantControl = true
        line(refused.contains("turned off"), "with the setting off, ob does nothing")

        if CommandLine.arguments.contains("--agent-live") {
            // Real assistants, told only what the app tells them, asked in plain words.
            let saved = app.useClaudeCode
            app.useClaudeCode = true
            await app.start()
            let viaClaude = await app.selfTestClaude(directory: site.path, model: "claude-haiku-5-5",
                text: "Put a breakpoint on line 6 of loop.py, start it under the debugger, and tell me the value of total at the first pause. Reply with only the number.", onKey: false)
            line(viaClaude.reply.contains("1234"), "Claude Code drove the debugger from a plain request: \(viaClaude.reply) \(viaClaude.notes.suffix(3))")
            if app.workbench.running { app.workbench.stop(); try? await Task.sleep(nanoseconds: 1_500_000_000) }
            let page = await app.selfTestClaude(directory: site.path, model: "claude-haiku-5-5",
                text: "Open page.html in the app's browser, type Zoe into the name field, press the button, and reply with only the text the heading shows afterwards.", onKey: false)
            line(page.reply.contains("pressed-7781 Zoe"), "Claude Code operated the browser from a plain request: \(page.reply) \(page.notes.suffix(3))")
            let elsewhere = scratch.appendingPathComponent("moved-to")
            try? FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
            _ = await app.selfTestClaude(directory: site.path, model: "claude-haiku-5-5",
                text: "Create a file named landed.txt containing the word hello. Reply with only: done", onKey: false, movedTo: elsewhere.path)
            line(FileManager.default.fileExists(atPath: elsewhere.appendingPathComponent("landed.txt").path)
                 && !FileManager.default.fileExists(atPath: site.appendingPathComponent("landed.txt").path),
                 "after a conversation is pointed at another folder, Claude Code creates new files there")
            app.useClaudeCode = false
            await app.newConversation(in: site.path)
            if let id = app.selectedID {
                await app.send("Put a breakpoint on line 6 of loop.py, start it under the debugger, and tell me the value of total at the first pause. Reply with only the number.")
                for _ in 0..<900 where app.busy.contains(id) && app.permission == nil { try? await Task.sleep(nanoseconds: 200_000_000) }
                if let ask = app.permission { print("note  OpenCode asked permission first (\(ask.id.prefix(6)))") }
                await app.reloadMessages()
                let reply = app.items.filter { $0.role == .assistant }.map(\.text).joined(separator: " ")
                line(reply.contains("1234"), "OpenCode drove the debugger from a plain request: \(reply.prefix(200))")
                if app.workbench.running { app.workbench.stop() }
                await app.delete(id)
            }
            app.useClaudeCode = saved
        }
        app.control?.stop()
    }
}
