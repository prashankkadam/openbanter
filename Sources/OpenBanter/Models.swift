import Foundation

struct SessionInfo: Identifiable, Hashable {
    let id: String
    var title: String
    var directory: String
    var updated: Date
    var modelID: String?
    var providerID: String?
    var variant: String?
    /// True when this conversation runs through Claude Code instead of OpenCode.
    var isClaude = false

    /// A Claude Code session started outside the app (usually in a terminal).
    init(terminal session: TerminalSession) {
        id = session.id
        title = session.title
        directory = session.directory
        updated = session.updated
        modelID = session.model
        providerID = "anthropic"
        variant = nil
        isClaude = true
    }

    init(claude conversation: ClaudeConversation) {
        id = conversation.id
        title = conversation.title
        directory = conversation.directory
        updated = conversation.updated
        modelID = conversation.modelID
        providerID = "anthropic"
        variant = conversation.effort
        isClaude = true
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String else { return nil }
        // Conversations started by helper agents have a parent; hide them from the list.
        if json["parentID"] is String { return nil }
        self.id = id
        self.title = (json["title"] as? String) ?? "New conversation"
        self.directory = ((json["location"] as? [String: Any])?["directory"] as? String) ?? ""
        let time = json["time"] as? [String: Any]
        let millis = (time?["updated"] as? Double) ?? (time?["created"] as? Double) ?? 0
        self.updated = Date(timeIntervalSince1970: millis / 1000)
        let model = json["model"] as? [String: Any]
        self.modelID = model?["id"] as? String
        self.providerID = model?["providerID"] as? String
        self.variant = model?["variant"] as? String
    }

    var folderName: String {
        directory.isEmpty ? "" : URL(fileURLWithPath: directory).lastPathComponent
    }
}

struct ModelInfo: Identifiable, Hashable {
    /// The model's own id. Two providers can offer the same one, so it is not unique.
    let modelID: String
    let providerID: String
    /// Unique across providers; used to tell menu rows apart.
    var id: String { "\(providerID)/\(modelID)" }
    let name: String
    /// Effort levels this model offers (for example low, medium, high). Empty when it has none.
    let efforts: [String]
    /// How much the model can hold in one conversation, when OpenCode says.
    var contextLimit: Int?
    /// How long one reply can be, and how much can be sent at once when that is less than the whole.
    var outputLimit: Int?
    var inputLimit: Int?

    init?(json: [String: Any]) {
        func limit(_ name: String) -> Int? {
            let value = (json["limit"] as? [String: Any])?[name]
            return (value as? Int) ?? (value as? Double).map(Int.init)
        }
        contextLimit = limit("context")
        outputLimit = limit("output")
        inputLimit = limit("input")
        guard let id = json["id"] as? String, let provider = json["providerID"] as? String else { return nil }
        self.efforts = (json["variants"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        self.modelID = id
        self.providerID = provider
        self.name = (json["name"] as? String) ?? id
    }
}

struct PermissionRequest: Identifiable {
    let id: String
    let sessionID: String
    let action: String
    let resources: [String]
    let message: String?
    /// Set for a question from Claude Code: the tool it wants to use and what it would do with it.
    var claudeTool: String?
    var claudeInput: [String: Any] = [:]

    init(claudeRequest id: String, sessionID: String, tool: String, detail: String, input: [String: Any]) {
        self.id = id
        self.sessionID = sessionID
        self.action = "use \(tool)"
        self.resources = detail.isEmpty ? [] : [detail]
        self.message = nil
        self.claudeTool = tool
        self.claudeInput = input
    }

    init?(json: [String: Any]) {
        guard let id = json["id"] as? String, let sessionID = json["sessionID"] as? String else { return nil }
        self.id = id
        self.sessionID = sessionID
        self.action = (json["action"] as? String) ?? "an action"
        self.resources = (json["resources"] as? [Any] ?? []).map { item in
            if let text = item as? String { return text }
            if let data = try? JSONSerialization.data(withJSONObject: item),
               let text = String(data: data, encoding: .utf8) { return text }
            return "\(item)"
        }
        self.message = json["message"] as? String
    }
}

/// One thing shown in the conversation: something you said, a reply, or a note about a tool being used.
struct ChatItem: Identifiable, Equatable {
    enum Role { case user, assistant, note }

    let id: String
    let role: Role
    var text: String
    /// Names of pictures and files sent with the message.
    var attachments: [String] = []

    static func items(fromMessage json: [String: Any]) -> [ChatItem] {
        guard let id = json["id"] as? String, let type = json["type"] as? String else { return [] }
        switch type {
        case "user":
            let text = (json["text"] as? String) ?? ""
            let names = (json["files"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            return text.isEmpty && names.isEmpty ? [] : [ChatItem(id: id, role: .user, text: text, attachments: names)]
        case "assistant":
            var items: [ChatItem] = []
            var text = ""
            var index = 0
            func flush() {
                let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    items.append(ChatItem(id: "\(id)-\(index)", role: .assistant, text: trimmed))
                    index += 1
                }
                text = ""
            }
            for part in (json["content"] as? [[String: Any]] ?? []) {
                let partType = (part["type"] as? String) ?? ""
                switch partType {
                case "text":
                    text += (text.isEmpty ? "" : "\n\n") + ((part["text"] as? String) ?? "")
                case "reasoning":
                    continue
                default:
                    flush()
                    let name = (part["name"] as? String) ?? (part["tool"] as? String) ?? partType
                    items.append(ChatItem(id: "\(id)-\(index)", role: .note, text: "Used \(name)"))
                    index += 1
                }
            }
            flush()
            return items
        case "synthetic":
            // Earlier conversation this app carried in. The text itself is long; a line says it is there.
            guard (json["metadata"] as? [String: Any])?["openbanter"] as? String == "handover" else { return [] }
            return [ChatItem(id: id, role: .note, text: json["description"] as? String ?? "The earlier conversation was carried over.")]
        default:
            return []
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}
