import Foundation

/// Conversations that run through Claude Code instead of OpenCode.
///
/// Anthropic models go this way so they use the Claude subscription you are signed in to,
/// with the API key only as a fallback when the subscription's usage limit is reached.
/// The app runs the ordinary `claude` program, once per message, and keeps its own copy
/// of what was said so the conversation can be shown again later.
struct ClaudeConversation: Codable {
    struct Line: Codable {
        var id: String
        var role: String
        var text: String
    }

    var id: String
    var title: String
    var directory: String
    var updated: Date
    var modelID: String
    var effort: String?
    /// True once Claude Code has this conversation on record, so later messages continue it.
    var started = false
    var lines: [Line] = []
    /// Set on a branch that has not been used yet: the conversation it carries on from.
    var forkOf: String?
    /// What the whole conversation comes to at API prices, as Claude Code reports it.
    /// (Versions before 0.7.2 saved a figure called "cost" that counted the same amounts repeatedly; it is ignored.)
    var costTotal: Double?
    /// The part of it that was sent on the API key, and so is really charged.
    var costOnKey: Double?
    /// Files holding conversation carried in from elsewhere, to go with the next message.
    var carried: [String]?
}

/// Turns the running total Claude Code reports into what each reply cost.
struct RunningCost {
    /// The last total seen. Nil when a conversation is continued and its earlier total could not be found.
    private var last: Double?
    /// Added to what is reported, for when the program starts counting from zero again.
    private var before: Double = 0

    /// A new conversation: nothing has been spent.
    init() { last = 0 }
    /// A conversation that already had this total.
    init(continuingFrom total: Double?) { last = total }

    mutating func reply(reportedTotal total: Double) -> (reply: Double?, total: Double) {
        defer { last = total }
        guard let last else { return (nil, total) }
        if total >= last { return (total - last, before + total) }
        before += last
        return (total, before + total)
    }
}

enum ClaudeStore {
    static var folder: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("OpenBanter/claude", isDirectory: true)
    }

    static func loadAll() -> [String: ClaudeConversation] {
        var result: [String: ClaudeConversation] = [:]
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .secondsSince1970
        for file in (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] where file.pathExtension == "json" {
            if let data = try? Data(contentsOf: file), let conversation = try? decoder.decode(ClaudeConversation.self, from: data) {
                result[conversation.id] = conversation
            }
        }
        return result
    }

    static func save(_ conversation: ClaudeConversation) {
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .secondsSince1970
        if let data = try? encoder.encode(conversation) {
            try? data.write(to: folder.appendingPathComponent(conversation.id + ".json"), options: .atomic)
        }
    }

    static func remove(_ id: String) {
        try? FileManager.default.removeItem(at: folder.appendingPathComponent(id + ".json"))
    }
}

/// One running copy of Claude Code for one conversation. It stays alive between messages, and every
/// message for the conversation goes to it, including one sent while it is still working. The app must
/// never run two of these for the same conversation: two copies would both work, and both be paid for.
final class ClaudeTurn {
    enum Event {
        /// A few more characters of the reply being written.
        case writing(String)
        /// A finished piece of the reply.
        case said(String)
        case usedTool(name: String, detail: String)
        case needsPermission(requestID: String, tool: String, detail: String, input: [String: Any])
        /// Which account is paying: true for the API key, false for the subscription.
        case billing(usingKey: Bool)
        /// News about a helper agent or background command it started.
        case helper(HelperUpdate)
        /// The commands that can be typed after a slash.
        case commands([SlashCommand])
        /// How it treats changes right now: "plan" means it only plans and asks before acting.
        case mode(String)
        /// Its to-do list changed.
        case todos([TodoItem])
        /// Its outside tool connections, as listed at the start of a reply.
        case tools([ToolServer])
        /// It has begun working on what it was sent.
        case turnStarted
        /// It has finished replying and is waiting for the next message. The program is still running.
        case turnEnded(Outcome)
        /// The program has ended.
        case finished(Outcome)
    }

    struct Outcome {
        var failed = false
        var interrupted = false
        /// The subscription's usage limit stopped the reply.
        var limitReached = false
        var limitResets: Date?
        var message = ""
        /// What this reply cost at API prices, when that can be told.
        var cost: Double?
        /// What the whole conversation comes to so far.
        var costTotal: Double?
        /// The model that was answering.
        var model = ""
        /// Claude Code has no record of this conversation (so it must be started, not continued).
        var unknownConversation = false
        /// Claude Code already has this conversation (so it must be continued, not started).
        var alreadyExists = false
        /// The program ended while it still owed a reply.
        var endedMidTurn = false
    }

    struct Request {
        var directory: String
        var conversationID: String
        var continues: Bool
        var model: String
        var effort: String?
        var prompt: String
        /// Conversation carried over from another assistant, put before the message.
        var carried: String?
        /// Pictures and files sent with the message.
        var attachments: [URL] = []
        var extraInstructions: String?
        /// Start in plan mode: it plans and asks for approval before changing anything.
        var planFirst = false
        /// Start as a branch of this other conversation: same history, separate from here on.
        var forkOf: String?
        /// Set only for the paid fallback. Passed to the program privately, never written anywhere.
        var apiKey: String?
    }

    private let process = Process()
    private let input = Pipe()
    private let writing = DispatchQueue(label: "openbanter.claude.writing")
    private var pending = Data()
    private var errors = Data()
    private var outcome = Outcome()
    private var gotResult = false
    private let lock = NSLock()
    /// Whether it is working on a reply right now.
    private var working = false
    private var costs = RunningCost()
    private var model = ""
    private var stdinOpen = true
    /// What it was started with (folder, model, effort, instructions, who pays). A different one needs a fresh start.
    private(set) var signature = ""
    private(set) var lastActivity = Date()

    var isRunning: Bool { process.isRunning }
    var isWorking: Bool { lock.lock(); defer { lock.unlock() }; return working }
    var processID: Int32 { process.processIdentifier }

    /// How to tell a copy started by this app from one the person runs in a terminal.
    static let ownFlags = ["--input-format", "stream-json", "--permission-prompt-tool", "stdio"]

    /// Of the running programs listed (as `ps` prints them: id, then the command), the ids of copies of Claude Code
    /// that this app started for the conversation, and whether the person has it open in a terminal as well.
    static func copies(of conversationID: String, in listing: String, except ours: Int32?) -> (leftovers: [Int32], inTerminal: Bool) {
        var leftovers: [Int32] = []
        var inTerminal = false
        for row in listing.split(separator: "\n") {
            let parts = row.trimmingCharacters(in: .whitespaces).split(separator: " ", maxSplits: 1)
            guard parts.count == 2, let pid = Int32(parts[0]) else { continue }
            let command = String(parts[1])
            guard command.contains(conversationID), command.contains("claude"), pid != ours else { continue }
            if command.contains("--permission-prompt-tool stdio") && command.contains("--input-format stream-json") {
                leftovers.append(pid)
            } else if command.contains("--resume") || command.contains("--session-id") {
                inTerminal = true
            }
        }
        return (leftovers, inTerminal)
    }

    /// The Claude Code program. (The override exists so the self-check can stand in a pretend one.)
    static var binaryOverride: String?
    static var binary: String? { binaryOverride ?? Tools.find("claude") }

    /// Limits can apply to one kind of model (Fable, Opus…) while the others still have room.
    static let families = ["fable", "opus", "sonnet", "haiku"]
    static func family(_ model: String) -> String { families.first { model.lowercased().contains($0) } ?? model }

    /// Words Claude Code uses when the plan's usage limit is what stopped it.
    static func looksLikeLimit(_ text: String) -> Bool {
        text.range(of: "hit your .{0,30}limit|usage limit|limit reached|out of (extra )?usage", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The message as Claude Code takes it: pictures go in directly, other files are named so it can open them.
    static func content(text: String, attachments: [URL], carried: String? = nil) -> [[String: Any]] {
        var blocks: [[String: Any]] = []
        // A part of its own, starting with a tag, so it is told apart from what the person typed when the session is read back.
        if let carried { blocks.append(["type": "text", "text": carried]) }
        var named: [String] = []
        for url in attachments {
            if let kind = Attachment.pictureKinds[url.pathExtension.lowercased()],
               let data = try? Data(contentsOf: url), data.count <= 5_000_000 {
                blocks.append(["type": "image", "source": ["type": "base64", "media_type": kind, "data": data.base64EncodedString()]])
            } else {
                named.append(url.path)
            }
        }
        var words = text
        if !named.isEmpty {
            words += "\n\nAttached files (open them from disk):\n" + named.map { "- \($0)" }.joined(separator: "\n")
        }
        blocks.append(["type": "text", "text": words])
        return blocks
    }

    static func describe(tool: String, input: [String: Any]) -> String {
        for key in ["command", "file_path", "path", "pattern", "url", "query", "description", "prompt"] {
            if let value = input[key] as? String, !value.isEmpty {
                let line = value.split(separator: "\n").first.map(String.init) ?? value
                return line.count > 160 ? String(line.prefix(160)) + "…" : line
            }
        }
        return ""
    }

    func start(_ request: Request, signature: String = "", onEvent: @escaping @MainActor (Event) -> Void) {
        self.signature = signature
        model = request.model
        // Claude Code's running total carries over when a conversation is continued, so note where it stands first.
        if request.continues || request.forkOf != nil {
            let source = request.continues ? request.conversationID : (request.forkOf ?? "")
            if let path = ClaudeHistory.file(for: source) { costs = RunningCost(continuingFrom: ClaudeHistory.recordedCost(in: path)) }
        }
        guard let binary = ClaudeTurn.binary else {
            var failed = Outcome()
            failed.failed = true
            failed.message = "Claude Code is not installed on this Mac, so Anthropic models can't use your subscription."
            failed.endedMidTurn = true
            Task { @MainActor in onEvent(.finished(failed)) }
            return
        }
        var arguments = ["-p", "--output-format", "stream-json", "--input-format", "stream-json", "--verbose",
                         "--include-partial-messages", "--permission-prompt-tool", "stdio",
                         "--disallowedTools", "mcp__plugin_voicemode_voicemode__converse,mcp__voicemode__converse",
                         "--model", request.model]
        if let effort = request.effort, effort != "default" { arguments += ["--effort", effort] }
        if let source = request.forkOf, !request.continues {
            arguments += ["--resume", source, "--fork-session", "--session-id", request.conversationID]
        } else {
            arguments += request.continues ? ["--resume", request.conversationID] : ["--session-id", request.conversationID]
        }
        if let extra = request.extraInstructions, !extra.isEmpty { arguments += ["--append-system-prompt", extra] }

        // Start from a clean slate so nothing left in the environment decides who pays.
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        if let key = request.apiKey { environment["ANTHROPIC_API_KEY"] = key }
        // Has it keep a copy of each file before changing it, so a reply's changes can be undone.
        environment["CLAUDE_CODE_ENABLE_SDK_FILE_CHECKPOINTING"] = "1"

        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.environment = environment
        process.currentDirectoryURL = URL(fileURLWithPath: request.directory)
        let output = Pipe()
        let errorPipe = Pipe()
        process.standardOutput = output
        process.standardError = errorPipe
        process.standardInput = input

        output.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.consume(data, onEvent: onEvent)
        }
        errorPipe.fileHandleForReading.readabilityHandler = { [weak self] handle in
            let data = handle.availableData
            guard let self, !data.isEmpty else { return }
            self.lock.lock()
            if self.errors.count < 20_000 { self.errors.append(data) }
            self.lock.unlock()
        }
        process.terminationHandler = { [weak self] finished in
            guard let self else { return }
            output.fileHandleForReading.readabilityHandler = nil
            errorPipe.fileHandleForReading.readabilityHandler = nil
            let rest = output.fileHandleForReading.readDataToEndOfFile()
            if !rest.isEmpty { self.consume(rest + Data([10]), onEvent: onEvent) }
            self.answerEveryone()
            self.lock.lock()
            var final = self.outcome
            final.model = self.model
            let complaints = String(data: self.errors, encoding: .utf8) ?? ""
            let gotResult = self.gotResult
            final.endedMidTurn = self.working
            self.working = false
            self.lock.unlock()
            if final.endedMidTurn, !final.interrupted { final.failed = true }
            if !gotResult, !final.interrupted {
                final.failed = true
                if final.message.isEmpty { final.message = complaints.trimmingCharacters(in: .whitespacesAndNewlines) }
                if final.message.isEmpty { final.message = "Claude Code stopped without an answer (exit code \(finished.terminationStatus))." }
            }
            let everything = final.message + "\n" + complaints
            if final.failed {
                if everything.range(of: "No conversation found", options: .caseInsensitive) != nil { final.unknownConversation = true }
                if everything.range(of: "already in use", options: .caseInsensitive) != nil { final.alreadyExists = true }
                if ClaudeTurn.looksLikeLimit(everything) { final.limitReached = true }
            }
            Task { @MainActor in onEvent(.finished(final)) }
        }
        do {
            try process.run()
        } catch {
            var failed = Outcome()
            failed.failed = true
            failed.message = "Could not start Claude Code: \(error.localizedDescription)"
            failed.endedMidTurn = true
            Task { @MainActor in onEvent(.finished(failed)) }
            return
        }
        // Ask what it offers (its slash commands), and set plan mode if wanted, before the first message.
        write(["type": "control_request", "request_id": ClaudeTurn.listRequest, "request": ["subtype": "initialize"]])
        if request.planFirst { setMode("plan") }
        // With nothing to say it just stands ready (used to undo changes without sending a message).
        if !request.prompt.isEmpty || !request.attachments.isEmpty { _ = send(request.prompt, attachments: request.attachments, carried: request.carried) }
    }

    private var waiting: [String: CheckedContinuation<[String: Any]?, Never>] = [:]

    /// Asks the program something about itself (not the model, so it costs nothing) and waits for the answer.
    /// Nil if it does not answer in time or says it cannot.
    func ask(_ request: [String: Any], seconds: Double = 15) async -> [String: Any]? {
        guard isRunning else { return nil }
        let id = "openbanter-ask-\(UUID().uuidString)"
        return await withCheckedContinuation { continuation in
            lock.lock()
            waiting[id] = continuation
            lock.unlock()
            write(["type": "control_request", "request_id": id, "request": request])
            DispatchQueue.global().asyncAfter(deadline: .now() + seconds) { [weak self] in self?.answer(id, nil) }
        }
    }

    private func answer(_ id: String, _ value: [String: Any]?) {
        lock.lock()
        let continuation = waiting.removeValue(forKey: id)
        lock.unlock()
        continuation?.resume(returning: value)
    }

    private func answerEveryone() {
        lock.lock()
        let all = waiting
        waiting = [:]
        lock.unlock()
        for continuation in all.values { continuation.resume(returning: nil) }
    }

    /// How full the conversation is, by Claude Code's own count.
    func usage() async -> [String: Any]? { await ask(["subtype": "get_context_usage"]) }

    /// Its outside tool connections and whether each is working.
    func tools() async -> [ToolServer]? {
        guard let reply = await ask(["subtype": "mcp_status"]) else { return nil }
        return ToolServer.fromClaude(reply["mcpServers"] as? [[String: Any]] ?? [])
    }

    /// Puts files back to how they were just before the given message of the person's. With `preview` nothing
    /// is changed; it only reports what would be. Returns the files involved, or nil with a reason.
    func rewindFiles(toBefore messageID: String, preview: Bool) async -> (files: [String]?, problem: String) {
        var request: [String: Any] = ["subtype": "rewind_files", "user_message_id": messageID]
        if preview { request["dry_run"] = true }
        guard let reply = await ask(request, seconds: 30) else { return (nil, "Claude Code did not answer.") }
        guard reply["canRewind"] as? Bool == true else { return (nil, reply["error"] as? String ?? "Claude Code has no saved copy of the files from before that message.") }
        return (reply["filesChanged"] as? [String] ?? [], "")
    }

    static let listRequest = "openbanter-list"

    /// Switches how it treats changes: "plan" to plan and ask first, or back to what it was.
    func setMode(_ mode: String) {
        write(["type": "control_request", "request_id": "mode-\(UUID().uuidString)", "request": ["subtype": "set_permission_mode", "mode": mode]])
    }

    /// The text of the plan it last wrote to its plans folder, for when it asks for approval without attaching it.
    private var planFile: String?
    var lastPlanText: String {
        lock.lock()
        let file = planFile
        lock.unlock()
        return file.flatMap { try? String(contentsOfFile: $0, encoding: .utf8) } ?? ""
    }

    /// Asks Claude Code which outside tools it has, without sending it a message, so it costs nothing.
    /// Starts a short-lived copy that is not tied to any conversation, gives the tools a moment to connect,
    /// and ends it.
    static func fetchTools(directory: String) async -> [ToolServer] {
        let probe = ClaudeTurn()
        let request = Request(directory: FileManager.default.fileExists(atPath: directory) ? directory : NSHomeDirectory(),
                              conversationID: UUID().uuidString.lowercased(), continues: false, model: "claude-haiku-5-5", prompt: "")
        probe.start(request) { _ in }
        defer { probe.kill() }
        var list: [ToolServer] = []
        for _ in 0..<5 {
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            list = await probe.tools() ?? list
            if !list.isEmpty, !list.contains(where: { $0.state == .starting }) { break }
        }
        return list
    }

    /// How much a new conversation can hold with this model and how much Claude Code's own setup already takes,
    /// as it reports it. Sends no message, so it costs nothing.
    static func fetchRoom(directory: String, model: String) async -> (limit: Int, used: Int)? {
        let probe = ClaudeTurn()
        let request = Request(directory: FileManager.default.fileExists(atPath: directory) ? directory : NSHomeDirectory(),
                              conversationID: UUID().uuidString.lowercased(), continues: false, model: model, prompt: "")
        probe.start(request) { _ in }
        defer { probe.kill() }
        return room(from: await probe.usage())
    }

    static func room(from report: [String: Any]?) -> (limit: Int, used: Int)? {
        guard let report, let limit = report["maxTokens"] as? Int, limit > 0 else { return nil }
        return (min(limit, report["autoCompactThreshold"] as? Int ?? limit), report["totalTokens"] as? Int ?? 0)
    }

    nonisolated(unsafe) private static var writers: [ObjectIdentifier: Process] = [:]
    private static let writersLock = NSLock()
    /// Stops any writing in progress, when the app quits.
    static func endWriting() { writersLock.withLock { for process in writers.values where process.isRunning { process.terminate() } } }

    struct WritingProblem: LocalizedError { var errorDescription: String? }

    /// Has a Claude model write something on the subscription: no tools, no project instructions, nothing kept.
    static func write(_ prompt: String, model: String) async throws -> String {
        guard let binary = ClaudeTurn.binary else { throw WritingProblem(errorDescription: "Claude Code is not installed.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = ["-p", "--output-format", "json", "--no-session-persistence", "--model", model, "--tools", "", "--strict-mcp-config",
                             "--setting-sources", "", "--system-prompt", "You condense working conversations faithfully and in detail."]
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_") }
        environment["PATH"] = Tools.searchPaths.joined(separator: ":")
        process.environment = environment
        process.currentDirectoryURL = FileManager.default.temporaryDirectory
        let input = Pipe(), output = Pipe()
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    do { try process.run() } catch { continuation.resume(throwing: error); return }
                    writersLock.withLock { writers[ObjectIdentifier(process)] = process }
                    defer { writersLock.withLock { writers[ObjectIdentifier(process)] = nil } }
                    DispatchQueue.global().asyncAfter(deadline: .now() + 300) { if process.isRunning { process.terminate() } }
                    try? input.fileHandleForWriting.write(contentsOf: Data(prompt.utf8))
                    try? input.fileHandleForWriting.close()
                    let data = output.fileHandleForReading.readDataToEndOfFile()
                    process.waitUntilExit()
                    let answer = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
                    if let text = answer?["result"] as? String, answer?["is_error"] as? Bool != true {
                        continuation.resume(returning: text)
                    } else {
                        continuation.resume(throwing: WritingProblem(errorDescription: answer?["result"] as? String ?? "Claude Code gave no answer."))
                    }
                }
            }
        } onCancel: { if process.isRunning { process.terminate() } }
    }

    /// Asks Claude Code for its slash commands without sending it a message, so it costs nothing.
    /// Starts a short-lived copy that is not tied to any conversation and ends it straight away.
    static func fetchCommands(directory: String) async -> [SlashCommand] {
        guard let binary = ClaudeTurn.binary else { return [] }
        return await withCheckedContinuation { continuation in
            DispatchQueue.global(qos: .userInitiated).async {
                let process = Process()
                process.executableURL = URL(fileURLWithPath: binary)
                process.arguments = ["-p", "--output-format", "stream-json", "--input-format", "stream-json", "--verbose"]
                var environment = ProcessInfo.processInfo.environment.filter { key, _ in !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_") }
                let home = FileManager.default.homeDirectoryForCurrentUser.path
                environment["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
                process.environment = environment
                if FileManager.default.fileExists(atPath: directory) { process.currentDirectoryURL = URL(fileURLWithPath: directory) }
                let input = Pipe(), output = Pipe()
                process.standardInput = input
                process.standardOutput = output
                process.standardError = FileHandle.nullDevice
                guard (try? process.run()) != nil else { continuation.resume(returning: []); return }
                let ask: [String: Any] = ["type": "control_request", "request_id": listRequest, "request": ["subtype": "initialize"]]
                if var data = try? JSONSerialization.data(withJSONObject: ask) {
                    data.append(10)
                    try? input.fileHandleForWriting.write(contentsOf: data)
                }
                DispatchQueue.global().asyncAfter(deadline: .now() + 20) { if process.isRunning { process.terminate() } }
                var found: [SlashCommand] = []
                var pending = Data()
                reading: while true {
                    let chunk = output.fileHandleForReading.availableData
                    if chunk.isEmpty { break }
                    pending.append(chunk)
                    while let newline = pending.firstIndex(of: 10) {
                        let line = pending.subdata(in: pending.startIndex..<newline)
                        pending.removeSubrange(pending.startIndex...newline)
                        guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                              message["type"] as? String == "control_response",
                              let response = message["response"] as? [String: Any], response["request_id"] as? String == listRequest
                        else { continue }
                        let inner = response["response"] as? [String: Any] ?? [:]
                        found = SlashCommand.fromClaude(inner["commands"] as? [[String: Any]] ?? [])
                        break reading
                    }
                }
                try? input.fileHandleForWriting.close()
                if process.isRunning { process.terminate() }
                continuation.resume(returning: found)
            }
        }
    }

    /// Gives this running copy another message. If it is still working, Claude Code takes the message into
    /// the work in progress. Returns false if the program is no longer there to take it.
    func send(_ prompt: String, attachments: [URL], carried: String? = nil) -> Bool {
        lock.lock()
        let open = stdinOpen && process.isRunning
        if open {
            working = true
            outcome.interrupted = false
            lastActivity = Date()
        }
        lock.unlock()
        guard open else { return false }
        write(["type": "user", "message": ["role": "user", "content": ClaudeTurn.content(text: prompt, attachments: attachments, carried: carried)]])
        return true
    }

    /// Lets the program finish what it is doing and end. Used when it has been idle for a while, or needs a fresh start.
    func close() {
        lock.lock()
        let wasOpen = stdinOpen
        stdinOpen = false
        lock.unlock()
        if wasOpen { writing.async { [input] in try? input.fileHandleForWriting.close() } }
    }

    /// Ends the program now.
    func kill() {
        close()
        if process.isRunning { process.terminate() }
    }

    /// Waits for the program to end, ending it by force if it does not go by itself.
    func waitUntilGone(seconds: Double = 4) async {
        let deadline = Date().addingTimeInterval(seconds)
        while process.isRunning, Date() < deadline { try? await Task.sleep(nanoseconds: 100_000_000) }
        if process.isRunning {
            process.terminate()
            let hard = Date().addingTimeInterval(2)
            while process.isRunning, Date() < hard { try? await Task.sleep(nanoseconds: 100_000_000) }
            if process.isRunning { Foundation.kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(10)
        lock.lock()
        let open = stdinOpen
        lock.unlock()
        guard open else { return }
        // One at a time and in order, away from the main thread: a carried-over conversation can be megabytes,
        // and the program may not start reading for a few seconds.
        writing.async { [input] in try? input.fileHandleForWriting.write(contentsOf: data) }
    }

    func answerPermission(requestID: String, allow: Bool, input toolInput: [String: Any], message: String? = nil) {
        let reply: [String: Any] = allow
            ? ["behavior": "allow", "updatedInput": toolInput]
            : ["behavior": "deny", "message": message ?? "The user declined this action."]
        write(["type": "control_response", "response": ["subtype": "success", "request_id": requestID, "response": reply]])
    }

    /// Stops the reply in progress. The program stays, ready for the next message; if it does not
    /// stop when asked, it is ended.
    func stop() {
        lock.lock()
        outcome.interrupted = true
        let wasWorking = working
        lock.unlock()
        guard wasWorking, process.isRunning else { return }
        write(["type": "control_request", "request_id": "stop-\(UUID().uuidString)", "request": ["subtype": "interrupt"]])
        DispatchQueue.global().asyncAfter(deadline: .now() + 4) { [weak self] in
            guard let self, self.isWorking else { return }
            self.kill()
        }
    }

    private func consume(_ data: Data, onEvent: @escaping @MainActor (Event) -> Void) {
        lock.lock()
        pending.append(data)
        var lines: [Data] = []
        while let newline = pending.firstIndex(of: 10) {
            lines.append(pending.subdata(in: pending.startIndex..<newline))
            pending.removeSubrange(pending.startIndex...newline)
        }
        lock.unlock()
        for line in lines {
            guard !line.isEmpty, let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { continue }
            handle(message, onEvent: onEvent)
        }
    }

    private func handle(_ message: [String: Any], onEvent: @escaping @MainActor (Event) -> Void) {
        // Messages from helper agents it starts are not part of the reply to you.
        let fromHelper = message["parent_tool_use_id"] is String
        switch message["type"] as? String {
        case "control_response":
            if let response = message["response"] as? [String: Any], let id = response["request_id"] as? String, id.hasPrefix("openbanter-ask-") {
                var inner = response["response"] as? [String: Any]
                if response["subtype"] as? String == "error" { inner = ["error": response["error"] as? String ?? "It could not do that."] }
                answer(id, inner ?? [:])
                return
            }
            // The answer to "what do you offer": its slash commands and how it treats changes.
            guard let response = message["response"] as? [String: Any], response["request_id"] as? String == ClaudeTurn.listRequest,
                  let inner = response["response"] as? [String: Any] else { return }
            let commands = SlashCommand.fromClaude(inner["commands"] as? [[String: Any]] ?? [])
            let mode = inner["current_permission_mode"] as? String
            Task { @MainActor in
                if !commands.isEmpty { onEvent(.commands(commands)) }
                if let mode { onEvent(.mode(mode)) }
            }
        case "system":
            if let update = HelperUpdate.from(message) {
                Task { @MainActor in onEvent(.helper(update)) }
                return
            }
            switch message["subtype"] as? String {
            case "commands_changed":
                let commands = SlashCommand.fromClaude(message["commands"] as? [[String: Any]] ?? [])
                if !commands.isEmpty { Task { @MainActor in onEvent(.commands(commands)) } }
                return
            case "status":
                if let mode = message["permissionMode"] as? String { Task { @MainActor in onEvent(.mode(mode)) } }
                return
            default:
                break
            }
            if message["subtype"] as? String == "init" {
                if let mode = message["permissionMode"] as? String { Task { @MainActor in onEvent(.mode(mode)) } }
                let source = message["apiKeySource"] as? String ?? "none"
                if let servers = message["mcp_servers"] as? [[String: Any]] {
                    let list = ToolServer.fromClaude(servers)
                    Task { @MainActor in onEvent(.tools(list)) }
                }
                lock.lock()
                working = true
                lastActivity = Date()
                lock.unlock()
                Task { @MainActor in onEvent(.billing(usingKey: source != "none")); onEvent(.turnStarted) }
            }
        case "stream_event":
            guard !fromHelper, let event = message["event"] as? [String: Any],
                  event["type"] as? String == "content_block_delta",
                  let delta = event["delta"] as? [String: Any], delta["type"] as? String == "text_delta",
                  let text = delta["text"] as? String
            else { return }
            Task { @MainActor in onEvent(.writing(text)) }
        case "assistant":
            guard !fromHelper, let body = message["message"] as? [String: Any] else { return }
            for part in body["content"] as? [[String: Any]] ?? [] {
                switch part["type"] as? String {
                case "text":
                    let text = (part["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                    if !text.isEmpty { Task { @MainActor in onEvent(.said(text)) } }
                case "tool_use":
                    let name = part["name"] as? String ?? "a tool"
                    if name == "Write", let path = (part["input"] as? [String: Any])?["file_path"] as? String, path.contains("/.claude/plans/") {
                        lock.lock()
                        planFile = path
                        lock.unlock()
                    }
                    if TodoItem.isTodoTool(name), let list = TodoItem.from(toolInput: part["input"] as? [String: Any] ?? [:]) {
                        Task { @MainActor in onEvent(.todos(list)) }
                    }
                    let detail = ClaudeTurn.describe(tool: name, input: part["input"] as? [String: Any] ?? [:])
                    Task { @MainActor in onEvent(.usedTool(name: name, detail: detail)) }
                default:
                    break
                }
            }
        case "control_request":
            guard let id = message["request_id"] as? String, let request = message["request"] as? [String: Any] else { return }
            guard request["subtype"] as? String == "can_use_tool" else {
                // Anything else it asks of the host is answered with "not supported", so it does not wait forever.
                write(["type": "control_response", "response": ["subtype": "error", "request_id": id, "error": "not supported"]])
                return
            }
            let tool = request["tool_name"] as? String ?? "a tool"
            let toolInput = request["input"] as? [String: Any] ?? [:]
            let detail = ClaudeTurn.describe(tool: tool, input: toolInput)
            Task { @MainActor in onEvent(.needsPermission(requestID: id, tool: tool, detail: detail, input: toolInput)) }
        case "rate_limit_event":
            guard let info = message["rate_limit_info"] as? [String: Any], info["status"] as? String == "rejected" else { return }
            lock.lock()
            outcome.limitReached = true
            if let resets = info["resetsAt"] as? Double { outcome.limitResets = Date(timeIntervalSince1970: resets) }
            lock.unlock()
        case "result":
            let text = message["result"] as? String ?? ""
            let failed = message["is_error"] as? Bool ?? false
            lock.lock()
            gotResult = true
            outcome.failed = failed
            outcome.message = text
            // The program reports what the whole conversation has cost so far; this reply's share is the difference.
            if let total = message["total_cost_usd"] as? Double {
                (outcome.cost, outcome.costTotal) = costs.reply(reportedTotal: total)
            }
            if failed, (message["api_error_status"] as? Int == 429 || ClaudeTurn.looksLikeLimit(text)) { outcome.limitReached = true }
            // A limit warning earlier in a reply that then succeeded is not a stop.
            if !failed { outcome.limitReached = false }
            // Being told to stop is not a failure.
            if outcome.interrupted { outcome.failed = false; outcome.message = "" }
            working = false
            lastActivity = Date()
            outcome.model = model
            let ended = outcome
            outcome = Outcome()
            lock.unlock()
            // The program stays, waiting for the next message, so the next one reaches this same copy.
            Task { @MainActor in onEvent(.turnEnded(ended)) }
        default:
            break
        }
    }
}
