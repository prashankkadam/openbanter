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

/// One message sent to Claude Code and everything that comes back until it is done.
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
        case finished(Outcome)
    }

    struct Outcome {
        var failed = false
        var interrupted = false
        /// The subscription's usage limit stopped the reply.
        var limitReached = false
        var limitResets: Date?
        var message = ""
        var cost: Double?
        /// Claude Code has no record of this conversation (so it must be started, not continued).
        var unknownConversation = false
        /// Claude Code already has this conversation (so it must be continued, not started).
        var alreadyExists = false
    }

    struct Request {
        var directory: String
        var conversationID: String
        var continues: Bool
        var model: String
        var effort: String?
        var prompt: String
        /// Pictures and files sent with the message.
        var attachments: [URL] = []
        var extraInstructions: String?
        /// Set only for the paid fallback. Passed to the program privately, never written anywhere.
        var apiKey: String?
    }

    private let process = Process()
    private let input = Pipe()
    private var pending = Data()
    private var errors = Data()
    private var outcome = Outcome()
    private var gotResult = false
    private let lock = NSLock()

    /// The Claude Code program. (The override exists so the self-check can stand in a pretend one.)
    static var binaryOverride: String?
    static var binary: String? { binaryOverride ?? Tools.find("claude") }

    /// Words Claude Code uses when the plan's usage limit is what stopped it.
    static func looksLikeLimit(_ text: String) -> Bool {
        text.range(of: "hit your .{0,30}limit|usage limit|limit reached|out of (extra )?usage", options: [.regularExpression, .caseInsensitive]) != nil
    }

    /// The message as Claude Code takes it: pictures go in directly, other files are named so it can open them.
    static func content(text: String, attachments: [URL]) -> [[String: Any]] {
        var blocks: [[String: Any]] = []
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

    func start(_ request: Request, onEvent: @escaping @MainActor (Event) -> Void) {
        guard let binary = ClaudeTurn.binary else {
            var failed = Outcome()
            failed.failed = true
            failed.message = "Claude Code is not installed on this Mac, so Anthropic models can't use your subscription."
            Task { @MainActor in onEvent(.finished(failed)) }
            return
        }
        var arguments = ["-p", "--output-format", "stream-json", "--input-format", "stream-json", "--verbose",
                         "--include-partial-messages", "--permission-prompt-tool", "stdio",
                         "--disallowedTools", "mcp__plugin_voicemode_voicemode__converse,mcp__voicemode__converse",
                         "--model", request.model]
        if let effort = request.effort, effort != "default" { arguments += ["--effort", effort] }
        arguments += request.continues ? ["--resume", request.conversationID] : ["--session-id", request.conversationID]
        if let extra = request.extraInstructions, !extra.isEmpty { arguments += ["--append-system-prompt", extra] }

        // Start from a clean slate so nothing left in the environment decides who pays.
        var environment = ProcessInfo.processInfo.environment.filter { key, _ in
            !key.hasPrefix("CLAUDE") && !key.hasPrefix("ANTHROPIC_")
        }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        environment["PATH"] = ["\(home)/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin"].joined(separator: ":")
        if let key = request.apiKey { environment["ANTHROPIC_API_KEY"] = key }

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
            self.lock.lock()
            var final = self.outcome
            let complaints = String(data: self.errors, encoding: .utf8) ?? ""
            let gotResult = self.gotResult
            self.lock.unlock()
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
            Task { @MainActor in onEvent(.finished(failed)) }
            return
        }
        write(["type": "user", "message": ["role": "user", "content": ClaudeTurn.content(text: request.prompt, attachments: request.attachments)]])
    }

    private func write(_ object: [String: Any]) {
        guard var data = try? JSONSerialization.data(withJSONObject: object) else { return }
        data.append(10)
        try? input.fileHandleForWriting.write(contentsOf: data)
    }

    func answerPermission(requestID: String, allow: Bool, input toolInput: [String: Any]) {
        let reply: [String: Any] = allow
            ? ["behavior": "allow", "updatedInput": toolInput]
            : ["behavior": "deny", "message": "The user declined this action."]
        write(["type": "control_response", "response": ["subtype": "success", "request_id": requestID, "response": reply]])
    }

    func stop() {
        lock.lock()
        outcome.interrupted = true
        lock.unlock()
        try? input.fileHandleForWriting.close()
        if process.isRunning { process.interrupt() }
        let process = self.process
        DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
            if process.isRunning { process.terminate() }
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
        case "system":
            if message["subtype"] as? String == "init" {
                let source = message["apiKeySource"] as? String ?? "none"
                Task { @MainActor in onEvent(.billing(usingKey: source != "none")) }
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
            outcome.cost = message["total_cost_usd"] as? Double
            if failed, (message["api_error_status"] as? Int == 429 || ClaudeTurn.looksLikeLimit(text)) { outcome.limitReached = true }
            // A limit warning earlier in a reply that then succeeded is not a stop.
            if !failed { outcome.limitReached = false }
            lock.unlock()
            // Nothing more to send: closing the input lets the program finish.
            try? input.fileHandleForWriting.close()
        default:
            break
        }
    }
}
