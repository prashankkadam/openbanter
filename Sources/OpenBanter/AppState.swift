import AppKit
import Foundation

enum VoicePhase: Equatable {
    case off, listening, hearing, transcribing, thinking, speaking

    var label: String {
        switch self {
        case .off: return "Voice off"
        case .listening: return "Listening…"
        case .hearing: return "Hearing you…"
        case .transcribing: return "Working out what you said…"
        case .thinking: return "Thinking…"
        case .speaking: return "Speaking…"
        }
    }
}

@MainActor
final class AppState: ObservableObject {
    @Published var sessions: [SessionInfo] = []
    @Published var selectedID: String? {
        didSet { if selectedID != oldValue { Task { await selectionChanged() } } }
    }
    @Published var items: [ChatItem] = []
    @Published var liveText: String = ""
    @Published var busy: Set<String> = []
    @Published var models: [ModelInfo] = []
    @Published var permission: PermissionRequest?
    @Published var status: String = "Connecting to OpenCode…"
    @Published var connected = false
    @Published var errorMessage: String?
    @Published var voice: VoicePhase = .off
    @Published var lastHeard: String = ""
    @Published var draft: String = ""
    @Published var micLevel: Float = 0
    @Published var showWorkbench = UserDefaults.standard.object(forKey: "show-workbench") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showWorkbench, forKey: "show-workbench") }
    }
    let workbench = Workbench()
    @Published var defaultModel: ModelInfo?

    private var client: OpenCodeClient?
    private var settings = VoiceSettings.load()
    private let recorder = Recorder()
    private let speaker = Speaker()
    private var voiceSessionID: String?

    var selected: SessionInfo? { sessions.first { $0.id == selectedID } }
    var isBusy: Bool { selectedID.map { busy.contains($0) } ?? false }
    var pauseSeconds: Double { settings.pauseSeconds }

    // MARK: - Connection

    func start() async {
        do {
            let client = try await OpenCodeClient.connect()
            self.client = client
            connected = true
            status = "Connected"
            await refreshSessions()
            if selectedID == nil { selectedID = sessions.first?.id }
            workbench.setRoot(selected?.directory ?? "")
            models = (try? await client.listModels()) ?? []
            defaultModel = try? await client.defaultModel()
            Task { await listenForEvents(client) }
        } catch {
            status = error.localizedDescription
            errorMessage = error.localizedDescription
        }
    }

    private func listenForEvents(_ client: OpenCodeClient) async {
        while !Task.isCancelled {
            do {
                for try await event in client.events() {
                    handle(event)
                }
            } catch {
                // fall through and reconnect
            }
            connected = false
            status = "Reconnecting…"
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            if let fresh = try? await OpenCodeClient.connect() {
                self.client = fresh
                connected = true
                status = "Connected"
                await refreshSessions()
                await reloadMessages()
                await listenForEvents(fresh)
                return
            }
        }
    }

    private func handle(_ event: ServerEvent) {
        let sessionID = event.sessionID
        switch event.type {
        case "session.execution.started":
            if let sessionID { busy.insert(sessionID) }
        case "session.text.delta":
            if sessionID == selectedID, let delta = event.data["delta"] as? String {
                liveText += delta
            }
        case "session.text.ended", "session.inbox.delivered", "session.step.ended":
            if sessionID == selectedID { Task { await reloadMessages() } }
        case "session.execution.succeeded", "session.execution.interrupted", "session.execution.failed":
            if let sessionID { busy.remove(sessionID) }
            Task {
                if sessionID == selectedID {
                    await reloadMessages()
                    // The reply may have edited files: refresh the change list and the open file.
                    await workbench.refreshChanges()
                    await workbench.detectInterpreter()
                    if let open = workbench.openFile, open.note == nil { workbench.open(open.path, line: open.line) }
                }
                await refreshSessions()
                if let sessionID { await replyFinished(sessionID: sessionID, failed: event.type.hasSuffix("failed")) }
            }
        default:
            if event.type.contains("permission") {
                Task { await refreshPermissions() }
            } else if event.type.hasPrefix("session.") && (event.type.hasSuffix(".created") || event.type.hasSuffix(".updated") || event.type.hasSuffix(".removed")) {
                Task { await refreshSessions() }
            }
        }
    }

    // MARK: - Conversations

    func refreshSessions() async {
        guard let client else { return }
        if let list = try? await client.listSessions() {
            sessions = list.sorted { $0.updated > $1.updated }
        }
    }

    private func selectionChanged() async {
        workbench.setRoot(selected?.directory ?? "")
        items = []
        liveText = ""
        permission = nil
        await reloadMessages()
        await refreshPermissions()
    }

    func reloadMessages() async {
        guard let client, let id = selectedID else { return }
        if let loaded = try? await client.listMessages(sessionID: id), id == selectedID {
            items = loaded
            liveText = ""
        }
    }

    func newConversation(askForFolder: Bool) async {
        guard let client else { return }
        var directory = selected?.directory ?? FileManager.default.homeDirectoryForCurrentUser.path
        if askForFolder {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.allowsMultipleSelection = false
            panel.prompt = "Start here"
            panel.message = "Choose the folder OpenCode should work in"
            guard panel.runModal() == .OK, let url = panel.url else { return }
            directory = url.path
        }
        do {
            if let created = try await client.createSession(directory: directory) {
                await refreshSessions()
                if !sessions.contains(where: { $0.id == created.id }) { sessions.insert(created, at: 0) }
                selectedID = created.id
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        draft = ""
        Task { await send(text) }
    }

    func send(_ text: String) async {
        guard let client else { return }
        if selectedID == nil { await newConversation(askForFolder: false) }
        guard let id = selectedID else { return }
        items.append(ChatItem(id: "pending-\(UUID().uuidString)", role: .user, text: text))
        busy.insert(id)
        do {
            try await client.prompt(sessionID: id, text: text)
        } catch {
            busy.remove(id)
            errorMessage = error.localizedDescription
        }
    }

    func interrupt() {
        guard let client, let id = selectedID else { return }
        Task { try? await client.interrupt(sessionID: id) }
    }

    var currentModel: ModelInfo? {
        guard let session = selected else { return nil }
        // A new conversation has no model of its own until its first message; it will use the default.
        guard let modelID = session.modelID else { return defaultModel }
        return models.first { $0.modelID == modelID && $0.providerID == session.providerID }
    }

    var currentEffort: String { selected?.variant ?? "default" }

    func switchEffort(_ effort: String) {
        guard let model = currentModel else { return }
        switchModel(model, effort: effort)
    }

    func switchModel(_ model: ModelInfo, effort: String? = nil) {
        guard let client, let id = selectedID else { return }
        // Keep the current effort level when changing models, if the new model has it.
        let keep = selected?.variant.flatMap { model.efforts.contains($0) ? $0 : nil }
        Task {
            do {
                try await client.switchModel(sessionID: id, model: model, effort: effort ?? keep)
                await refreshSessions()
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }

    var currentModelName: String {
        guard let session = selected else { return "Model" }
        guard let modelID = session.modelID else { return defaultModel?.name ?? "Model" }
        return models.first { $0.modelID == modelID && $0.providerID == session.providerID }?.name ?? modelID
    }

    // MARK: - Permission prompts

    func refreshPermissions() async {
        guard let client, let id = selectedID else { return }
        let pending = (try? await client.listPermissions(sessionID: id)) ?? []
        let hadOne = permission != nil
        permission = pending.first
        if permission != nil, !hadOne, voice != .off {
            recorder.cancel()
            voice = .speaking
            speaker.speak("I need your permission. Please check the screen.", settings: settings) { [weak self] in
                self?.voice = .thinking
            }
        }
    }

    func answerPermission(_ decision: String) {
        guard let client, let request = permission else { return }
        permission = nil
        Task {
            try? await client.replyPermission(sessionID: request.sessionID, requestID: request.id, decision: decision)
            await refreshPermissions()
        }
    }

    // MARK: - Hands-free voice

    func toggleVoice() {
        if voice == .off {
            Task { await startVoice() }
        } else {
            stopVoice()
        }
    }

    private func startVoice() async {
        let allowed = await Recorder.requestAccess()
        Log.write("voice: start requested, microphone allowed = \(allowed)")
        guard allowed else {
            errorMessage = "Microphone access is off. Turn it on for OpenBanter in System Settings → Privacy & Security → Microphone."
            return
        }
        settings = VoiceSettings.load()
        if selectedID == nil { await newConversation(askForFolder: false) }
        guard let id = selectedID else { return }
        voiceSessionID = id
        // Tell the model it is in a spoken conversation, so it does not claim it cannot hear
        // and keeps its answers short enough to listen to.
        do {
            try await client?.setInstruction(sessionID: id, key: AppState.voiceNoteKey, value: AppState.voiceNote)
        } catch {
            Log.write("voice: could not attach the voice note: \(error.localizedDescription)")
        }
        listen()
    }

    static let voiceNoteKey = "openbanter-voice"
    static let voiceNote = """
    The user is talking to you by voice through the OpenBanter app. Their speech is transcribed to text before it reaches you, and your reply is read aloud to them automatically. You can hear them and they can hear you; never say that voice is unavailable, and do not look for or call any voice or speech tool. Because your reply is spoken, keep it short and conversational: plain sentences, no markdown, lists, tables or code unless they ask to see something on screen. Transcription can mishear words, so if a message seems garbled, ask them to repeat it.
    """

    func stopVoice() {
        if let id = voiceSessionID, let client {
            Task { try? await client.removeInstruction(sessionID: id, key: AppState.voiceNoteKey) }
        }
        Log.write("voice: stopped")
        micLevel = 0
        voice = .off
        voiceSessionID = nil
        recorder.cancel()
        speaker.stop()
    }

    /// Cuts the spoken reply short and goes back to listening.
    func stopSpeaking() {
        if voice == .speaking { speaker.stop() }
    }

    /// Sends what has been said so far without waiting for the pause.
    func sendNow() {
        if voice == .hearing { recorder.finishNow() }
    }

    private func listen() {
        guard voiceSessionID != nil else { return }
        voice = .listening
        recorder.start(pauseSeconds: settings.pauseSeconds) { [weak self] event in
            guard let self, self.voiceSessionID != nil else { return }
            switch event {
            case .level(let level):
                self.micLevel = level
            case .speechStarted:
                self.voice = .hearing
            case .finished(let url):
                Task { await self.heard(url) }
            case .failed(let why):
                self.errorMessage = why
                self.stopVoice()
            }
        }
    }

    private static let noise: Set<String> = ["you", "thank you", "thanks for watching", "thank you for watching", "bye", "okay", "so"]
    private static let stopPhrases: Set<String> = ["stop listening", "end conversation", "stop conversation"]

    private func heard(_ url: URL) async {
        voice = .transcribing
        do {
            let raw = try await Transcriber.transcribe(url, settings: settings)
            Log.write("voice: transcribed \(raw.count) characters")
            guard voiceSessionID != nil else { return }
            let simple = raw.lowercased()
                .replacingOccurrences(of: "[^a-z0-9 ]", with: "", options: .regularExpression)
                .trimmingCharacters(in: .whitespaces)
            if simple.count < 2 || AppState.noise.contains(simple) {
                listen()
                return
            }
            if AppState.stopPhrases.contains(simple) {
                stopVoice()
                return
            }
            let cleaned = await LocalModel.cleanUp(raw, settings: settings)
            guard let id = voiceSessionID else { return }
            lastHeard = cleaned
            if selectedID != id { selectedID = id }
            voice = .thinking
            await send(cleaned)
        } catch {
            errorMessage = error.localizedDescription
            listen()
        }
    }

    private func replyFinished(sessionID: String, failed: Bool) async {
        guard voice != .off, sessionID == voiceSessionID else { return }
        // A reply to a typed message is spoken too, as long as you are not mid-sentence.
        guard voice == .thinking || voice == .listening else { return }
        recorder.cancel()
        guard let client, !failed,
              let loaded = try? await client.listMessages(sessionID: sessionID)
        else {
            listen()
            return
        }
        var reply: [String] = []
        for item in loaded.reversed() {
            if item.role == .user { break }
            if item.role == .assistant { reply.insert(item.text, at: 0) }
        }
        let text = reply.joined(separator: "\n\n")
        guard !text.isEmpty, voiceSessionID != nil else {
            listen()
            return
        }
        let spoken = await LocalModel.spokenVersion(of: text, settings: settings)
        guard voiceSessionID != nil else { return }
        voice = .speaking
        speaker.speak(spoken, settings: settings) { [weak self] in
            guard let self, self.voice == .speaking else { return }
            self.listen()
        }
    }
}
