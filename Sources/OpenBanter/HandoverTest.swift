import Foundation

extension SelfTest {
    /// Same numbers every run, so a failure can be repeated.
    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E3779B97F4A7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
            z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
            return z ^ (z >> 31)
        }
    }

    private static let vocabulary = "the model keeps every decision we made about parser folder because tests failed when config changed and then server restarted with new settings so please check again before you continue".split(separator: " ").map(String.init)

    private static func prose(_ words: Int, _ dice: inout Dice) -> String {
        (0..<words).map { ($0 > 0 && $0 % 14 == 0 ? "\n" : "") + vocabulary.randomElement(using: &dice)! }.joined(separator: " ")
    }

    /// Carrying a conversation over, without any real model.
    @MainActor
    static func handover(_ line: (Bool, String) -> Void) async {
        var dice = Dice(state: 7)
        // Measuring. The first two are the extremes real models were measured at (0.67 and 0.24 tokens a character).
        let digits = (0..<200).map { _ in (0..<64).map { _ in "0123456789abcdef".randomElement(using: &dice)!.description }.joined() }.joined(separator: "\n")
        let hexRate = Double(Handover.tokens(digits)) / Double(digits.utf8.count)
        let writing = prose(3000, &dice)
        let proseRate = Double(Handover.tokens(writing)) / Double(writing.utf8.count)
        line(hexRate > 0.62 && hexRate < 0.85 && proseRate > 0.15 && proseRate < 0.32, String(format: "text is measured by its kind: %.2f tokens a character for digits, %.2f for writing", hexRate, proseRate))
        line(Handover.withoutKeys("use sk-ant-api03-AbCdEfGhIjKlMnOpQrStUvWx and carry on") == "use [key removed] and carry on" && Handover.withoutKeys("task-based risk-free-and-long-hyphenated-words") == "task-based risk-free-and-long-hyphenated-words",
             "API keys are taken out before a conversation goes to another company")

        // A model that always writes somewhat more than asked, as real ones do.
        let wordy: @Sendable (String, Int) async throws -> String = { piece, words in Array(repeating: "kept", count: min(Int(Double(words) * 3.5), piece.utf8.count / 8)).joined(separator: " ") }
        // Fitting, against models that misbehave in every way: too long, too short, empty, failing, or repeating the text.
        let habits: [(String, @Sendable (String, Int) async throws -> String)] = [
            ("obedient", { _, words in Array(repeating: "kept", count: words).joined(separator: " ") }),
            ("ten times too long", { _, words in Array(repeating: "kept", count: words * 10).joined(separator: " ") }),
            ("far too short", { _, _ in "Something was done." }),
            ("silent", { _, _ in "" }),
            ("echoing", { piece, _ in piece }),
            ("failing half the time", { piece, words in
                if piece.utf8.count % 2 == 0 { throw Handover.Problem.nothing }
                return Array(repeating: "kept", count: words * 2).joined(separator: " ")
            }),
        ]
        var tried = 0, refused = 0
        var wrong: [String] = []
        var filled: [Double] = []
        await withTaskGroup(of: (String?, Bool, Double?).self) { group in
            for round in 0..<60 {
                var items: [Handover.Item] = []
                for n in 0..<Int.random(in: 3...120, using: &dice) {
                    let kind: Handover.Item.Kind = [.person, .assistant, .tool].randomElement(using: &dice)!
                    let size = Int.random(in: 0..<20, using: &dice) == 0 ? Int.random(in: 5_000...30_000, using: &dice) : Int.random(in: 3...400, using: &dice)
                    let body = Int.random(in: 0..<12, using: &dice) == 0 ? String(digits.replacingOccurrences(of: "\n", with: "").prefix(size * 2)) : prose(size, &dice)
                    items.append(.init(id: "\(n)", date: Date(timeIntervalSince1970: Double(n)), kind: kind, text: "[item \(n)] " + body, full: kind == .tool ? "[item \(n)] " + body + body : nil))
                }
                let room = [2_000, 6_000, 20_000, 60_000, 150_000].randomElement(using: &dice)!
                let margin = [1.15, 1.45].randomElement(using: &dice)!
                let habit = habits[round % habits.count]
                group.addTask {
                    let source = Handover.Source(title: "t", from: "m", folder: "/f", copy: "/c")
                    let name = "round \(round), \(habit.0), room \(room)"
                    let sizing = Handover.measure(items, source: source, margin: margin, room: room)
                    do {
                        let made = try await Handover.compose(items, source: source, margin: margin, room: room, condense: habit.1)
                        let real = Double(Handover.tokens(made.text)) * margin
                        if real > Double(room) + 2 { return ("\(name): \(Int(real)) is over", false, nil) }
                        if !made.text.hasSuffix(Handover.closeTag) { return ("\(name): the end is missing", false, nil) }
                        let said = items.filter { $0.kind != .tool }.count
                        if made.wordForWord + made.condensed + made.leftOut != said { return ("\(name): \(said) messages, but \(made.wordForWord)+\(made.condensed)+\(made.leftOut) accounted for", false, nil) }
                        // Every message is there whole, or not claimed to be.
                        let whole = items.filter { $0.kind != .tool && made.text.contains(Handover.written($0)) }.count
                        if whole < made.wordForWord - items.filter({ $0.text.utf8.count > 15_000 }).count { return ("\(name): only \(whole) of \(made.wordForWord) are really word for word", false, nil) }
                        return (nil, false, sizing.fits ? nil : real / Double(room))
                    } catch Handover.Problem.couldNotCondense { return (["silent", "echoing", "failing half the time"].contains(habit.0) ? nil : "\(name): gave up", true, nil) }
                    // A room of two thousand tokens may rightly be refused; anything larger must work.
                    catch Handover.Problem.noRoom where room < 6_000 { return (nil, true, nil) }
                    catch { return ("\(name): \(error.localizedDescription)", false, nil) }
                }
            }
            for await (problem, gaveUp, share) in group {
                tried += 1
                if gaveUp { refused += 1 }
                if let problem { wrong.append(problem) }
                if let share { filled.append(share) }
            }
        }
        line(wrong.isEmpty, "\(tried) made-up conversations fitted to models that misbehave: never over the room, never cut off, every message accounted for (\(refused) refused rather than lost) \(wrong.prefix(3))")

        // The case that matters most: four times too long, and a model that writes about what it is asked to.
        let long = (0..<900).map { Handover.Item(id: "\($0)", date: Date(timeIntervalSince1970: Double($0)), kind: $0 % 2 == 0 ? .person : .assistant, text: "[item \($0)] " + prose(700, &dice)) }
        let source = Handover.Source(title: "t", from: "m", folder: "/f", copy: "/c")
        let whole = Handover.measure(long, source: source, margin: 1.15, room: 0).whole
        for (name, habit) in habits.prefix(3) + [("wordy", wordy)] {
            let made = try? await Handover.compose(long, source: source, margin: 1.15, room: whole / 4, condense: habit)
            let share = Double(made?.tokens ?? 0) / Double(whole / 4)
            line(share > 0.8 && share <= 1 && (made?.text.contains(Handover.written(long.last!)) ?? false),
                 String(format: "four times too long, %@ model: %.0f%% of the room used, %d word for word, %d condensed, %d left out", name, share * 100, made?.wordForWord ?? 0, made?.condensed ?? 0, made?.leftOut ?? 0))
            if name == "wordy" { line(made?.leftOut == 0, "with a wordy model nothing is left out") }
        }

        // Extreme: a million tokens into a very small model.
        let small = try? await Handover.compose(long + long.map { var item = $0; item.id += "b"; return item }, source: source, margin: 1.45, room: 20_000, canRead: 32_000, condense: habits[0].1)
        line((small?.tokens ?? .max) <= 20_000 && (small?.tokens ?? 0) > 12_000 && small?.leftOut == 0, "a huge conversation into a very small room: \(small?.tokens ?? 0) of 20000 tokens used, \(small?.leftOut ?? -1) messages left out")
        let big = [Handover.Item(id: "1", date: Date(), kind: .assistant, text: prose(30_000, &dice)), Handover.Item(id: "2", date: Date(), kind: .person, text: "LATEST " + prose(9_000, &dice))]
        let kept = try? await Handover.compose(big, source: source, margin: 1.15, room: 20_000, condense: habits[0].1)
        line(kept?.text.contains(Handover.written(big[1])) == true, "a long latest message still goes word for word when it fits")

        // Some pieces failing for good: they must be reported as left out, also when neighbours are joined.
        let patchy: @Sendable (String, Int) async throws -> String = { piece, words in
            if piece.contains("[item 3]") || piece.contains("[item 200]") { return "" }
            return Array(repeating: "kept", count: min(Int(Double(words) * 4), piece.utf8.count / 8)).joined(separator: " ")
        }
        let gaps = try? await Handover.compose(long, source: source, margin: 1.15, room: whole / 8, condense: patchy)
        line((gaps?.leftOut ?? 0) > 0 && gaps?.text.contains("not included") == true && (gaps?.leftOut ?? 900) < 120,
             "parts that could not be condensed are said to be missing: \(gaps?.leftOut ?? -1) of 900 left out, \(gaps?.condensed ?? 0) condensed")

        // Reading both kinds of session.
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-handover-\(UUID().uuidString).jsonl")
        let records = [
            #"{"type":"user","uuid":"u1","timestamp":"2026-12-26T08:00:00.000Z","message":{"role":"user","content":"Fix the parser"}}"#,
            #"{"type":"assistant","uuid":"a1","timestamp":"2026-12-26T08:00:01.000Z","message":{"model":"claude-opus-5-6","content":[{"type":"thinking","thinking":"hidden"},{"type":"text","text":"Looking."},{"type":"tool_use","id":"t1","name":"Bash","input":{"command":"make test"}}]}}"#,
            #"{"type":"user","uuid":"u2","timestamp":"2026-12-26T08:00:02.000Z","toolUseResult":{},"message":{"role":"user","content":[{"type":"tool_result","tool_use_id":"t1","is_error":true,"content":"line 9 broke"}]}}"#,
            #"{"type":"assistant","uuid":"a2","isApiErrorMessage":true,"timestamp":"2026-12-26T08:00:03.000Z","message":{"model":"<synthetic>","content":[{"type":"text","text":"You've hit your limit"}]}}"#,
            #"{"type":"attachment","uuid":"q","timestamp":"2026-12-26T08:00:03.200Z","attachment":{"type":"queued_command","commandMode":"prompt","prompt":"And hurry","source_uuid":"q1","origin":{"kind":"human"}}}"#,
            #"{"type":"attachment","uuid":"n","timestamp":"2026-12-26T08:00:03.300Z","attachment":{"type":"queued_command","commandMode":"task-notification","prompt":"<task-notification>","source_uuid":"q2"}}"#,
            #"{"type":"user","uuid":"u9","timestamp":"2026-12-26T08:00:03.500Z","message":{"role":"user","content":"<div>why is this off centre?</div>"}}"#,
            #"{"type":"user","uuid":"u3","timestamp":"2026-12-26T08:00:04.000Z","message":{"role":"user","content":[{"type":"text","text":"<carried-over-conversation id=\"x\">old</carried-over-conversation>"},{"type":"text","text":"Go on"}]}}"#,
        ]
        try? records.joined(separator: "\n").write(to: file, atomically: true, encoding: .utf8)
        let read = (try? Handover.readClaude(file.path)) ?? []
        let shown = ClaudeHistory.load(file.path).lines.map(\.text)
        try? FileManager.default.removeItem(at: file)
        line(read.map(\.text) == ["Fix the parser", "Looking.", "Used Bash: make test → failed: line 9 broke", "And hurry", "<div>why is this off centre?</div>", "Go on"] && shown == ["Fix the parser", "Looking.", "Used Bash: make test", "You've hit your limit", "And hurry", "<div>why is this off centre?</div>", "Go on"] && read[2].full?.contains("line 9 broke") == true,
             "a Claude Code session is read with its tools, results and messages sent while it worked, without notices or text carried in earlier: \(read.map(\.text))")
        let open = Handover.readOpenCode([
            ["id": "m1", "type": "user", "text": "Go on", "time": ["created": 1_798_272_000_000.0]],
            ["id": "m2", "type": "synthetic", "text": "carried", "time": ["created": 1_798_272_000_500.0]],
            ["id": "m3", "type": "assistant", "time": ["created": 1_798_272_001_000.0], "model": ["id": "x/glm"], "content": [
                ["type": "reasoning", "text": "hidden"], ["type": "text", "text": "Done."],
                ["type": "tool", "name": "read", "state": ["status": "completed", "input": ["path": "a.py"], "content": [["type": "text", "text": "one\ntwo"]]]]]],
        ])
        line(open.map(\.text) == ["Go on", "Done.", "Used read: a.py → one (2 lines)"] && open[1].speaker == "glm", "an OpenCode session is read the same way: \(open.map(\.text))")

        // Going back and forth: each side is told only what it has not heard.
        func at(_ n: Double, _ id: String) -> Handover.Item { .init(id: id, date: Date(timeIntervalSince1970: n), kind: .person, text: id) }
        let said = ["A": [at(1, "a1"), at(2, "a2"), at(5, "a3")], "B": [at(3, "b1"), at(4, "b2")]]
        // A was carried to B, B back to A, then A spoke again. C was carried into A late, though it spoke early, and B's reply to a waiting message is known.
        let intoB = [HandoverPack(items: [at(1, "a1")], alsoKnown: ["a2"])]
        let intoA = [HandoverPack(items: said["B"]!), HandoverPack(items: [at(1.5, "c1")])]
        let wholeA = HandoverBook.timeline(own: said["A"]!, packs: intoA), wholeB = HandoverBook.timeline(own: said["B"]!, packs: intoB)
        let toB = HandoverBook.news(from: wholeA, for: wholeB, packs: intoB).map(\.id), toA = HandoverBook.news(from: wholeB, for: wholeA, packs: intoA).map(\.id)
        line(wholeA.map(\.id) == ["a1", "c1", "a2", "b1", "b2", "a3"] && toB == ["c1", "a3"] && toA.isEmpty,
             "linked sessions are put together in order, and each is told exactly what it has not heard: \(wholeA.map(\.id)), to B \(toB), to A \(toA)")
        let blocks = ClaudeTurn.content(text: "hi", attachments: [], carried: "<carried-over-conversation>")
        line(blocks.count == 2 && blocks.last?["text"] as? String == "hi", "carried conversation goes to Claude Code apart from what you typed")
    }

    /// The same with real models. Uses the subscription and a few cents of OpenCode's provider.
    @MainActor
    static func handoverLive(_ line: (Bool, String) -> Void, folder: String) async {
        AppState.savesLinks = false
        let app = AppState()
        app.book = HandoverBook()
        let saved = UserDefaults.standard.object(forKey: "use-claude-code")
        defer { UserDefaults.standard.set(saved, forKey: "use-claude-code") }
        app.useClaudeCode = true
        app.selfTestAllowsEverything = true
        await app.start()
        for _ in 0..<50 where !app.models.contains(where: { $0.providerID == "fireworks" }) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let wanted = ProcessInfo.processInfo.environment["OPENBANTER_TEST_MODEL"] ?? "deepseek-v4p1-flash"
        guard let other = app.models.first(where: { $0.providerID != "anthropic" && $0.modelID.hasSuffix(wanted) }),
              let claude = app.models.first(where: { $0.modelID == "claude-haiku-5-5" }) else { line(false, "models for the live handover check are there"); return }
        func wait(_ id: String) async {
            try? await Task.sleep(nanoseconds: 700_000_000)
            for _ in 0..<1200 where app.busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) }
            await app.reloadMessages()
        }
        func ask(_ id: String, _ text: String) async -> String {
            app.selectedID = id
            try? await Task.sleep(nanoseconds: 300_000_000)
            await app.send(text)
            await wait(id)
            return app.items.sinceLastMessage.filter { $0.role == .assistant }.map(\.text).joined(separator: " ")
        }
        func carry(_ id: String, _ model: ModelInfo, existing: Bool, unanswered: String? = nil) async -> (String?, HandoverJob) {
            let job = HandoverJob(source: app.sessions.first { $0.id == id }!, model: model, effort: "low", unanswered: unanswered, files: [],
                                  existing: app.partners(of: id).first { $0.isClaude == app.routesToClaude(model) })
            await app.prepare(job)
            return (await app.carry(job, intoExisting: existing), job)
        }

        if CommandLine.arguments.contains("--handover-live") {
            // There, back, and there again, with something new each time.
            let first = app.createClaudeConversation(directory: folder, model: claude.modelID, effort: "low")
            _ = await ask(first, "For this project the release is named MARMALADE and the port is 7391. Run the shell command `echo build-id 55012` once, then reply only: noted")
            let (there, _) = await carry(first, other, existing: false)
            guard let there else { line(false, "carried a Claude Code conversation to \(other.name)"); app.selfTestForget(first); return }
            let one = await ask(there, "From memory, without running anything: what are the release name, the port and the build id? One line.")
            line(one.contains("MARMALADE") && one.contains("7391") && one.contains("55012"), "\(other.name) in OpenCode knows what was said and done in Claude Code: \(one)")
            _ = await ask(there, "New decision: the port changes to 8420 and the owner is Priya. Reply only: noted")
            let (back, job) = await carry(there, claude, existing: true)
            let two = await ask(first, "Without running anything: what are the release name, the port now, and the owner? One line.")
            line(back == first && job.newMessages > 0 && two.contains("MARMALADE") && two.contains("8420") && two.contains("Priya"),
                 "back in the same Claude Code session with \(job.newMessages) new messages, it knows the change: \(two)")
            _ = await ask(first, "The deadline is March 3. Reply only: noted")
            let (again, second) = await carry(first, other, existing: true, unanswered: "Without running anything: what are the port, the owner and the deadline? One line.")
            await wait(there)
            let three = app.items.last { $0.role == .assistant }?.text ?? ""
            line(again == there && second.news(under: 12) && three.contains("8420") && three.contains("March 3"),
                 "a third trip took only what was new (\(second.newMessages) messages) and the waiting question was answered: \(three)")
            let shown = app.items.filter { $0.text.contains(Handover.openTag) }.count
            line(shown == 0 && app.items.contains { $0.text.hasPrefix("Carried over from Claude Code") }, "the carried text itself is not shown as a message, only a line saying so")
            let branched = await app.branch(there)
            let four = await ask(branched ?? there, "Without running anything: what is the release name? One word.")
            line(branched != nil && four.contains("MARMALADE") && app.book.packs[branched ?? ""]?.count == app.book.packs[there]?.count, "a branch keeps what was carried over: \(four)")
            if let branched {
                app.selectedID = branched
                _ = await app.undoLastReply(branched)
                let five = await ask(branched, "Without running anything: who is the owner? One word.")
                line(five.contains("Priya"), "undoing a reply does not undo what was carried over: \(five)")
                await app.delete(branched)
            }
            let files = { (try? FileManager.default.contentsOfDirectory(atPath: Handover.folder.path))?.count ?? 0 }
            let before = files()
            await app.delete(there)
            line(files() < before && app.partners(of: first).isEmpty, "deleting a session clears its link and its saved copies (\(before) files, then \(files()))")
            let whole = (try? await app.timeline(of: first)) ?? []
            line(whole.contains { $0.text.contains("Priya") }, "what was said in the deleted session is still known to the one it was carried into")
            app.selfTestForget(first)
        }

        if CommandLine.arguments.contains("--handover-long-live") {
            // Far more than the other model can hold, with facts to find at the start, in the middle and at the end.
            var dice = Dice(state: 11)
            // Any folder of Swift files will do as something to talk about.
            let repo = URL(fileURLWithPath: ProcessInfo.processInfo.environment["OPENBANTER_TEST_TEXT"] ?? folder)
            let texts = ((try? FileManager.default.contentsOfDirectory(at: repo, includingPropertiesForKeys: nil)) ?? []).filter { $0.pathExtension == "swift" }.sorted { $0.path < $1.path }
                .compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined(separator: "\n").components(separatedBy: "\n")
            guard texts.count > 1_000 else { line(false, "OPENBANTER_TEST_TEXT points at a folder of Swift files"); return }
            var lines: [ClaudeConversation.Line] = []
            let facts = [4: "Remember: the staging password hint is the word CORMORANT.", 60: "Decision: we rejected SQLite because of file locking on network drives.", 120: "The customer demo moved to Thursday 14 May at 15:30."]
            for n in 0..<160 {
                let from = Int.random(in: 0..<(texts.count - 250), using: &dice)
                lines.append(.init(id: "p\(n)", role: "user", text: (facts[n] ?? "Look at this part and explain it.") + "\n" + texts[from..<(from + 220)].joined(separator: "\n")))
                lines.append(.init(id: "r\(n)", role: "assistant", text: "Part \(n) is about \(texts[from + 20].trimmingCharacters(in: .whitespaces)). It is clear and needs no change."))
            }
            lines.append(.init(id: "last", role: "user", text: "The next task is to rename the helper to Kestrel."))
            // Claude condensing, as it does when a conversation comes the other way.
            let part = lines.prefix(60).map { Handover.Item(id: $0.id, date: Date(), kind: $0.role == "user" ? .person : .assistant, text: $0.text) }
            let about = Handover.Source(title: "Long one", from: "a test", folder: folder, copy: "/nowhere")
            async let byClaude = Handover.compose(part, source: about, margin: 1.45, room: 60_000, atOnce: 6,
                                                  condense: { try await ClaudeTurn.write(Handover.condensePrompt($0, words: $1), model: "claude-haiku-5-5") })
            let source = app.createClaudeConversation(directory: folder, model: claude.modelID, effort: "low")
            app.updateClaude(source) { $0.lines = lines; $0.title = "Long one" }
            let began = Date()
            let (there, job) = await carry(source, other, existing: false)
            let sizing = job.sizing ?? .init(whole: 0, room: 0)
            if let there {
                let took = Date().timeIntervalSince(began)
                let note = app.items.first { $0.text.hasPrefix("Carried over") }?.text ?? app.notice ?? ""
                let reply = await ask(there, "Without using tools, answer in four short lines: 1. the staging password hint word, 2. why SQLite was rejected, 3. when the customer demo is, 4. the next task.")
                let used = ((try? await app.client?.rawMessages(sessionID: there)) ?? []).first { $0["type"] as? String == "assistant" }.map { UsageInfo.size(ofTokens: $0["tokens"] as? [String: Any] ?? [:]) } ?? 0
                line(used > 0 && used <= sizing.room + 15_000, "a conversation of about \(sizing.whole) tokens was fitted into a room of \(sizing.room) in \(Int(took))s; the model counted \(used) in all. \(note)")
                line(reply.uppercased().contains("CORMORANT") && reply.lowercased().contains("lock") && reply.contains("14") && reply.contains("Kestrel"), "it still knows things from the start, the middle and the end: \(reply)")
                await app.delete(there)
            } else { line(false, "the long conversation was carried over: \(job.phase)") }
            do {
                let made = try await byClaude
                line(made.tokens <= 60_000 && made.tokens > 45_000 && made.leftOut == 0 && made.text.uppercased().contains("CORMORANT"),
                     "Claude condenses too: \(made.tokens) of 60000 tokens used, \(made.wordForWord) word for word, \(made.condensed) condensed, and the early fact is kept")
            } catch { line(false, "Claude condenses too: \(error.localizedDescription)") }
            let left = ((try? await app.client?.listSessions()) ?? []).filter { $0.title == OpenCodeClient.workingTitle }.count
            line(left == 0, "no working copies were left behind (\(left))")
            app.selfTestForget(source)
        }
    }
}

private extension Array where Element == ChatItem {
    /// What came after the person's latest message.
    var sinceLastMessage: [ChatItem] { Array(reversed().prefix { $0.role != .user }.reversed()) }
}

private extension HandoverJob {
    func news(under limit: Int) -> Bool { newMessages > 0 && newMessages < limit }
}
