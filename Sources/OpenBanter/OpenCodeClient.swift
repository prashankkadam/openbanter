import Foundation

/// Talks to the OpenCode background service that already runs on this Mac.
/// The app keeps no configuration of its own: models, keys, conversations and
/// permissions all live in that service, so they are the same as in the terminal.
final class OpenCodeClient {
    enum ClientError: LocalizedError {
        case serviceNotFound(String)
        case http(Int, String)

        var errorDescription: String? {
            switch self {
            case .serviceNotFound(let why): return "Could not reach OpenCode: \(why)"
            case .http(let code, let body): return "OpenCode answered \(code): \(body)"
            }
        }
    }

    private(set) var baseURL: URL
    private let authHeader: String
    private let session: URLSession
    /// For the few requests that take minutes to answer.
    private let patientSession: URLSession

    private init(baseURL: URL, password: String) {
        self.baseURL = baseURL
        self.authHeader = "Basic " + Data("opencode:\(password)".utf8).base64EncodedString()
        let config = URLSessionConfiguration.default
        config.timeoutIntervalForRequest = 60
        config.timeoutIntervalForResource = 60 * 60 * 24
        self.session = URLSession(configuration: config)
        config.timeoutIntervalForRequest = 900
        self.patientSession = URLSession(configuration: config)
    }

    /// Finds the running service (starting it if needed) and reads its local password.
    static func connect() async throws -> OpenCodeClient {
        guard let binary = Tools.find("opencode") else {
            throw ClientError.serviceNotFound("the opencode command is not installed")
        }
        var status = try await Tools.run(binary, ["service", "status"])
        var url = firstURL(in: status.output)
        if url == nil {
            let started = try await Tools.run(binary, ["service", "start"], timeout: 60)
            url = firstURL(in: started.output)
            // A service that has just been started can take a moment to answer.
            for _ in 0..<10 where url == nil {
                status = try await Tools.run(binary, ["service", "status"])
                url = firstURL(in: status.output)
                if url == nil {
                    if started.output.contains("Error") { break }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                }
            }
            if url == nil {
                // Say what OpenCode itself said, not just that it did not work.
                let lines = (started.output + "\n" + started.errorOutput + "\n" + status.output + "\n" + status.errorOutput)
                    .split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
                // The line that names a cause is the useful one; "process exited" on its own says little.
                let said = lines.first { $0.contains("EACCES") || $0.lowercased().contains("permission denied") }
                    ?? lines.first { $0.hasPrefix("Error") && !$0.contains("process exited") }
                    ?? lines.first { $0.contains("Error") }
                throw ClientError.serviceNotFound("its background service did not start. " + (said ?? "It gave no reason."))
            }
        }
        guard let url else {
            throw ClientError.serviceNotFound("the background service did not report an address")
        }
        let file = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".config/opencode/service.json")
        guard let data = try? Data(contentsOf: file),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let password = json["password"] as? String
        else {
            throw ClientError.serviceNotFound("could not read the service password file")
        }
        return OpenCodeClient(baseURL: url, password: password)
    }

    private static func firstURL(in text: String) -> URL? {
        for line in text.split(separator: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("http://") || trimmed.hasPrefix("https://") {
                return URL(string: trimmed)
            }
        }
        return nil
    }

    // MARK: - Requests

    private func request(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil) -> URLRequest {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)!
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        var request = URLRequest(url: components.url!)
        request.httpMethod = method
        request.setValue(authHeader, forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(withJSONObject: body)
        }
        return request
    }

    @discardableResult
    private func send(_ method: String, _ path: String, query: [String: String] = [:], body: Any? = nil, patient: Bool = false) async throws -> Any? {
        let (data, response) = try await (patient ? patientSession : session).data(for: request(method, path, query: query, body: body))
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard (200..<300).contains(code) else {
            throw ClientError.http(code, String(data: data.prefix(300), encoding: .utf8) ?? "")
        }
        if data.isEmpty { return nil }
        return try? JSONSerialization.jsonObject(with: data)
    }

    private func dataArray(_ value: Any?) -> [[String: Any]] {
        ((value as? [String: Any])?["data"] as? [[String: Any]]) ?? []
    }

    // MARK: - Conversations

    func renameSession(_ id: String, title: String) async throws {
        try await send("PATCH", "api/session/\(id)", body: ["title": title])
    }

    func deleteSession(_ id: String) async throws {
        try await send("DELETE", "api/session/\(id)")
    }

    func listSessions() async throws -> [SessionInfo] {
        let result = try await send("GET", "api/session", query: ["limit": "100"])
        return dataArray(result).compactMap(SessionInfo.init(json:))
    }

    func createSession(directory: String) async throws -> SessionInfo? {
        // OpenCode can only put files back (undo) when it is given the folder's true path, not one that
        // goes through a link, such as /tmp or a linked project folder.
        let directory = OpenCodeClient.truePath(directory)
        let result = try await send("POST", "api/session", body: ["location": ["directory": directory]])
        guard let json = (result as? [String: Any])?["data"] as? [String: Any] else { return nil }
        return SessionInfo(json: json)
    }

    static func truePath(_ path: String) -> String {
        guard !path.isEmpty, let resolved = realpath(path, nil) else { return path }
        defer { free(resolved) }
        return String(cString: resolved)
    }

    /// Messages for one conversation, oldest first.
    func listMessages(sessionID: String) async throws -> [ChatItem] {
        let result = try await send("GET", "api/session/\(sessionID)/message", query: ["limit": "200"])
        return dataArray(result).reversed().flatMap(ChatItem.items(fromMessage:))
    }

    func prompt(sessionID: String, text: String, files: [Attachment] = []) async throws {
        var body: [String: Any] = ["text": text]
        if !files.isEmpty {
            body["files"] = files.map { ["uri": $0.url.absoluteString, "name": $0.name] }
        }
        try await send("POST", "api/session/\(sessionID)/prompt", body: body)
    }

    func interrupt(sessionID: String) async throws {
        try await send("POST", "api/session/\(sessionID)/interrupt")
    }

    // MARK: - Helper agents, slash commands, plan mode

    /// The conversations helper agents were given by this one, as OpenCode describes them.
    func listChildren(of id: String) async throws -> [[String: Any]] {
        dataArray(try await send("GET", "api/session", query: ["parentID": id, "limit": "100"]))
    }

    func sessionDetails(_ id: String) async throws -> [String: Any] {
        ((try await send("GET", "api/session/\(id)")) as? [String: Any])?["data"] as? [String: Any] ?? [:]
    }

    /// What can be typed after a slash: OpenCode's commands, then its skills.
    func listSlashCommands(directory: String) async -> [SlashCommand] {
        let query = directory.isEmpty ? [:] : ["location[directory]": directory]
        let commands = dataArray(try? await send("GET", "api/command", query: query)).compactMap { entry -> SlashCommand? in
            guard let name = entry["name"] as? String else { return nil }
            return SlashCommand(name: name, summary: entry["description"] as? String ?? "", kind: .command)
        }
        let skills = dataArray(try? await send("GET", "api/skill", query: query)).compactMap { entry -> SlashCommand? in
            guard let id = entry["id"] as? String else { return nil }
            let summary = (entry["description"] as? String ?? "").split(separator: "\n").first.map(String.init) ?? ""
            return SlashCommand(name: id, summary: summary, kind: .skill, skillID: id)
        }
        return commands + skills
    }

    func runCommand(sessionID: String, name: String, text: String) async throws {
        try await send("POST", "api/session/\(sessionID)/command", body: ["name": name, "text": text])
    }

    func activateSkill(sessionID: String, id: String) async throws {
        try await send("POST", "api/experimental/session/\(sessionID)/skill", body: ["id": id])
    }

    func compact(sessionID: String) async throws {
        try await send("POST", "api/session/\(sessionID)/compact", body: [String: Any]())
    }

    /// Switches which of OpenCode's agents answers: "plan" only reads and plans, "build" makes changes.
    func switchAgent(sessionID: String, agent: String) async throws {
        try await send("POST", "api/session/\(sessionID)/agent", body: ["agent": agent])
    }

    // MARK: - Questions, undo, branch, usage, tools, agents

    /// A conversation's messages as OpenCode stores them, newest first.
    func rawMessages(sessionID: String, limit: Int = 60) async throws -> [[String: Any]] {
        dataArray(try await send("GET", "api/session/\(sessionID)/message", query: ["limit": "\(limit)"]))
    }

    /// Questions the assistant is waiting on in a conversation.
    func listForms(sessionID: String) async -> [[String: Any]] {
        dataArray(try? await send("GET", "api/session/\(sessionID)/form"))
    }

    func replyForm(sessionID: String, formID: String, answer: [String: Any]) async throws {
        try await send("POST", "api/session/\(sessionID)/form/\(formID)/reply", body: ["answer": answer])
    }

    func cancelForm(sessionID: String, formID: String) async throws {
        try await send("DELETE", "api/session/\(sessionID)/form/\(formID)")
    }

    /// Makes a second conversation with the same history, separate from here on.
    func fork(sessionID: String) async throws -> String? {
        let result = try await send("POST", "api/session/\(sessionID)/fork", body: [String: Any]())
        return ((result as? [String: Any])?["data"] as? [String: Any])?["id"] as? String
    }

    /// Takes the conversation back to just before a message of the person's, putting files back too where
    /// OpenCode kept a copy (it does in git projects). Returns the files it put back.
    func undo(sessionID: String, toBefore messageID: String) async throws -> [String] {
        let result = try await send("POST", "api/session/\(sessionID)/revert/stage", body: ["messageID": messageID, "files": true])
        let data = (result as? [String: Any])?["data"] as? [String: Any] ?? [:]
        try await send("POST", "api/session/\(sessionID)/revert/commit", body: [String: Any]())
        return (data["files"] as? [[String: Any]] ?? []).compactMap { $0["file"] as? String }
    }

    /// Outside tool connections for a folder. Only names and states are read.
    func listTools(directory: String) async -> [ToolServer] {
        let query = directory.isEmpty ? [:] : ["location[directory]": directory]
        return ToolServer.fromOpenCode(dataArray(try? await send("GET", "api/mcp", query: query)))
    }

    func listAgents() async -> [AgentChoice] {
        AgentChoice.from(dataArray(try? await send("GET", "api/agent")))
    }

    // MARK: - Standing notes for a conversation

    func setInstruction(sessionID: String, key: String, value: String) async throws {
        try await send("PUT", "api/experimental/session/\(sessionID)/instructions/entries/\(key)", body: ["value": value])
    }

    func removeInstruction(sessionID: String, key: String) async throws {
        try await send("DELETE", "api/experimental/session/\(sessionID)/instructions/entries/\(key)")
    }

    // MARK: - Carrying a conversation over

    /// Clears away working sessions left behind when the app was quit in the middle of something.
    func removeWorkingSessions() async {
        for entry in dataArray(try? await send("GET", "api/session", query: ["limit": "100"])) where entry["title"] as? String == OpenCodeClient.workingTitle {
            guard let id = entry["id"] as? String, let created = (entry["time"] as? [String: Any])?["created"] as? Double,
                  Date().timeIntervalSince1970 - created / 1000 > 3600 else { continue }
            try? await deleteSession(id)
        }
    }

    /// Every message of a conversation, oldest first.
    func allMessages(sessionID: String) async throws -> [[String: Any]] {
        var found: [[String: Any]] = []
        var query = ["limit": "200", "order": "asc"]
        for _ in 0..<500 {
            let result = try await send("GET", "api/session/\(sessionID)/message", query: query) as? [String: Any]
            let page = result?["data"] as? [[String: Any]] ?? []
            found += page
            guard page.count == 200, let next = (result?["cursor"] as? [String: Any])?["next"] as? String else { break }
            query = ["limit": "200", "cursor": next]
        }
        return found
    }

    /// Adds text to a conversation for the model to know, without asking for a reply. It is read with the next message.
    func addBackground(sessionID: String, text: String, description: String) async throws {
        try await send("POST", "api/session/\(sessionID)/synthetic",
                       body: ["text": text, "description": description, "metadata": ["openbanter": "handover"], "resume": false])
    }

    /// The size, in tokens, of background text a conversation has been given but not read yet.
    func waitingBackground(sessionID: String) async -> Int {
        dataArray(try? await send("GET", "api/session/\(sessionID)/inbox")).reduce(0) { sum, entry in
            sum + Handover.tokens((entry["payload"] as? [String: Any])?["text"] as? String ?? "")
        }
    }

    /// The name of the short-lived sessions used for work of the app's own. They are never listed.
    static let workingTitle = "OpenBanter working copy (temporary)"

    /// A session for writing one-off texts with a model. Delete it afterwards.
    func startWorkingSession(directory: String, model: ModelInfo) async throws -> String {
        guard let created = try await createSession(directory: directory) else { throw ClientError.http(0, "no session was created") }
        do {
            try await renameSession(created.id, title: OpenCodeClient.workingTitle)
            // Rewriting needs little thought, and it is many times quicker this way.
            try await switchModel(sessionID: created.id, model: model, effort: ["none", "minimal", "low"].first(where: model.efforts.contains))
        } catch {
            try? await deleteSession(created.id)
            throw error
        }
        return created.id
    }

    /// Has a session's model write something, without tools and without it becoming part of the conversation.
    func write(sessionID: String, prompt: String) async throws -> String {
        let result = try await send("POST", "api/session/\(sessionID)/generate", body: ["prompt": prompt], patient: true)
        return ((result as? [String: Any])?["data"] as? [String: Any])?["text"] as? String ?? ""
    }

    // MARK: - Models

    func listModels() async throws -> [ModelInfo] {
        // The service returns provider settings alongside each model. Only the
        // id and display name are read; nothing else is kept.
        let result = try await send("GET", "api/model")
        return dataArray(result).compactMap(ModelInfo.init(json:))
    }

    /// The model a brand-new conversation uses until you pick another.
    func defaultModel() async throws -> ModelInfo? {
        let result = try await send("GET", "api/model/default")
        guard let json = (result as? [String: Any])?["data"] as? [String: Any] else { return nil }
        return ModelInfo(json: json)
    }

    /// The Anthropic API key OpenCode is set up with. Fetched only at the moment it is needed
    /// and handed straight to Claude Code; never stored, logged or shown.
    func anthropicKey() async -> String? {
        guard let result = try? await send("GET", "api/model") else { return nil }
        for model in dataArray(result) where model["providerID"] as? String == "anthropic" {
            if let key = (model["settings"] as? [String: Any])?["apiKey"] as? String, !key.isEmpty { return key }
        }
        return nil
    }

    func switchModel(sessionID: String, model: ModelInfo, effort: String? = nil) async throws {
        var body: [String: Any] = ["id": model.modelID, "providerID": model.providerID]
        if let effort { body["variant"] = effort }
        try await send("POST", "api/session/\(sessionID)/model", body: ["model": body])
    }

    // MARK: - Permission prompts

    func listPermissions(sessionID: String) async throws -> [PermissionRequest] {
        let result = try await send("GET", "api/session/\(sessionID)/permission")
        return dataArray(result).compactMap(PermissionRequest.init(json:))
    }

    func replyPermission(sessionID: String, requestID: String, decision: String) async throws {
        try await send("POST", "api/session/\(sessionID)/permission/\(requestID)/reply",
                       body: ["decision": decision])
    }

    // MARK: - Live events

    /// Streams the service's live events. Ends when the connection drops; the caller reconnects.
    func events() -> AsyncThrowingStream<ServerEvent, Error> {
        var request = request("GET", "api/event")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.timeoutInterval = 60 * 60 * 24
        let session = self.session
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let (bytes, _) = try await session.bytes(for: request)
                    for try await line in bytes.lines {
                        guard line.hasPrefix("data:") else { continue }
                        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
                        guard let data = payload.data(using: .utf8),
                              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                              let type = json["type"] as? String
                        else { continue }
                        continuation.yield(ServerEvent(type: type, data: json["data"] as? [String: Any] ?? [:]))
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }
}

struct ServerEvent {
    let type: String
    let data: [String: Any]
    var sessionID: String? { data["sessionID"] as? String }
}
