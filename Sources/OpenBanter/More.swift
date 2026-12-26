import Foundation

// Questions, usage, to-do lists, connected tools, pictures in replies and agent choice:
// the plain data and the logic that needs no assistant.

/// One question the assistant asked, with the choices it offered.
struct AskedQuestion: Identifiable, Equatable {
    struct Choice: Identifiable, Equatable {
        var label: String
        var detail = ""
        /// What is sent back when this is picked.
        var value: String
        var id: String { value }
    }
    /// How the answer is filed: the field's key for OpenCode, the question's own words for Claude Code.
    var key: String
    var header = ""
    var text: String
    var choices: [Choice] = []
    /// More than one choice may be picked.
    var multiple = false
    /// The person may type something of their own instead.
    var allowsOther = true
    var id: String { key }
}

/// A set of questions the assistant is waiting on.
struct QuestionAsk: Identifiable {
    let id: String
    let sessionID: String
    var title = "The assistant has a question"
    var questions: [AskedQuestion]
    /// Set for Claude Code, which waits on this exact request until it is answered.
    var claudeRequestID: String?
    var claudeInput: [String: Any] = [:]

    /// Reads the questions out of Claude Code's question tool.
    static func fromClaude(requestID: String, sessionID: String, input: [String: Any]) -> QuestionAsk? {
        let questions = (input["questions"] as? [[String: Any]] ?? []).compactMap { entry -> AskedQuestion? in
            guard let text = entry["question"] as? String, !text.isEmpty else { return nil }
            let choices = (entry["options"] as? [[String: Any]] ?? []).compactMap { option -> AskedQuestion.Choice? in
                guard let label = option["label"] as? String else { return nil }
                return AskedQuestion.Choice(label: label, detail: option["description"] as? String ?? "", value: label)
            }
            return AskedQuestion(key: text, header: entry["header"] as? String ?? "", text: text, choices: choices,
                                 multiple: entry["multiSelect"] as? Bool ?? false)
        }
        guard !questions.isEmpty else { return nil }
        return QuestionAsk(id: requestID, sessionID: sessionID, questions: questions, claudeRequestID: requestID, claudeInput: input)
    }

    /// Reads one of OpenCode's forms.
    static func fromOpenCode(_ form: [String: Any]) -> QuestionAsk? {
        guard let id = form["id"] as? String, let sessionID = form["sessionID"] as? String else { return nil }
        let questions = (form["fields"] as? [[String: Any]] ?? []).compactMap { field -> AskedQuestion? in
            guard let key = field["key"] as? String, field["hidden"] as? Bool != true else { return nil }
            let type = field["type"] as? String ?? "string"
            var choices = (field["options"] as? [[String: Any]] ?? []).compactMap { option -> AskedQuestion.Choice? in
                guard let value = option["value"] as? String else { return nil }
                return AskedQuestion.Choice(label: option["label"] as? String ?? value, detail: option["description"] as? String ?? "", value: value)
            }
            if type == "boolean" { choices = [.init(label: "Yes", value: "true"), .init(label: "No", value: "false")] }
            let title = field["title"] as? String ?? ""
            let words = field["description"] as? String ?? ""
            return AskedQuestion(key: key, header: words.isEmpty ? "" : title, text: words.isEmpty ? (title.isEmpty ? key : title) : words,
                                 choices: choices, multiple: type.contains("multi") || type == "array",
                                 allowsOther: choices.isEmpty || field["custom"] as? Bool == true)
        }
        guard !questions.isEmpty else { return nil }
        let title = form["title"] as? String ?? ""
        return QuestionAsk(id: id, sessionID: sessionID, title: title.isEmpty || title == "Questions" ? "The assistant has a question" : title, questions: questions)
    }

    /// What goes back to Claude Code: its own questions, with the answers filed under each question's words.
    func claudeReply(_ answers: [String: [String]]) -> [String: Any] {
        var input = claudeInput
        var filed: [String: String] = [:]
        for question in questions { filed[question.key] = (answers[question.key] ?? []).joined(separator: ", ") }
        input["answers"] = filed
        return input
    }

    /// What goes back to OpenCode: each field's key with the value picked (a list where several may be picked).
    func openCodeReply(_ answers: [String: [String]]) -> [String: Any] {
        var filed: [String: Any] = [:]
        for question in questions {
            let picked = answers[question.key] ?? []
            if question.multiple { filed[question.key] = picked } else if let first = picked.first { filed[question.key] = first }
        }
        return filed
    }

    /// The question as it is said aloud.
    var spoken: String {
        guard let first = questions.first else { return "The assistant has a question. Please check the screen." }
        let choices = first.choices.map(\.label)
        let offered = choices.isEmpty ? "" : " The choices are: " + choices.joined(separator: ", ") + "."
        let more = questions.count > 1 ? " There are \(questions.count) questions." : ""
        return "The assistant asks: \(first.text)\(offered)\(more) Please answer on the screen."
    }
}

/// How full a conversation is and what it has cost.
struct UsageInfo: Equatable {
    /// How much of the assistant's room for the conversation is in use, and how much there is.
    var used: Int?
    var limit: Int?
    var cost: Double?
    /// Whether the cost is really charged (an API key) or only what it would be (a subscription covers it).
    var billed = true
    /// The part really charged to an API key, when only some of the conversation was.
    var onKey: Double?
    /// What the room is taken up by, largest first.
    var parts: [Part] = []
    struct Part: Equatable { var name: String; var tokens: Int }

    var percent: Int? {
        guard let used, let limit, limit > 0 else { return nil }
        return min(100, Int((Double(used) / Double(limit) * 100).rounded()))
    }

    /// The few words shown in the toolbar.
    var short: String {
        if let percent { return "\(percent)% full" }
        // A figure on its own reads as a bill, so it is shown only when it is one.
        if billed, let cost, cost > 0 { return UsageInfo.money(cost) }
        return "Usage"
    }

    /// What it has cost, in words that say what is a bill and what is not.
    var costLines: [String] {
        guard !billed else { return cost.map { $0 > 0 ? ["Cost so far: \(UsageInfo.money($0))"] : [] } ?? [] }
        var lines: [String] = []
        if let onKey, onKey > 0 { lines.append("Billed to your API key: about \(UsageInfo.money(onKey))") }
        if let cost, cost > 0 { lines.append("Whole conversation at API prices: \(UsageInfo.money(cost)). This is not a bill: your subscription covers everything not sent on the API key.") }
        return lines
    }

    static func money(_ amount: Double) -> String {
        amount < 0.01 ? "under 1¢" : String(format: "$%.2f", amount)
    }

    static func count(_ tokens: Int) -> String {
        tokens >= 1_000_000 ? String(format: "%.1fM", Double(tokens) / 1_000_000) : tokens >= 1000 ? "\(Int((Double(tokens) / 1000).rounded()))k" : "\(tokens)"
    }

    /// Reads Claude Code's own report of how full the conversation is.
    static func fromClaude(_ report: [String: Any], into old: UsageInfo?) -> UsageInfo {
        var info = old ?? UsageInfo()
        info.used = report["totalTokens"] as? Int ?? info.used
        info.limit = report["maxTokens"] as? Int ?? info.limit
        let parts = (report["categories"] as? [[String: Any]] ?? []).compactMap { entry -> Part? in
            guard let name = entry["name"] as? String, let tokens = entry["tokens"] as? Int, tokens > 0,
                  entry["kind"] as? String == "used" else { return nil }
            return Part(name: name, tokens: tokens)
        }
        if !parts.isEmpty { info.parts = parts.sorted { $0.tokens > $1.tokens } }
        return info
    }

    /// The size of one OpenCode reply's request: everything the model was sent plus what it wrote.
    static func size(ofTokens tokens: [String: Any]) -> Int {
        let cache = tokens["cache"] as? [String: Any] ?? [:]
        func number(_ value: Any?) -> Int { (value as? Int) ?? Int((value as? Double) ?? 0) }
        return number(tokens["input"]) + number(tokens["output"]) + number(cache["read"]) + number(cache["write"])
    }
}

/// One outside tool connection (an "MCP server") the assistant has, and whether it is working.
struct ToolServer: Identifiable, Equatable {
    enum State: String { case connected, starting, needsSignIn, failed, off }
    var name: String
    var state: State
    var problem = ""
    var tools: Int?
    var id: String { name }

    static func state(_ word: String) -> State {
        switch word.lowercased().replacingOccurrences(of: "_", with: "-") {
        case "connected": return .connected
        case "pending", "connecting": return .starting
        case "needs-auth": return .needsSignIn
        case "disabled": return .off
        default: return .failed
        }
    }

    /// Reads Claude Code's list. Only names and states are kept; connection settings are never read.
    static func fromClaude(_ list: [[String: Any]]) -> [ToolServer] {
        list.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            return ToolServer(name: name, state: state(entry["status"] as? String ?? ""), problem: entry["error"] as? String ?? "",
                              tools: (entry["tools"] as? [Any])?.count)
        }
    }

    static func fromOpenCode(_ list: [[String: Any]]) -> [ToolServer] {
        list.compactMap { entry in
            guard let name = entry["name"] as? String else { return nil }
            let status = entry["status"] as? [String: Any] ?? [:]
            return ToolServer(name: name, state: state(status["status"] as? String ?? ""), problem: status["error"] as? String ?? "")
        }
    }

    static func summary(_ list: [ToolServer]) -> String {
        if list.isEmpty { return "No outside tools are set up." }
        let working = list.filter { $0.state == .connected }.count
        let trouble = list.filter { $0.state == .failed || $0.state == .needsSignIn }.count
        return "\(working) of \(list.count) connected" + (trouble > 0 ? ", \(trouble) need attention" : "")
    }
}

/// One line of the assistant's own to-do list.
struct TodoItem: Identifiable, Equatable {
    enum State: String { case waiting, doing, done }
    var text: String
    var state: State
    var id: String { text }

    /// Reads the list out of a to-do tool's input, whichever assistant wrote it.
    static func from(toolInput input: [String: Any]) -> [TodoItem]? {
        guard let list = input["todos"] as? [[String: Any]] else { return nil }
        return list.compactMap { entry in
            guard let text = (entry["content"] as? String) ?? (entry["text"] as? String) ?? (entry["title"] as? String), !text.isEmpty else { return nil }
            let state: State
            switch (entry["status"] as? String ?? "").lowercased() {
            case "completed", "done": state = .done
            case "in_progress", "in-progress", "doing": state = .doing
            default: state = .waiting
            }
            return TodoItem(text: text, state: state)
        }
    }

    static func isTodoTool(_ name: String) -> Bool {
        ["todowrite", "todo_write", "todo", "update_todo_list"].contains(name.lowercased())
    }

    static func summary(_ list: [TodoItem]) -> String {
        let done = list.filter { $0.state == .done }.count
        let doing = list.first { $0.state == .doing }?.text
        return "To-do: \(done) of \(list.count) done" + (doing.map { " · now: \($0)" } ?? "")
    }
}

/// One of OpenCode's agents that can answer a conversation.
struct AgentChoice: Identifiable, Equatable {
    var id: String
    var name: String
    var summary: String

    /// The ones a person can pick: not helpers, not OpenCode's internal ones.
    static func from(_ list: [[String: Any]]) -> [AgentChoice] {
        list.compactMap { entry in
            guard let id = entry["id"] as? String, entry["mode"] as? String != "subagent", entry["hidden"] as? Bool != true else { return nil }
            let summary = (entry["description"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return AgentChoice(id: id, name: entry["name"] as? String ?? id.capitalized, summary: summary)
        }
    }
}

enum ReplyPictures {
    static let kinds = ["png", "jpg", "jpeg", "gif", "webp", "heic", "bmp", "tiff", "svg"]

    /// The pictures a reply points at: ones written as Markdown pictures, and picture files it names that are
    /// really there. Paths may be full, start at the home folder, or be relative to the conversation's folder.
    static func find(in text: String, folder: String, limit: Int = 6) -> [URL] {
        var found: [URL] = []
        func add(_ url: URL) { if !found.contains(url), found.count < limit { found.append(url) } }
        let source = text as NSString
        let whole = NSRange(location: 0, length: source.length)
        // A Markdown picture: ![words](path) or, for a path with spaces, ![words](<path>).
        if let pictures = try? NSRegularExpression(pattern: "!\\[[^\\]]*\\]\\(\\s*(?:<([^>]+)>|([^)\\s]+))[^)]*\\)") {
            for match in pictures.matches(in: text, range: whole) {
                let which = match.range(at: 1).location != NSNotFound ? 1 : 2
                let target = source.substring(with: match.range(at: which))
                if target.hasPrefix("http://") || target.hasPrefix("https://"), let url = URL(string: target) { add(url) }
                else if let url = file(target, folder: folder) { add(url) }
            }
        }
        let extensions = kinds.joined(separator: "|")
        if let paths = try? NSRegularExpression(pattern: "(?<![\\w/.~-])((?:~|\\.{1,2})?/?[\\w@%+.-]+(?:/[\\w@%+. -]*[\\w@%+-])*\\.(?:\(extensions)))(?![\\w/])", options: [.caseInsensitive]) {
            for match in paths.matches(in: text, range: whole) {
                if let url = file(source.substring(with: match.range(at: 1)), folder: folder) { add(url) }
            }
        }
        return found
    }

    static func file(_ written: String, folder: String) -> URL? {
        var path = written.removingPercentEncoding ?? written
        if path.hasPrefix("file://") { path = String(path.dropFirst(7)) }
        if path.hasPrefix("~") { path = FileManager.default.homeDirectoryForCurrentUser.path + path.dropFirst() }
        else if !path.hasPrefix("/") {
            guard !folder.isEmpty else { return nil }
            path = (folder as NSString).appendingPathComponent(path)
        }
        guard kinds.contains((path as NSString).pathExtension.lowercased()), FileManager.default.fileExists(atPath: path) else { return nil }
        return URL(fileURLWithPath: path).standardizedFileURL
    }
}

/// Deciding when the person is talking over the spoken reply.
enum TalkOver {
    /// Whether "let me interrupt by talking" is on. Off unless chosen, because through loudspeakers the
    /// microphone also hears the reply itself.
    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "talk-over") }
        set { UserDefaults.standard.set(newValue, forKey: "talk-over") }
    }
}
