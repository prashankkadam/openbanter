import AppKit
import Foundation

// Helper agents, slash commands and plan review: the same three things for Claude Code and for OpenCode.

/// One helper the assistant started: an agent working on part of the job, or a command left running in the background.
struct HelperTask: Identifiable, Equatable {
    enum Status: String { case working, done, failed, stopped }
    let id: String
    var title: String
    /// What kind of helper it is, in the assistant's own words (for example "explore" or "general-purpose").
    var kind: String
    /// The latest thing it was seen doing.
    var detail = ""
    var status = Status.working
    /// True when the assistant carried on without waiting for it.
    var background = false
    var started = Date()
    var ended: Date?
    /// What it was asked to do.
    var prompt = ""
    /// What it reported back when it finished.
    var report = ""
    var steps = 0
    /// For OpenCode: the helper's own conversation, whose messages can be read.
    var childSessionID: String?

    /// Whether it still belongs on screen: anything working, and anything that ended a short while ago.
    func isRecent(now: Date = Date()) -> Bool {
        status == .working || now.timeIntervalSince(ended ?? started) < 600
    }
}

/// A change to a helper, as Claude Code reports it. Empty fields mean "no news".
struct HelperUpdate {
    var id: String
    var title: String?
    var kind: String?
    var detail: String?
    var status: HelperTask.Status?
    var background: Bool?
    var prompt: String?
    var report: String?
    var steps: Int?

    /// Reads one of Claude Code's "system" messages about a task. Nil for anything that is not a helper the
    /// person would care about (for example a command run by a helper, which the helper itself reports on).
    static func from(_ message: [String: Any]) -> HelperUpdate? {
        guard message["type"] as? String == "system", let subtype = message["subtype"] as? String,
              let id = message["task_id"] as? String, message["owned_by_subagent"] as? Bool != true else { return nil }
        var update = HelperUpdate(id: id)
        switch subtype {
        case "task_started":
            let type = message["task_type"] as? String ?? ""
            let background = message["is_backgrounded"] as? Bool ?? false
            // Agents always count. A plain command counts only when it was left running in the background.
            guard type.contains("agent") || background else { return nil }
            update.title = message["description"] as? String ?? "Helper"
            update.kind = message["subagent_type"] as? String ?? (type.contains("bash") ? "command" : "agent")
            update.background = background
            update.prompt = message["prompt"] as? String
            update.status = .working
        case "task_progress":
            update.detail = message["description"] as? String
            update.steps = (message["usage"] as? [String: Any])?["tool_uses"] as? Int
        case "task_updated":
            guard let patch = message["patch"] as? [String: Any], let status = patch["status"] as? String else { return nil }
            update.status = HelperUpdate.status(status)
        case "task_notification":
            update.status = HelperUpdate.status(message["status"] as? String ?? "completed")
            update.report = (message["handback_report"] as? [String: Any])?["text"] as? String ?? message["summary"] as? String
            update.steps = (message["usage"] as? [String: Any])?["tool_uses"] as? Int
        default:
            return nil
        }
        return update
    }

    static func status(_ word: String) -> HelperTask.Status {
        switch word {
        case "completed", "succeeded", "done": return .done
        case "running", "pending", "in_progress": return .working
        case "killed", "stopped", "cancelled", "interrupted": return .stopped
        default: return .failed
        }
    }

    func applied(to list: [HelperTask]) -> [HelperTask] {
        var list = list
        let index: Int
        if let found = list.firstIndex(where: { $0.id == id }) {
            index = found
        } else {
            // News about a helper never seen starting is only worth a row if it says what the helper is.
            guard let title else { return list }
            list.append(HelperTask(id: id, title: title, kind: kind ?? "agent"))
            index = list.count - 1
        }
        if let title { list[index].title = title }
        if let kind { list[index].kind = kind }
        if let detail, !detail.isEmpty { list[index].detail = detail }
        if let background { list[index].background = background }
        if let prompt, !prompt.isEmpty { list[index].prompt = prompt }
        if let report, !report.isEmpty { list[index].report = report }
        if let steps { list[index].steps = steps }
        if let status, list[index].status != status {
            list[index].status = status
            list[index].ended = status == .working ? nil : Date()
        }
        return list
    }
}

/// Something that can be typed after a slash.
struct SlashCommand: Identifiable, Hashable {
    enum Kind: String { case app, command, skill }
    var name: String
    var summary: String
    /// What goes after the name, if the command says.
    var hint = ""
    var kind = Kind.command
    /// For an OpenCode skill: the id it is switched on with.
    var skillID: String?
    var id: String { kind.rawValue + ":" + name }

    /// The ones the app itself answers, the same for every assistant.
    static let appCommands = [
        SlashCommand(name: "plan", summary: "Plan first: the assistant shows a plan and waits for your approval before changing anything", hint: "[what to plan]", kind: .app),
        SlashCommand(name: "compact", summary: "Shorten the conversation so far into a summary, to free up room", kind: .app),
        SlashCommand(name: "undo", summary: "Undo the changes the assistant's last reply made to your files", kind: .app),
        SlashCommand(name: "branch", summary: "Copy this conversation into a new one, to try a different direction", kind: .app),
    ]

    /// Splits "/name the rest" into its two parts. Nil when the text is not a slash command.
    static func parse(_ text: String) -> (name: String, rest: String)? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/"), trimmed.count > 1 else { return nil }
        let body = trimmed.dropFirst()
        let name = body.prefix { !$0.isWhitespace }
        guard !name.isEmpty, name.range(of: "^[A-Za-z0-9][A-Za-z0-9:_.-]*$", options: .regularExpression) != nil else { return nil }
        return (String(name), body.dropFirst(name.count).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// The commands to offer while this is being typed: only while the name itself is being typed.
    static func matches(for draft: String, in all: [SlashCommand]) -> [SlashCommand] {
        guard draft.hasPrefix("/"), !draft.contains(where: \.isWhitespace) else { return [] }
        let typed = draft.dropFirst().lowercased()
        if typed.isEmpty { return all }
        let starts = all.filter { $0.name.lowercased().hasPrefix(typed) }
        let inside = all.filter { !$0.name.lowercased().hasPrefix(typed) && $0.name.lowercased().contains(typed) }
        return starts + inside
    }

    /// Reads Claude Code's own list.
    static func fromClaude(_ list: [[String: Any]]) -> [SlashCommand] {
        list.compactMap { entry in
            guard let name = entry["name"] as? String, !name.isEmpty else { return nil }
            var summary = entry["description"] as? String ?? ""
            if let ending = entry["descriptionEnding"] as? String, !ending.isEmpty, summary.hasSuffix(ending) {
                summary = String(summary.dropLast(ending.count))
            }
            return SlashCommand(name: name, summary: summary, hint: entry["argumentHint"] as? String ?? "", kind: .command)
        }
    }

    /// The app's own commands first, then the assistant's, without repeats.
    static func merged(_ fromAssistant: [SlashCommand]) -> [SlashCommand] {
        var seen = Set(appCommands.map { $0.name.lowercased() })
        var all = appCommands
        for command in fromAssistant where seen.insert(command.name.lowercased()).inserted { all.append(command) }
        return all
    }
}

/// A plan the assistant wants approved before it starts changing things.
struct PlanReview: Identifiable {
    let id: String
    let sessionID: String
    var plan: String
    /// Set for Claude Code, which waits on this exact question until it is answered.
    var claudeRequestID: String?
    var claudeInput: [String: Any] = [:]
}

enum Spoken {
    /// Of a reply's pieces, the ones not yet read out. `total` is how many pieces the assistant has said in the
    /// whole conversation and `already` how many of those were read out before; nil means nothing is known yet.
    static func unspoken(_ pieces: [String], total: Int, already: Int?) -> [String] {
        guard let already, already <= total else { return pieces }
        return Array(pieces.suffix(min(pieces.count, total - already)))
    }
}
