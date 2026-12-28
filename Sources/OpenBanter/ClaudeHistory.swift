import Foundation

/// A Claude Code session found on this Mac that was started somewhere else, usually a terminal.
struct TerminalSession: Hashable {
    let id: String
    let file: String
    let directory: String
    let title: String
    let updated: Date
    let model: String?
    /// True when the title is a name you gave the session, not one made up from its content.
    var named = false
}

/// Reads the sessions Claude Code keeps on disk, so conversations started in a terminal
/// can be listed, read and continued here. Nothing is changed in those files.
enum ClaudeHistory {
    static var root: String { FileManager.default.homeDirectoryForCurrentUser.path + "/.claude/projects" }

    private static var remembered: [String: (changed: Date, session: TerminalSession?)] = [:]
    private static let lock = NSLock()

    /// The most recently used sessions, newest first. Safe to call off the main thread.
    static func recent(limit: Int = 150) -> [TerminalSession] {
        let files = FileManager.default
        var found: [(path: String, changed: Date)] = []
        for project in (try? files.contentsOfDirectory(atPath: root)) ?? [] {
            let folder = root + "/" + project
            for name in (try? files.contentsOfDirectory(atPath: folder)) ?? [] where name.hasSuffix(".jsonl") {
                let path = folder + "/" + name
                if let changed = (try? files.attributesOfItem(atPath: path))?[.modificationDate] as? Date {
                    found.append((path, changed))
                }
            }
        }
        found.sort { $0.changed > $1.changed }
        var result: [TerminalSession] = []
        for item in found {
            if result.count >= limit { break }
            lock.lock()
            let known = remembered[item.path]
            lock.unlock()
            let session: TerminalSession?
            if let known, known.changed == item.changed {
                session = known.session
            } else {
                session = describe(item.path, changed: item.changed)
                lock.lock()
                remembered[item.path] = (item.changed, session)
                lock.unlock()
            }
            // The folder may have been deleted since the session was last looked at.
            if let session, files.fileExists(atPath: session.directory) { result.append(session) }
        }
        return result
    }

    /// What Claude Code has on record as the cost of a whole session, from its latest note of it.
    /// Reads only the end of the file, which can be very large.
    static func recordedCost(in path: String) -> Double? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        try? handle.seek(toOffset: size > 8_000_000 ? size - 8_000_000 : 0)
        guard let data = try? handle.readToEnd() else { return nil }
        var end = data.endIndex
        let mark = Data("\"type\":\"cost-state\"".utf8)
        while let found = data.range(of: mark, options: .backwards, in: data.startIndex..<end) {
            let from = data[..<found.lowerBound].lastIndex(of: 10).map { $0 + 1 } ?? data.startIndex
            let to = data[found.upperBound...].firstIndex(of: 10) ?? data.endIndex
            if let record = try? JSONSerialization.jsonObject(with: data[from..<to]) as? [String: Any],
               record["type"] as? String == "cost-state", let total = record["totalCostUSD"] as? Double { return total }
            end = found.lowerBound
        }
        return nil
    }

    static func file(for id: String) -> String? {
        let files = FileManager.default
        for project in (try? files.contentsOfDirectory(atPath: root)) ?? [] {
            let path = "\(root)/\(project)/\(id).jsonl"
            if files.fileExists(atPath: path) { return path }
        }
        return nil
    }

    /// Reads just the two ends of a session file (they can be hundreds of megabytes) to learn
    /// its folder, title and model.
    private static func describe(_ path: String, changed: Date) -> TerminalSession? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let piece: UInt64 = 400_000
        try? handle.seek(toOffset: 0)
        let head = String(decoding: (try? handle.read(upToCount: Int(min(size, piece)))) ?? Data(), as: UTF8.self)
        var tail = head
        if size > piece {
            try? handle.seek(toOffset: size - piece)
            tail = String(decoding: (try? handle.readToEnd()) ?? Data(), as: UTF8.self)
        }
        guard let directory = lastValue(of: "cwd", in: head) ?? lastValue(of: "cwd", in: tail) else { return nil }
        // A session whose folder is gone cannot be continued.
        guard FileManager.default.fileExists(atPath: directory) else { return nil }
        // A name you gave the session (with /rename or --name) wins over the automatic title.
        let recorded = (lastValue(of: "customTitle", in: tail) ?? lastValue(of: "customTitle", in: head) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        // Claude Code sometimes records a typed command (such as "/login") as the name; that is not a real name.
        let given = recorded.hasPrefix("/") ? "" : recorded
        var title = given.isEmpty ? (lastValue(of: "aiTitle", in: tail) ?? lastValue(of: "aiTitle", in: head) ?? "") : given
        if title.isEmpty {
            // No title yet: use the first thing that was asked.
            for line in head.split(separator: "\n").prefix(400) {
                guard let data = line.data(using: .utf8), let record = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                      let text = userText(record)
                else { continue }
                title = text.split(separator: "\n").first.map(String.init) ?? text
                break
            }
        }
        if title.isEmpty { return nil }
        if title.count > 70 { title = String(title.prefix(70)) + "…" }
        let id = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        let model = lastValue(of: "model", in: tail, startingWith: "claude-")
        return TerminalSession(id: id, file: path, directory: directory, title: title, updated: changed, model: model, named: !given.isEmpty)
    }

    private static func lastValue(of key: String, in text: String, startingWith prefix: String = "") -> String? {
        guard let regex = try? NSRegularExpression(pattern: "\"\(key)\":(\"\(prefix)(?:[^\"\\\\]|\\\\.)*\")") else { return nil }
        let source = text as NSString
        guard let match = regex.matches(in: text, range: NSRange(location: 0, length: source.length)).last else { return nil }
        let quoted = source.substring(with: match.range(at: 1))
        return (try? JSONSerialization.jsonObject(with: Data(quoted.utf8), options: [.fragmentsAllowed])) as? String
    }

    /// What the person typed, or nil when the record is something else (a tool result, a system note).
    static func userText(_ record: [String: Any]) -> String? {
        guard record["type"] as? String == "user",
              record["isMeta"] as? Bool != true, record["isSidechain"] as? Bool != true,
              record["isCompactSummary"] as? Bool != true, record["toolUseResult"] == nil,
              let message = record["message"] as? [String: Any]
        else { return nil }
        var text = ""
        if let string = message["content"] as? String {
            text = string
        } else if let parts = message["content"] as? [[String: Any]] {
            if parts.contains(where: { $0["type"] as? String == "tool_result" }) { return nil }
            text = parts.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }
                .filter { !isWrittenByProgram($0) }.joined(separator: "\n\n")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.isEmpty || isWrittenByProgram(text) { return nil }
        return text
    }

    /// Lines Claude Code writes on the person's behalf (commands, reminders, news of helpers) start with one of these
    /// tags. A message of the person's own can start with a tag too, such as pasted text or a bit of HTML.
    static func isWrittenByProgram(_ text: String) -> Bool {
        let start = text.drop { $0.isWhitespace }
        guard start.first == "<" else { return false }
        return ["task-notification", "command-", "local-command", "bash-", "system-reminder", "user-prompt-submit-hook", "carried-over-conversation",
                "artifact-content-authored-by-others", "agent-message", "teammate-message"].contains { start.dropFirst().hasPrefix($0) }
    }

    /// A message the person sent while Claude Code was still working. It is recorded in a form of its own.
    static func queuedText(_ record: [String: Any]) -> (id: String, text: String)? {
        guard record["type"] as? String == "attachment", record["isSidechain"] as? Bool != true,
              let entry = record["attachment"] as? [String: Any], entry["type"] as? String == "queued_command",
              entry["commandMode"] as? String == "prompt", entry["isMeta"] as? Bool != true,
              (entry["origin"] as? [String: Any])?["kind"] as? String ?? "human" == "human"
        else { return nil }
        var text = entry["prompt"] as? String ?? ""
        if let parts = entry["prompt"] as? [[String: Any]] {
            text = parts.compactMap { $0["text"] as? String }.filter { !isWrittenByProgram($0) }.joined(separator: "\n\n")
        }
        text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !isWrittenByProgram(text) else { return nil }
        return (entry["source_uuid"] as? String ?? record["uuid"] as? String ?? UUID().uuidString, text)
    }

    /// The id Claude Code gave the person's most recent message in a session: the point "undo" goes back to.
    static func lastUserMessageID(in path: String) -> String? {
        guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { return nil }
        for line in text.split(separator: "\n").reversed() where line.contains("\"type\":\"user\"") {
            guard let record = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                  userText(record) != nil, let id = record["uuid"] as? String else { continue }
            return id
        }
        return nil
    }

    struct Loaded {
        var lines: [ClaudeConversation.Line] = []
        var model: String?
        var directory: String?
        /// True when only the latest part of a very long session is shown.
        var shortened = false
    }

    /// Goes through a session file one record at a time, without holding the whole file in memory.
    static func eachRecord(in path: String, _ take: ([String: Any]) -> Void) {
        guard let handle = FileHandle(forReadingAtPath: path) else { return }
        defer { try? handle.close() }
        func read(_ line: Data) {
            autoreleasepool {
                if let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { take(record) }
            }
        }
        var pending = Data()
        while let chunk = try? handle.read(upToCount: 4_000_000), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 10) {
                if newline > start { read(pending.subdata(in: start..<newline)) }
                start = newline + 1
            }
            pending.removeSubrange(pending.startIndex..<start)
        }
        if !pending.isEmpty { read(pending) }
    }

    /// Reads a whole session into the simple form the app shows: what was said, the replies, and tools used.
    static func load(_ path: String, keep: Int = 400) -> Loaded {
        var loaded = Loaded()
        guard let handle = FileHandle(forReadingAtPath: path) else { return loaded }
        defer { try? handle.close() }
        var pending = Data()
        var count = 0
        let plainRecord = Data("{\"type\":\"".utf8)
        let userRecord = Data("{\"type\":\"user\"".utf8)
        let assistantRecord = Data("{\"type\":\"assistant\"".utf8)
        let attachmentRecord = Data("{\"type\":\"attachment\"".utf8)
        var asked: Set<String> = []
        var latestAsked: ClaudeConversation.Line?

        func take(_ line: Data) {
            // Most of a session file is bookkeeping; those records name their kind first and are skipped unread.
            if line.starts(with: plainRecord), !line.starts(with: userRecord), !line.starts(with: assistantRecord), !line.starts(with: attachmentRecord) { return }
            guard let record = try? JSONSerialization.jsonObject(with: line) as? [String: Any] else { return }
            if loaded.directory == nil, let cwd = record["cwd"] as? String { loaded.directory = cwd }
            if record["isSidechain"] as? Bool == true { return }
            let id = record["uuid"] as? String ?? "line-\(count)"
            switch record["type"] as? String {
            case "user":
                guard let text = userText(record), asked.insert(id).inserted else { return }
                loaded.lines.append(.init(id: id, role: "user", text: text))
                latestAsked = loaded.lines.last
            case "attachment":
                guard let (queued, text) = queuedText(record), asked.insert(queued).inserted else { return }
                loaded.lines.append(.init(id: queued, role: "user", text: text))
                latestAsked = loaded.lines.last
            case "assistant":
                guard let message = record["message"] as? [String: Any] else { return }
                if let model = message["model"] as? String, model.hasPrefix("claude-") { loaded.model = model }
                for (index, part) in (message["content"] as? [[String: Any]] ?? []).enumerated() {
                    switch part["type"] as? String {
                    case "text":
                        let text = (part["text"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                        if !text.isEmpty { loaded.lines.append(.init(id: "\(id)-\(index)", role: "assistant", text: text)) }
                    case "tool_use":
                        let name = part["name"] as? String ?? "a tool"
                        let detail = ClaudeTurn.describe(tool: name, input: part["input"] as? [String: Any] ?? [:])
                        loaded.lines.append(.init(id: "\(id)-\(index)", role: "note", text: detail.isEmpty ? "Used \(name)" : "Used \(name): \(detail)"))
                    default:
                        break
                    }
                }
            default:
                return
            }
            count += 1
            if loaded.lines.count > keep * 2 {
                loaded.lines.removeFirst(loaded.lines.count - keep)
                loaded.shortened = true
            }
        }

        while let chunk = try? handle.read(upToCount: 4_000_000), !chunk.isEmpty {
            pending.append(chunk)
            var start = pending.startIndex
            while let newline = pending[start...].firstIndex(of: 10) {
                if newline > start { take(pending.subdata(in: start..<newline)) }
                start = newline + 1
            }
            pending.removeSubrange(pending.startIndex..<start)
        }
        if !pending.isEmpty { take(pending) }
        if loaded.lines.count > keep {
            loaded.lines.removeFirst(loaded.lines.count - keep)
            loaded.shortened = true
        }
        if loaded.shortened {
            // After hours of work on one request, the latest part may hold nothing you said: show what was asked for above it.
            if let latestAsked, !loaded.lines.contains(where: { $0.role == "user" }) {
                loaded.lines.insert(contentsOf: [latestAsked, .init(id: "between", role: "note", text: "A long stretch of work on this is left out here.")], at: 0)
            }
            loaded.lines.insert(.init(id: "earlier", role: "note", text: "This is a long session; only its latest part is shown here. Claude Code still has all of it."), at: 0)
        }
        return loaded
    }
}
