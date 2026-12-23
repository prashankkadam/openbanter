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
    /// Helper agents and background commands, by conversation.
    @Published var helpers: [String: [HelperTask]] = [:]
    /// What can be typed after a slash, by conversation.
    @Published var slashCommands: [String: [SlashCommand]] = [:]
    /// Conversations where the assistant plans first and waits for approval.
    @Published var planMode: Set<String> = []
    /// A plan waiting for the person's decision.
    @Published var planReview: PlanReview?
    /// How each Claude Code copy treats changes right now, and how it did before plan mode.
    private var claudeMode: [String: String] = [:]
    private var claudeModeBeforePlan: [String: String] = [:]
    /// The OpenCode agent a conversation used before it was switched to the planning one.
    private var agentBeforePlan: [String: String] = [:]
    /// How many of the assistant's messages have been read out, by conversation, so none is read twice.
    private var spokenUpTo: [String: Int] = [:]
    private var loadingCommands: Set<String> = []
    private var lastHelperRefresh = Date.distantPast
    @Published var status: String = "Connecting to OpenCode…"
    @Published var connected = false
    @Published var errorMessage: String?
    @Published var voice: VoicePhase = .off
    @Published var lastHeard: String = ""
    @Published var draft: String = ""
    /// Pictures and files waiting to go with the next message.
    @Published var attachments: [Attachment] = []
    private var claudeAttachments: [String: [Attachment]] = [:]
    private var pasteWatcher: Any?
    var control: ControlServer?
    /// Lets the assistant operate the debugger and the browser in the code panel.
    @Published var assistantControl = UserDefaults.standard.object(forKey: "assistant-control") as? Bool ?? true {
        didSet { UserDefaults.standard.set(assistantControl, forKey: "assistant-control") }
    }
    /// OpenCode conversations that have been told about the `ob` command since the app started.
    private var toldAboutControl: Set<String> = []
    @Published var micLevel: Float = 0
    @Published var showWorkbench = UserDefaults.standard.object(forKey: "show-workbench") as? Bool ?? true {
        didSet { UserDefaults.standard.set(showWorkbench, forKey: "show-workbench") }
    }
    let workbench = Workbench()
    let setup = Setup()
    /// OpenCode is not on this Mac yet; the window offers to install it.
    @Published var needsOpenCode = false
    @Published var defaultModel: ModelInfo?

    // Conversations that run through Claude Code (Anthropic models on the Claude subscription).
    @Published var claude: [String: ClaudeConversation] = [:]
    /// Conversations whose latest reply was paid for with the API key instead of the subscription.
    @Published var paidConversations: Set<String> = []
    /// Off unless you turn it on in the Claude menu. See the README before you do.
    @Published var useClaudeCode = UserDefaults.standard.object(forKey: "use-claude-code") as? Bool ?? false {
        didSet {
            UserDefaults.standard.set(useClaudeCode, forKey: "use-claude-code")
            Task { await refreshTerminalSessions(force: true) }
        }
    }
    /// What to do when the subscription limit is reached: "auto" (switch to the API key and say so), "ask", or "never".
    @Published var fallbackMode = UserDefaults.standard.string(forKey: "claude-fallback") ?? "auto" {
        didSet { UserDefaults.standard.set(fallbackMode, forKey: "claude-fallback") }
    }
    /// Claude Code sessions started outside the app, by id.
    /// Names you gave Claude Code conversations in this app. Kept by the app; Claude Code's own files are not changed.
    private var givenNames = UserDefaults.standard.dictionary(forKey: "claude-names") as? [String: String] ?? [:]
    private var terminal: [String: TerminalSession] = [:]
    /// Claude Code sessions removed from this list. Claude Code's own records are left alone.
    private var hidden = Set(UserDefaults.standard.stringArray(forKey: "hidden-claude") ?? [])
    private var terminalScanned = Date.distantPast
    private var turns: [String: ClaudeTurn] = [:]
    private var openCodeSessions: [SessionInfo] = []
    private var limitedUntil: Date?
    private var paidApprovedUntil: Date?
    private var alwaysAllowed: [String: Set<String>] = [:]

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
        claude = ClaudeStore.loadAll()
        rebuildSessions()
        if !startedBefore {
            startedBefore = true
            Task { await endAllLeftoverCopies() }
            NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.endAllCopies() }
            }
        }
        Task { await refreshTerminalSessions(force: true) }
        Task { await setup.refresh() }
        watchForPaste()
        startControl()
        Task.detached { Attachment.tidy() }
        guard Tools.find("opencode") != nil else {
            needsOpenCode = true
            status = "OpenCode is not installed"
            return
        }
        needsOpenCode = false
        await connect()
    }

    private var startedBefore = false

    /// Why OpenCode could not be reached, shown in a banner with a way to try again.
    @Published var connectProblem: String?
    @Published var connecting = false

    /// Connects to OpenCode. A service that was only just installed or started can need a moment,
    /// so this tries a few times quietly before saying anything.
    func connect() async {
        guard !connecting, !connected else { return }
        connecting = true
        defer { connecting = false }
        connectProblem = nil
        var problem = ""
        for attempt in 0..<4 {
            if attempt > 0 {
                status = "Connecting to OpenCode…"
                try? await Task.sleep(nanoseconds: 2_000_000_000)
            }
            do {
                let client = try await OpenCodeClient.connect()
                self.client = client
                connected = true
                status = "Connected"
                await refreshSessions()
                if selectedID == nil { selectedID = sessions.first?.id }
                workbench.setRoot(selected?.directory ?? "")
                await loadModels(client)
                Task { await listenForEvents(client) }
                return
            } catch {
                problem = error.localizedDescription
                Log.write("opencode: connect attempt \(attempt + 1) failed: \(problem)")
                // A folder macOS will not let us write to gets its own banner with a fix; trying again cannot help.
                if setup.noteBlockedFolder(in: problem) { break }
                if let folder = Setup.firstBlocked(among: Setup.usualFolders()) { setup.blockedFolder = folder; break }
            }
        }
        status = "Not connected to OpenCode"
        if setup.blockedFolder == nil { connectProblem = problem }
    }

    /// Gives a blocked folder back to this account, then tries to connect again.
    func fixBlockedFolder() async {
        if await setup.fixBlockedFolder(), !connected { await start() }
    }

    /// OpenCode occasionally answers with an empty model list for a moment; keep asking instead of staying empty.
    private func loadModels(_ client: OpenCodeClient, inBackground: Bool = false) async {
        for attempt in 0..<6 {
            if models.isEmpty, let list = try? await client.listModels(), !list.isEmpty { models = list }
            if defaultModel == nil { defaultModel = try? await client.defaultModel() }
            if !models.isEmpty, defaultModel != nil { return }
            if !inBackground {
                // Do not hold up the rest of start-up; keep trying in the background.
                Task { await self.loadModels(client, inBackground: true) }
                return
            }
            if attempt < 5 { try? await Task.sleep(nanoseconds: 2_000_000_000) }
        }
    }

    /// Installs OpenCode with its own installer, then connects.
    func installOpenCode() async {
        status = "Installing OpenCode…"
        if await setup.install(.openCode) {
            await start()
        } else {
            status = "OpenCode is not installed"
        }
    }

    /// The pause length was changed in Settings.
    func voiceSettingsChanged() {
        settings = VoiceSettings.load()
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
        // Something happening in a conversation that is not in the list is a helper agent at work.
        if let sessionID, !sessionID.isEmpty, !openCodeSessions.contains(where: { $0.id == sessionID }) {
            helperActivity(in: sessionID, event)
        }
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
                if let sessionID, event.type.hasSuffix("succeeded") { await offerOpenCodePlan(sessionID) }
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
            openCodeSessions = list
            rebuildSessions()
        }
        await refreshTerminalSessions()
    }

    /// One list of both kinds of conversation, newest first.
    private func rebuildSessions() {
        let fromTerminal = terminal.values.filter { claude[$0.id] == nil && !hidden.contains($0.id) }.map { session -> SessionInfo in
            var info = SessionInfo(terminal: session)
            if let name = givenNames[session.id] { info.title = name }
            return info
        }
        let own = claude.values.map { conversation -> SessionInfo in
            var info = SessionInfo(claude: conversation)
            // If the session was given a name in Claude Code, show that name here too.
            if let outside = terminal[conversation.id], outside.named { info.title = outside.title }
            if let name = givenNames[conversation.id] { info.title = name }
            return info
        }
        sessions = (openCodeSessions + own + fromTerminal).sorted { $0.updated > $1.updated }
    }

    /// Gives a conversation a new name. Works for both kinds.
    func rename(_ id: String, to name: String) async {
        let title = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return }
        if isClaudeConversation(id) {
            givenNames[id] = title
            UserDefaults.standard.set(givenNames, forKey: "claude-names")
            rebuildSessions()
            return
        }
        guard let client else { return }
        do {
            try await client.renameSession(id, title: title)
            await refreshSessions()
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    /// Folders chosen for the Files panel, by conversation, when different from where the conversation works.
    private var filesFolders = UserDefaults.standard.dictionary(forKey: "files-folders") as? [String: String] ?? [:]

    func hasOwnFilesFolder(_ id: String) -> Bool { filesFolders[id] != nil }

    /// The folder a conversation is pointed at now: the one chosen for it, or else where it was started.
    func folder(for id: String) -> String {
        filesFolders[id] ?? sessions.first { $0.id == id }?.directory ?? ""
    }

    static let folderNoteKey = "openbanter-folder"

    /// What the assistant is told when a conversation has been pointed at another folder.
    static func folderNote(_ folder: String) -> String {
        "The person has moved this conversation's work to the folder \(folder). Treat that as the project folder from now on: read, create and change files there, give paths inside it, and run commands from it (cd into it first), unless they name another place."
    }

    /// Points a conversation at a different folder: the Files panel shows it, and the assistant is told to
    /// work there. The assistant's own starting folder cannot be changed once a conversation exists, so this
    /// is done by telling it. `nil` goes back to where the conversation was started.
    func setFilesFolder(_ id: String, to folder: String?) {
        filesFolders[id] = folder
        UserDefaults.standard.set(filesFolders, forKey: "files-folders")
        objectWillChange.send()
        if id == selectedID { showFiles(for: id) }
        // An OpenCode conversation carries the note with it; a Claude Code one is told with each message.
        if !isClaudeConversation(id), let client {
            Task {
                if let folder {
                    try? await client.setInstruction(sessionID: id, key: AppState.folderNoteKey, value: AppState.folderNote(folder))
                } else {
                    try? await client.removeInstruction(sessionID: id, key: AppState.folderNoteKey)
                }
            }
        }
    }

    func chooseFilesFolder(_ id: String) {
        guard let session = sessions.first(where: { $0.id == id }) else { return }
        guard let chosen = pickFolder(prompt: "Work Here", message: "Choose the folder this conversation should work in from now on.",
                                      startingAt: filesFolders[id] ?? session.directory, canCreate: false) else { return }
        setFilesFolder(id, to: chosen == session.directory ? nil : chosen)
    }

    /// Whether a folder is so broad (the whole home folder, or above it) that an assistant working in it
    /// would look through everything the person has, and macOS would ask about Music, Photos and the rest.
    nonisolated static func isTooBroad(_ folder: String, home: String = NSHomeDirectory()) -> Bool {
        let path = (folder as NSString).standardizingPath
        let root = (home as NSString).standardizingPath
        return path == root || path == "/" || root.hasPrefix(path.hasSuffix("/") ? path : path + "/")
    }

    /// Asks for a folder. Picking the whole home folder gets a warning first, with the chance to pick again.
    private func pickFolder(prompt: String, message: String, startingAt: String, canCreate: Bool) -> String? {
        var start = startingAt
        while true {
            let panel = NSOpenPanel()
            panel.canChooseDirectories = true
            panel.canChooseFiles = false
            panel.canCreateDirectories = canCreate
            panel.allowsMultipleSelection = false
            panel.prompt = prompt
            panel.message = message
            if !start.isEmpty { panel.directoryURL = URL(fileURLWithPath: start) }
            guard panel.runModal() == .OK, let url = panel.url else { return nil }
            guard AppState.isTooBroad(url.path) else { return url.path }
            let alert = NSAlert()
            alert.messageText = "Work in your whole home folder?"
            alert.informativeText = "The assistant will be able to look through everything in it, and macOS will ask for permission for Music, Photos, Documents and more. A project folder keeps things quicker and private."
            alert.addButton(withTitle: "Choose Another Folder")
            alert.addButton(withTitle: "Use It Anyway")
            if alert.runModal() == .alertSecondButtonReturn { return url.path }
            start = url.path
        }
    }

    private func showFiles(for id: String) {
        let folder = filesFolders[id] ?? sessions.first { $0.id == id }?.directory ?? ""
        if !folder.isEmpty { workbench.setRoot(folder) }
    }

    /// Deletes a conversation. An OpenCode one is deleted in OpenCode itself. A Claude Code one is
    /// removed from this app; the record Claude Code keeps is not touched.
    func delete(_ id: String) async {
        if voiceSessionID == id { stopVoice() }
        if isClaudeConversation(id) {
            endCopy(of: id)
            busy.remove(id)
            claude[id] = nil
            ClaudeStore.remove(id)
            if terminal[id] != nil || ClaudeHistory.file(for: id) != nil {
                hidden.insert(id)
                UserDefaults.standard.set(Array(hidden), forKey: "hidden-claude")
            }
            givenNames[id] = nil
            UserDefaults.standard.set(givenNames, forKey: "claude-names")
        } else {
            guard let client else { return }
            do {
                try await client.deleteSession(id)
            } catch {
                errorMessage = error.localizedDescription
                return
            }
            openCodeSessions.removeAll { $0.id == id }
        }
        filesFolders[id] = nil
        UserDefaults.standard.set(filesFolders, forKey: "files-folders")
        let wasSelected = selectedID == id
        rebuildSessions()
        if wasSelected { selectedID = sessions.first?.id }
    }

    /// Drops a name given here, so the conversation goes back to its own title.
    func forgetName(_ id: String) {
        givenNames[id] = nil
        UserDefaults.standard.set(givenNames, forKey: "claude-names")
        rebuildSessions()
    }

    /// True for any conversation that Claude Code answers, whether started here or in a terminal.
    func isClaudeConversation(_ id: String) -> Bool { claude[id] != nil || terminal[id] != nil }

    /// Looks for Claude Code sessions started outside the app. Cheap to call often; it rescans at most every 20 seconds.
    func refreshTerminalSessions(force: Bool = false) async {
        guard force || Date().timeIntervalSince(terminalScanned) > 20 else { return }
        terminalScanned = Date()
        // Claude Code sessions are only listed when the Claude Code route is turned on.
        guard useClaudeCode else {
            if !terminal.isEmpty {
                terminal = [:]
                rebuildSessions()
            }
            return
        }
        let found = await Task.detached(priority: .utility) { ClaudeHistory.recent() }.value
        terminal = Dictionary(found.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        rebuildSessions()
    }

    /// Takes over a terminal session so it can be continued here: copies what was said so far
    /// and remembers its folder and model. Claude Code keeps the session itself; nothing is moved.
    @discardableResult
    private func adopt(_ id: String) async -> Bool {
        if claude[id] != nil { return true }
        guard let session = terminal[id] else { return false }
        let loaded = await Task.detached(priority: .userInitiated) { ClaudeHistory.load(session.file) }.value
        let model = loaded.model ?? session.model ?? (defaultModel?.providerID == "anthropic" ? defaultModel?.modelID : nil) ?? "claude-sonnet-5-6"
        var conversation = ClaudeConversation(id: id, title: session.title, directory: session.directory, updated: session.updated, modelID: model, effort: nil)
        conversation.started = true
        conversation.lines = loaded.lines
        claude[id] = conversation
        ClaudeStore.save(conversation)
        rebuildSessions()
        return true
    }

    /// When a conversation was carried on elsewhere since the app last touched it, read it again.
    private func refreshFromClaudeCode(_ id: String) async {
        guard let conversation = claude[id], !busy.contains(id), let file = ClaudeHistory.file(for: id),
              let changed = (try? FileManager.default.attributesOfItem(atPath: file))?[.modificationDate] as? Date,
              changed.timeIntervalSince(conversation.updated) > 3
        else { return }
        let loaded = await Task.detached(priority: .userInitiated) { ClaudeHistory.load(file) }.value
        guard !loaded.lines.isEmpty, !busy.contains(id) else { return }
        claude[id]?.lines = loaded.lines
        claude[id]?.updated = changed
        claude[id]?.started = true
        if let saved = claude[id] { ClaudeStore.save(saved) }
        rebuildSessions()
    }

    private func selectionChanged() async {
        if let id = selectedID { showFiles(for: id) }
        items = []
        liveText = ""
        permission = nil
        await reloadMessages()
        await refreshPermissions()
        if let id = selectedID { await refreshOpenCodeHelpers(id) }
    }

    func reloadMessages() async {
        if let id = selectedID, claude[id] == nil, let session = terminal[id] {
            // A terminal session that has not been continued here yet: show it straight from Claude Code's record.
            let loaded = await Task.detached(priority: .userInitiated) { ClaudeHistory.load(session.file) }.value
            guard id == selectedID, claude[id] == nil else { return }
            items = loaded.lines.map { ChatItem(id: $0.id, role: $0.role == "user" ? .user : ($0.role == "note" ? .note : .assistant), text: $0.text) }
            liveText = ""
            return
        }
        if let id = selectedID, claude[id] != nil {
            await refreshFromClaudeCode(id)
        }
        if let id = selectedID, let conversation = claude[id] {
            items = conversation.lines.map { ChatItem(id: $0.id, role: $0.role == "user" ? .user : ($0.role == "note" ? .note : .assistant), text: $0.text) }
            if !busy.contains(id) { liveText = "" }
            return
        }
        guard let client, let id = selectedID else { return }
        if let loaded = try? await client.listMessages(sessionID: id), id == selectedID {
            items = loaded
            liveText = ""
        }
    }

    /// Starts a conversation. Always asks which folder it should work in, and shows that folder's files beside it.
    /// `in` skips the question (used by the self-check).
    func newConversation(in folder: String? = nil) async {
        let directory: String
        if let folder {
            directory = folder
        } else {
            guard let chosen = pickFolder(prompt: "Start Here", message: "Choose the folder this conversation should work in",
                                          startingAt: selected?.directory ?? "", canCreate: true) else { return }
            directory = chosen
        }
        // A new conversation starts on the default model; if that is an Anthropic one, it runs through Claude Code.
        if let model = defaultModel, routesToClaude(model) {
            selectedID = createClaudeConversation(directory: directory, model: model.modelID, effort: nil)
            workbench.setRoot(directory)
            return
        }
        guard let client else { return }
        do {
            if var created = try await client.createSession(directory: directory) {
                if created.directory.isEmpty { created.directory = directory }
                await refreshSessions()
                if !sessions.contains(where: { $0.id == created.id }) { sessions.insert(created, at: 0) }
                selectedID = created.id
                // Show the chosen folder's files straight away, whatever the list says about it so far.
                workbench.setRoot(directory)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func sendDraft() {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty || !attachments.isEmpty else { return }
        draft = ""
        Task { await send(text) }
    }

    // MARK: - Pictures and files

    func attach(_ urls: [URL]) {
        for url in urls where !attachments.contains(where: { $0.url == url }) {
            var isFolder: ObjCBool = false
            guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder), !isFolder.boolValue else { continue }
            attachments.append(Attachment(url: url))
        }
    }

    /// Attaches copied files or a copied picture. Returns false when the clipboard holds neither.
    @discardableResult
    func attachFromClipboard(_ pasteboard: NSPasteboard = .general) -> Bool {
        let found = Attachment.fromPasteboard(pasteboard)
        guard !found.isEmpty else { return false }
        attach(found.map(\.url))
        return true
    }

    func removeAttachment(_ id: UUID) {
        attachments.removeAll { $0.id == id }
    }

    func chooseAttachments() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.prompt = "Attach"
        if let directory = selected?.directory, !directory.isEmpty { panel.directoryURL = URL(fileURLWithPath: directory) }
        guard panel.runModal() == .OK else { return }
        attach(panel.urls)
    }

    /// ⌘V in the main window: a copied picture or file becomes an attachment; copied text is pasted as usual.
    private func watchForPaste() {
        guard pasteWatcher == nil else { return }
        pasteWatcher = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard event.modifierFlags.intersection(.deviceIndependentFlagsMask) == .command,
                  event.charactersIgnoringModifiers == "v",
                  let window = NSApp.keyWindow, window === NSApp.mainWindow, window.attachedSheet == nil
            else { return event }
            let handled = MainActor.assumeIsolated { self?.attachFromClipboard() ?? false }
            return handled ? nil : event
        }
    }

    func send(_ text: String) async {
        if selectedID == nil { await newConversation() }
        guard let id = selectedID else { return }
        let files = attachments
        attachments = []
        // A message needs some words; with only attachments, say what they are for.
        var text = text.isEmpty ? "Please look at the attached \(files.count == 1 ? "file" : "files")." : text
        if terminal[id] != nil, claude[id] == nil { await adopt(id) }
        // Something typed after a slash may be for the app, or a command or skill of the assistant's.
        if SlashCommand.parse(text) != nil {
            switch await runSlash(id, text) {
            case .done: attachments = files; return
            case .send(let words): text = words
            }
        }
        if claude[id] != nil {
            claudeAttachments[id] = files
            await sendClaude(id, text)
            return
        }
        guard let client else { return }
        // Tell the assistant, once per conversation, that it can operate the debugger and browser.
        if assistantControl, !toldAboutControl.contains(id) {
            toldAboutControl.insert(id)
            try? await client.setInstruction(sessionID: id, key: AppState.controlNoteKey, value: AppState.controlNote)
        } else if !assistantControl, toldAboutControl.remove(id) != nil {
            try? await client.removeInstruction(sessionID: id, key: AppState.controlNoteKey)
        }
        items.append(ChatItem(id: "pending-\(UUID().uuidString)", role: .user, text: text, attachments: files.map(\.name)))
        busy.insert(id)
        do {
            try await client.prompt(sessionID: id, text: text, files: files)
        } catch {
            busy.remove(id)
            errorMessage = error.localizedDescription
        }
    }

    func interrupt() {
        if let id = selectedID, let turn = turns[id] {
            turn.stop()
            return
        }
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
        guard let id = selectedID else { return }
        // Keep the current effort level when changing models, if the new model has it.
        let keep = selected?.variant.flatMap { model.efforts.contains($0) ? $0 : nil }
        let chosenEffort = effort ?? keep
        if terminal[id] != nil, claude[id] == nil {
            // A terminal session must be taken over before its model can be changed here.
            Task {
                await adopt(id)
                switchModel(model, effort: effort)
            }
            return
        }
        let isClaudeNow = claude[id] != nil
        if isClaudeNow, routesToClaude(model) || model.providerID == "anthropic" {
            claude[id]?.modelID = model.modelID
            claude[id]?.effort = chosenEffort == "default" ? nil : chosenEffort
            if let saved = claude[id] { ClaudeStore.save(saved) }
            rebuildSessions()
            return
        }
        if !isClaudeNow, routesToClaude(model) {
            // Anthropic models run through Claude Code, which keeps its own conversations.
            let fresh = createClaudeConversation(directory: selected?.directory ?? FileManager.default.homeDirectoryForCurrentUser.path,
                                                 model: model.modelID, effort: chosenEffort)
            if !items.isEmpty {
                appendClaudeLine(fresh, role: "note", text: "Started a new conversation here, because Claude models run through Claude Code. The earlier conversation is still in the list.")
            }
            selectedID = fresh
            return
        }
        if isClaudeNow {
            // Leaving Claude Code for another model: that conversation lives in OpenCode.
            let directory = selected?.directory ?? FileManager.default.homeDirectoryForCurrentUser.path
            let wasEmpty = claude[id]?.lines.isEmpty ?? true
            Task {
                guard let client else { return }
                do {
                    guard let created = try await client.createSession(directory: directory) else { return }
                    try await client.switchModel(sessionID: created.id, model: model, effort: chosenEffort)
                    if wasEmpty {
                        claude[id] = nil
                        ClaudeStore.remove(id)
                    }
                    await refreshSessions()
                    selectedID = created.id
                } catch {
                    errorMessage = error.localizedDescription
                }
            }
            return
        }
        guard let client else { return }
        Task {
            do {
                try await client.switchModel(sessionID: id, model: model, effort: chosenEffort)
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
        // Claude Code asks directly while it is running; there is no list to fetch.
        if isClaudeConversation(id) || permission?.claudeTool != nil { return }
        let pending = (try? await client.listPermissions(sessionID: id)) ?? []
        let hadOne = permission != nil
        permission = pending.first
        if permission != nil, !hadOne { announcePermission() }
    }

    private func announcePermission() { announce("I need your permission. Please check the screen.") }

    /// Says a short line when the screen needs the person, then goes back to waiting for the assistant.
    private func announce(_ words: String) {
        guard voice != .off else { return }
        recorder.cancel()
        voice = .speaking
        speaker.speak(words, settings: settings) { [weak self] in
            self?.voice = .thinking
        }
    }

    func answerPermission(_ decision: String) {
        if let request = permission, let tool = request.claudeTool {
            permission = nil
            if decision == "always" { alwaysAllowed[request.sessionID, default: []].insert(tool) }
            turns[request.sessionID]?.answerPermission(requestID: request.id, allow: decision != "reject", input: request.claudeInput)
            return
        }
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
        // The speech model is fetched once, the first time voice is used.
        if !SpeechModel.isReady {
            guard await setup.downloadSpeechModel() else {
                if let problem = setup.speechModelProblem, problem != "Cancelled." {
                    errorMessage = "The speech model could not be downloaded. \(problem)"
                }
                return
            }
        }
        settings = VoiceSettings.load()
        if selectedID == nil { await newConversation() }
        guard let id = selectedID else { return }
        voiceSessionID = id
        // Tell the model it is in a spoken conversation, so it does not claim it cannot hear
        // and keeps its answers short enough to listen to.
        // (For a Claude Code conversation the same note is passed along with each message instead.)
        if !isClaudeConversation(id) {
            do {
                try await client?.setInstruction(sessionID: id, key: AppState.voiceNoteKey, value: AppState.voiceNote)
            } catch {
                Log.write("voice: could not attach the voice note: \(error.localizedDescription)")
            }
        }
        listen()
    }

    static let voiceNoteKey = "openbanter-voice"
    static let controlNoteKey = "openbanter-control"
    static let voiceNote = """
    The user is talking to you by voice through the OpenBanter app. Their speech is transcribed to text before it reaches you, and your reply is read aloud to them automatically, exactly as you write it (blocks of code are skipped and stay on screen). You can hear them and they can hear you; never say that voice is unavailable, and do not look for or call any voice or speech tool. How long or short to be is up to them: follow what they ask for. Transcription can mishear words, so if a message seems garbled, ask them to repeat it.
    """

    func stopVoice() {
        if let id = voiceSessionID, let client, claude[id] == nil {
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
        earlyWords = nil
        let early = VoiceSettings.autoDetect && settings.pauseSeconds > VoiceSettings.autoDetectAfter + 0.5 ? VoiceSettings.autoDetectAfter : nil
        recorder.start(pauseSeconds: settings.pauseSeconds, checkAfter: early) { [weak self] event in
            guard let self, self.voiceSessionID != nil else { return }
            switch event {
            case .paused(let id, let audio):
                Task { await self.shortPause(id: id, audio: audio) }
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

    /// The words already worked out when a short pause ended the turn, so they are not worked out twice.
    private var earlyWords: String?

    /// A short pause while listening: if what was said so far sounds like a whole thought, send it now.
    /// Otherwise keep listening until the normal pause runs out.
    private func shortPause(id: Int, audio: URL) async {
        guard voice == .hearing, let words = try? await Transcriber.transcribe(audio, settings: settings) else { return }
        let finished = await LocalModel.soundsFinished(words, settings: settings)
        Log.write("voice: short pause, sounds finished: \(finished.map { $0 ? "yes" : "no" } ?? "cannot tell")")
        guard finished == true, voice == .hearing, voiceSessionID != nil else { return }
        if recorder.finishIfStillPaused(id) { earlyWords = words }
    }

    private static let noise: Set<String> = ["you", "thank you", "thanks for watching", "thank you for watching", "bye", "okay", "so"]
    private static let stopPhrases: Set<String> = ["stop listening", "end conversation", "stop conversation"]

    private func heard(_ url: URL) async {
        voice = .transcribing
        do {
            let known = earlyWords
            earlyWords = nil
            let raw: String
            if let known { raw = known } else { raw = try await Transcriber.transcribe(url, settings: settings) }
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
            // Short debugger commands act at once and are answered in a few words.
            if let answer = await quickCommand(simple) {
                Log.write("voice: quick command")
                guard voiceSessionID != nil else { return }
                lastHeard = raw
                voice = .speaking
                speaker.speak(answer, settings: settings) { [weak self] in
                    guard let self, self.voice == .speaking else { return }
                    self.listen()
                }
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
        var loaded: [ChatItem] = []
        if let conversation = claude[sessionID] {
            loaded = conversation.lines.map { ChatItem(id: $0.id, role: $0.role == "user" ? .user : ($0.role == "note" ? .note : .assistant), text: $0.text) }
        } else if let client, let fetched = try? await client.listMessages(sessionID: sessionID) {
            loaded = fetched
        }
        guard !failed, !loaded.isEmpty else {
            listen()
            return
        }
        var reply: [String] = []
        for item in loaded.reversed() {
            if item.role == .user { break }
            if item.role == .assistant { reply.insert(item.text, at: 0) }
        }
        // Read out only what has not been read yet: a reply can arrive in several parts, for example when a
        // helper working in the background reports back later.
        let total = loaded.filter { $0.role == .assistant }.count
        reply = Spoken.unspoken(reply, total: total, already: spokenUpTo[sessionID])
        spokenUpTo[sessionID] = total
        let text = reply.joined(separator: "\n\n")
        guard !text.isEmpty, voiceSessionID != nil else {
            listen()
            return
        }
        let spoken = LocalModel.spokenVersion(of: text)
        guard voiceSessionID != nil else { return }
        voice = .speaking
        speaker.speak(spoken, settings: settings) { [weak self] in
            guard let self, self.voice == .speaking else { return }
            self.listen()
        }
    }

    // MARK: - Claude Code (Anthropic models on the Claude subscription)

    /// Anthropic models go through Claude Code when it is installed and the option is on.
    func routesToClaude(_ model: ModelInfo) -> Bool {
        useClaudeCode && model.providerID == "anthropic" && ClaudeTurn.binary != nil
    }

    /// Who is answering in the selected conversation, and who pays.
    var routeLabel: String {
        guard let id = selectedID else { return "" }
        guard isClaudeConversation(id) else { return "OpenCode" }
        return paidConversations.contains(id) ? "Claude Code · API key (paid)" : "Claude Code · Subscription"
    }

    var routeIsPaid: Bool { selectedID.map { paidConversations.contains($0) } ?? false }

    @discardableResult
    func createClaudeConversation(directory: String, model: String, effort: String?) -> String {
        let conversation = ClaudeConversation(id: UUID().uuidString.lowercased(), title: "New conversation", directory: directory,
                                              updated: Date(), modelID: model, effort: effort == "default" ? nil : effort)
        claude[conversation.id] = conversation
        ClaudeStore.save(conversation)
        rebuildSessions()
        return conversation.id
    }

    private func appendClaudeLine(_ id: String, role: String, text: String) {
        guard claude[id] != nil else { return }
        let line = ClaudeConversation.Line(id: UUID().uuidString, role: role, text: text)
        claude[id]?.lines.append(line)
        claude[id]?.updated = Date()
        if let saved = claude[id] { ClaudeStore.save(saved) }
        if id == selectedID {
            items.append(ChatItem(id: line.id, role: role == "user" ? .user : (role == "note" ? .note : .assistant), text: text))
        }
    }

    private func sendClaude(_ id: String, _ text: String, retry: Int = 0, onKey: Bool = false) async {
        guard let conversation = claude[id] else { return }
        if retry == 0 {
            if conversation.lines.isEmpty {
                let firstLine = text.split(separator: "\n").first.map(String.init) ?? text
                claude[id]?.title = firstLine.count > 60 ? String(firstLine.prefix(60)) + "…" : firstLine
            }
            let names = (claudeAttachments[id] ?? []).map(\.name)
            appendClaudeLine(id, role: "user", text: names.isEmpty ? text : text + "\n\n📎 " + names.joined(separator: ", "))
            rebuildSessions()
        }
        busy.insert(id)

        // While the subscription is known to be at its limit, go straight to the key if that is allowed.
        let limited = (limitedUntil ?? .distantPast) > Date()
        let approved = fallbackMode == "auto" || (paidApprovedUntil ?? .distantPast) > Date()
        var key: String?
        if onKey || (limited && approved && fallbackMode != "never") {
            key = await client?.anthropicKey()
            if key == nil {
                appendClaudeLine(id, role: "note", text: "Your Claude subscription limit is reached and no Anthropic API key was found in OpenCode's setup to fall back on.")
                busy.remove(id)
                await replyFinished(sessionID: id, failed: true)
                return
            }
        }
        let usingKey = key != nil
        let speaking = voice != .off && voiceSessionID == id
        var request = ClaudeTurn.Request(directory: conversation.directory, conversationID: id, continues: claude[id]?.started ?? false,
                                         model: conversation.modelID, effort: conversation.effort, prompt: text,
                                         attachments: (claudeAttachments[id] ?? []).map(\.url),
                                         extraInstructions: [assistantControl ? AppState.controlNote : nil,
                                                             filesFolders[id].map(AppState.folderNote),
                                                             speaking ? AppState.voiceNote : nil]
                                             .compactMap { $0 }.joined(separator: "\n\n").nilIfEmpty,
                                         apiKey: key)
        request.planFirst = planMode.contains(id)
        key = nil
        claudeInFlight[id] = (text, retry, usingKey)
        let signature = [request.directory, request.model, request.effort ?? "", request.extraInstructions ?? "", usingKey ? "key" : "subscription"].joined(separator: "\u{1}")

        // One copy of Claude Code per conversation, always. If one is running, the message goes to it.
        if let live = turns[id], live.isRunning {
            // While it is working it must not be replaced, whatever has changed: that is how two copies end up working at once.
            if retry == 0, live.signature == signature || live.isWorking {
                applyPlanMode(id, to: live)
            }
            if retry == 0, live.signature == signature || live.isWorking, live.send(text, attachments: request.attachments) {
                Log.write("claude: sent to the copy already running (\(live.isWorking ? "it takes this into its work" : "idle"))")
                return
            }
            // Idle with different settings (model, folder, who pays), or it could not take the message: end it before starting another.
            Log.write("claude: ending the running copy before a fresh start")
            turns[id] = nil
            live.close()
            await live.waitUntilGone()
        }
        // A newer message may have started a copy while this one waited; give the message to that copy.
        if let live = turns[id], live.isRunning {
            if live.send(text, attachments: request.attachments) { return }
            turns[id] = nil
            live.kill()
            await live.waitUntilGone()
        }
        await endLeftoverCopies(of: id)
        let turn = ClaudeTurn()
        turns[id] = turn
        claudeStarts[id, default: 0] += 1
        Log.write("claude: starting a copy for \(conversation.modelID), \(usingKey ? "API key" : "subscription"), \(request.continues ? "continuing" : "new")")
        turn.start(request, signature: signature) { [weak self, weak turn] event in
            guard let self, let turn else { return }
            self.claudeEvent(id, from: turn, event)
        }
    }

    /// The message a conversation's copy of Claude Code is answering, kept in case it has to be sent again.
    private var claudeInFlight: [String: (prompt: String, retry: Int, usingKey: Bool)] = [:]
    /// How many copies of Claude Code have been started for each conversation since the app opened. For the self-check.
    private(set) var claudeStarts: [String: Int] = [:]
    private var warnedAboutTerminal: Set<String> = []
    /// Set by the self-check, which must not touch the real app's running copies.
    nonisolated(unsafe) static var endsLeftoverCopies = true

    /// Before starting a copy: end any copy this app started earlier for the conversation and lost track of
    /// (after a crash, or from a version that started one per message), so two never work at once.
    private func endLeftoverCopies(of id: String) async {
        guard AppState.endsLeftoverCopies,
              let listing = try? await Tools.run("/bin/ps", ["-axo", "pid=,command="], timeout: 10) else { return }
        let found = ClaudeTurn.copies(of: id, in: listing.output, except: nil)
        for pid in found.leftovers {
            Log.write("claude: ending a leftover copy (process \(pid))")
            kill(pid, SIGTERM)
        }
        if !found.leftovers.isEmpty { try? await Task.sleep(nanoseconds: 800_000_000) }
        if found.inTerminal, !warnedAboutTerminal.contains(id) {
            warnedAboutTerminal.insert(id)
            appendClaudeLine(id, role: "note", text: "This conversation is also open in a terminal. Messages sent from here go to a separate copy of Claude Code, so both can end up working at once. Close it in the terminal to keep a single copy.")
        }
    }

    /// At launch: end copies left behind by an earlier run of the app, for every conversation it knows.
    private func endAllLeftoverCopies() async {
        guard AppState.endsLeftoverCopies,
              let listing = try? await Tools.run("/bin/ps", ["-axo", "pid=,command="], timeout: 10) else { return }
        var ended = 0
        for id in claude.keys {
            for pid in ClaudeTurn.copies(of: id, in: listing.output, except: nil).leftovers {
                kill(pid, SIGTERM)
                ended += 1
            }
        }
        if ended > 0 { Log.write("claude: ended \(ended) leftover copies from an earlier run") }
    }

    /// Ends every running copy of Claude Code. Called when the app quits.
    func endAllCopies() {
        for turn in turns.values { turn.kill() }
        turns = [:]
    }

    /// Ends a conversation's copy of Claude Code, if one is running.
    func endCopy(of id: String) {
        turns[id]?.kill()
        turns[id] = nil
    }

    /// A copy that has sat idle for a while is let go; the next message starts it again where it left off.
    private func endWhenIdle(_ id: String, _ turn: ClaudeTurn) {
        Task { [weak self, weak turn] in
            try? await Task.sleep(nanoseconds: UInt64(AppState.idleSeconds * 1_000_000_000))
            guard let self, let turn, self.turns[id] === turn, !turn.isWorking, !self.busy.contains(id),
                  Date().timeIntervalSince(turn.lastActivity) >= AppState.idleSeconds - 1 else { return }
            Log.write("claude: letting an idle copy go")
            // It is still tracked until it has really ended: it may linger over background work, and the
            // next message must end it before starting another, never run beside it.
            turn.close()
        }
    }
    nonisolated(unsafe) static var idleSeconds: Double = 1800

    private func claudeEvent(_ id: String, from turn: ClaudeTurn, _ event: ClaudeTurn.Event) {
        // Only the conversation's current copy is listened to. Anything from one that was replaced is ignored.
        guard turns[id] === turn else { return }
        let flight = claudeInFlight[id] ?? ("", 0, false)
        switch event {
        case .helper(let update):
            helpers[id] = update.applied(to: helpers[id] ?? [])
        case .commands(let list):
            slashCommands[id] = SlashCommand.merged(list)
        case .mode(let mode):
            if mode != "plan" {
                claudeModeBeforePlan[id] = mode
                // It left plan mode by itself, which it does once a plan is approved.
                if claudeMode[id] == "plan" { planMode.remove(id) }
            }
            claudeMode[id] = mode
        case .turnStarted:
            busy.insert(id)
        case .turnEnded(let outcome):
            if permission?.sessionID == id, permission?.claudeTool != nil { permission = nil }
            endWhenIdle(id, turn)
            Task { await claudeFinished(id, prompt: flight.prompt, retry: flight.retry, usingKey: flight.usingKey, outcome) }
        case .writing(let text):
            if id == selectedID { liveText += text }
        case .said(let text):
            claude[id]?.started = true
            if id == selectedID { liveText = "" }
            appendClaudeLine(id, role: "assistant", text: text)
        case .usedTool(let name, let detail):
            claude[id]?.started = true
            if id == selectedID { liveText = "" }
            appendClaudeLine(id, role: "note", text: detail.isEmpty ? "Used \(name)" : "Used \(name): \(detail)")
        case .needsPermission(let requestID, let tool, _, let input) where tool == "ExitPlanMode":
            // Not an ordinary permission: it is presenting its plan and waiting for a decision.
            var plan = (input["plan"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            if plan.isEmpty { plan = turn.lastPlanText.trimmingCharacters(in: .whitespacesAndNewlines) }
            if plan.isEmpty { plan = claude[id]?.lines.last { $0.role == "assistant" }?.text ?? "" }
            if selfTestAllowsEverything, selfTestPlanAnswer == nil {
                turn.answerPermission(requestID: requestID, allow: true, input: input)
                return
            }
            if selectedID != id { selectedID = id }
            planReview = PlanReview(id: requestID, sessionID: id, plan: plan, claudeRequestID: requestID, claudeInput: input)
            announce("The plan is ready. Please check the screen.")
        case .needsPermission(let requestID, let tool, let detail, let input):
            if alwaysAllowed[id]?.contains(tool) == true || selfTestAllowsEverything {
                turns[id]?.answerPermission(requestID: requestID, allow: true, input: input)
                return
            }
            if selectedID != id { selectedID = id }
            permission = PermissionRequest(claudeRequest: requestID, sessionID: id, tool: tool, detail: detail, input: input)
            announcePermission()
        case .billing(let paid):
            if paid { paidConversations.insert(id) } else { paidConversations.remove(id) }
        case .finished(let outcome):
            turns[id] = nil
            if permission?.sessionID == id, permission?.claudeTool != nil { permission = nil }
            // Ending while idle is normal. Ending with a reply still owed is reported like any other failed reply.
            if outcome.endedMidTurn {
                Task { await claudeFinished(id, prompt: flight.prompt, retry: flight.retry, usingKey: flight.usingKey, outcome) }
            }
        }
    }

    private func claudeFinished(_ id: String, prompt: String, retry: Int, usingKey: Bool, _ outcome: ClaudeTurn.Outcome) async {
        // Claude Code and the app can disagree on whether the conversation exists yet; fix that and go again.
        if retry < 2, outcome.failed, !outcome.interrupted {
            if outcome.unknownConversation, claude[id]?.started == true {
                claude[id]?.started = false
                await sendClaude(id, prompt, retry: retry + 1, onKey: usingKey)
                return
            }
            if outcome.alreadyExists, claude[id]?.started == false {
                claude[id]?.started = true
                await sendClaude(id, prompt, retry: retry + 1, onKey: usingKey)
                return
            }
        }
        if outcome.limitReached, !usingKey, !outcome.interrupted {
            limitedUntil = outcome.limitResets ?? Date().addingTimeInterval(30 * 60)
            let when = outcome.limitResets.map { " It resets \($0.formatted(.relative(presentation: .named)))." } ?? ""
            Log.write("claude: subscription limit reached, fallback mode \(fallbackMode)")
            var goPaid = false
            switch fallbackMode {
            case "never":
                appendClaudeLine(id, role: "note", text: "Your Claude subscription limit is reached.\(when) Falling back to the API key is turned off (Claude menu).")
            case "ask":
                if voice != .off { speaker.speak("Your subscription limit is reached. Please check the screen.", settings: settings) {} }
                let alert = NSAlert()
                alert.messageText = "Your Claude subscription limit is reached"
                alert.informativeText = "Continue this conversation on your Anthropic API key? That is billed per use.\(when)"
                alert.addButton(withTitle: "Use the API Key")
                alert.addButton(withTitle: "Stop Here")
                if alert.runModal() == .alertFirstButtonReturn {
                    goPaid = true
                    paidApprovedUntil = limitedUntil
                } else {
                    appendClaudeLine(id, role: "note", text: "Your Claude subscription limit is reached.\(when) Stopped here.")
                }
            default:
                goPaid = true
            }
            if goPaid {
                appendClaudeLine(id, role: "note", text: "Your Claude subscription limit is reached, so this is continuing on your API key, which is billed per use.\(when)")
                await sendClaude(id, prompt, retry: retry + 1, onKey: true)
                return
            }
        } else if outcome.failed, !outcome.interrupted {
            let message = outcome.message.trimmingCharacters(in: .whitespacesAndNewlines)
            if !message.isEmpty, claude[id]?.lines.last?.text != message {
                appendClaudeLine(id, role: "note", text: "Claude Code reported a problem: \(message)")
            }
        }
        if usingKey, let cost = outcome.cost, cost > 0 {
            appendClaudeLine(id, role: "note", text: String(format: "This reply cost about $%.2f on the API key.", max(cost, 0.01)))
        }
        if outcome.interrupted { appendClaudeLine(id, role: "note", text: "Stopped.") }
        claude[id]?.updated = Date()
        if let saved = claude[id] { ClaudeStore.save(saved) }
        // A message sent in the meantime has already put it back to work.
        if turns[id]?.isWorking != true { busy.remove(id) }
        rebuildSessions()
        if id == selectedID {
            liveText = ""
            // The reply may have edited files: refresh the change list and the open file.
            await workbench.refreshChanges()
            await workbench.detectInterpreter()
            if let open = workbench.openFile, open.note == nil { workbench.open(open.path, line: open.line) }
        }
        await replyFinished(sessionID: id, failed: outcome.failed || outcome.interrupted)
    }

    /// Used by the self-check: continues a session that was started outside the app and waits for the reply.
    func selfTestContinue(_ id: String, text: String) async -> (listed: Bool, earlier: Int, reply: String) {
        await refreshTerminalSessions(force: true)
        let listed = sessions.contains { $0.id == id && $0.isClaude }
        selectedID = id
        await reloadMessages()
        let earlier = items.count
        await send(text)
        for _ in 0..<900 where busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let reply = claude[id]?.lines.last { $0.role == "assistant" }?.text ?? ""
        endCopy(of: id)
        claude[id] = nil
        ClaudeStore.remove(id)
        rebuildSessions()
        return (listed, earlier, reply)
    }

    /// Used by the self-check only, on throwaway conversations in a scratch folder.
    var selfTestAllowsEverything = false
    /// Set by the self-check to say it will answer plan reviews itself.
    var selfTestPlanAnswer: Bool?
    func selfTestNotes(_ id: String) -> [String] { (claude[id]?.lines ?? []).filter { $0.role == "note" }.map(\.text) }

    /// Used by the self-check: sends a message to a Claude Code conversation without waiting for the reply.
    func selfTestSay(_ id: String, _ text: String) async { await sendClaude(id, text) }
    func selfTestIsRunning(_ id: String) -> Bool { turns[id]?.isRunning ?? false }
    func selfTestReplies(_ id: String) -> [String] { (claude[id]?.lines ?? []).filter { $0.role == "assistant" }.map(\.text) }
    func selfTestSetModel(_ id: String, _ model: String) { claude[id]?.modelID = model }
    func selfTestForget(_ id: String) { endCopy(of: id); claude[id] = nil; ClaudeStore.remove(id); rebuildSessions() }

    /// Used by the self-check: runs one message through Claude Code and waits for it.
    func selfTestClaude(directory: String, model: String, text: String, onKey: Bool, files: [URL] = [], movedTo: String? = nil) async -> (reply: String, paid: Bool, notes: [String]) {
        let id = createClaudeConversation(directory: directory, model: model, effort: "low")
        selectedID = id
        claudeAttachments[id] = files.map { Attachment(url: $0) }
        if let movedTo { setFilesFolder(id, to: movedTo) }
        await sendClaude(id, text, onKey: onKey)
        for _ in 0..<900 where busy.contains(id) { try? await Task.sleep(nanoseconds: 100_000_000) }
        let lines = claude[id]?.lines ?? []
        let result = (lines.filter { $0.role == "assistant" }.map(\.text).joined(separator: " "), paidConversations.contains(id),
                      lines.filter { $0.role == "note" }.map(\.text))
        endCopy(of: id)
        claude[id] = nil
        ClaudeStore.remove(id)
        rebuildSessions()
        return result
    }
}

// MARK: - Helper agents, slash commands and plan review (the same for Claude Code and OpenCode)

extension AppState {
    enum SlashOutcome { case done, send(String) }

    // MARK: Helpers

    /// The helpers to show for the conversation on screen.
    var shownHelpers: [HelperTask] {
        guard let id = selectedID else { return [] }
        return (helpers[id] ?? []).filter { $0.isRecent() }
    }

    /// An event from a helper agent's own conversation in OpenCode: look again at the helpers of the one on screen.
    private func helperActivity(in childID: String, _ event: ServerEvent) {
        guard let parent = selectedID, !isClaudeConversation(parent) else { return }
        let ending = event.type.hasPrefix("session.execution.")
        // Text streams in many small events; looking again about once a second is plenty.
        guard ending || Date().timeIntervalSince(lastHelperRefresh) > 1 else { return }
        lastHelperRefresh = Date()
        Task { await refreshOpenCodeHelpers(parent) }
    }

    /// Reads the helper agents OpenCode started from this conversation.
    func refreshOpenCodeHelpers(_ parent: String) async {
        guard let client, !isClaudeConversation(parent), let children = try? await client.listChildren(of: parent) else { return }
        let known = Dictionary(uniqueKeysWithValues: (helpers[parent] ?? []).map { ($0.id, $0) })
        helpers[parent] = children.compactMap { child -> HelperTask? in
            guard let id = child["id"] as? String else { return nil }
            let time = child["time"] as? [String: Any] ?? [:]
            let started = Date(timeIntervalSince1970: ((time["created"] as? Double) ?? 0) / 1000)
            let outcome = child["outcome"] as? String
            var task = known[id] ?? HelperTask(id: id, title: child["title"] as? String ?? "Helper", kind: child["agent"] as? String ?? "agent")
            task.title = child["title"] as? String ?? task.title
            task.started = started
            task.childSessionID = id
            let working = busy.contains(id) || outcome == nil
            let status: HelperTask.Status = working ? .working : HelperUpdate.status(outcome ?? "")
            if task.status != status || task.ended == nil {
                task.status = status
                task.ended = working ? nil : Date(timeIntervalSince1970: ((time["idle"] as? Double) ?? (time["updated"] as? Double) ?? 0) / 1000)
            }
            return task
        }.sorted { $0.started < $1.started }
    }

    /// What a helper was asked and what it said, for the detail view.
    func helperTranscript(_ task: HelperTask) async -> String {
        if let child = task.childSessionID, let client, let messages = try? await client.listMessages(sessionID: child) {
            let asked = messages.first { $0.role == .user }?.text ?? ""
            let said = messages.filter { $0.role == .assistant }.map(\.text).joined(separator: "\n\n")
            return [asked.isEmpty ? nil : "Asked to:\n\(asked)", said.isEmpty ? "It has not said anything yet." : "It said:\n\(said)"]
                .compactMap { $0 }.joined(separator: "\n\n")
        }
        return [task.prompt.isEmpty ? nil : "Asked to:\n\(task.prompt)",
                task.report.isEmpty ? (task.status == .working ? "Still working\(task.detail.isEmpty ? "." : ": \(task.detail)")" : "It gave no report.") : "It reported:\n\(task.report)"]
            .compactMap { $0 }.joined(separator: "\n\n")
    }

    // MARK: Slash commands

    /// The commands to offer for what is in the message box right now.
    var slashMatches: [SlashCommand] {
        guard let id = selectedID, draft.hasPrefix("/") else { return [] }
        return SlashCommand.matches(for: draft, in: slashCommands[id] ?? SlashCommand.appCommands)
    }

    /// Fetches the assistant's own list of commands for the conversation on screen, once.
    func loadSlashCommands() {
        guard let id = selectedID, !loadingCommands.contains(id), (slashCommands[id]?.count ?? 0) <= SlashCommand.appCommands.count else { return }
        loadingCommands.insert(id)
        let directory = folder(for: id)
        let viaClaude = isClaudeConversation(id) || terminal[id] != nil
        Task {
            let list = viaClaude ? await ClaudeTurn.fetchCommands(directory: directory) : await (client?.listSlashCommands(directory: directory) ?? [])
            // A running copy may have reported a fresher list in the meantime; keep that one.
            if (slashCommands[id]?.count ?? 0) <= SlashCommand.appCommands.count { slashCommands[id] = SlashCommand.merged(list) }
            loadingCommands.remove(id)
        }
    }

    /// Puts a command in the message box, ready for anything to be typed after it.
    func choose(_ command: SlashCommand) {
        draft = "/" + command.name + " "
    }

    /// Carries out something typed after a slash. Returns what, if anything, should still be sent as a message.
    func runSlash(_ id: String, _ text: String) async -> SlashOutcome {
        guard let (name, rest) = SlashCommand.parse(text) else { return .send(text) }
        let viaClaude = isClaudeConversation(id)
        if name.lowercased() == "plan" {
            await setPlanMode(id, true)
            return rest.isEmpty ? .done : .send(rest)
        }
        // Claude Code reads slash commands itself, straight from the message.
        if viaClaude { return .send(text) }
        guard let client else { return .send(text) }
        if name.lowercased() == "compact" {
            do { try await client.compact(sessionID: id) } catch { errorMessage = error.localizedDescription }
            return .done
        }
        let known = slashCommands[id] ?? []
        let listed = known.isEmpty || known.count <= SlashCommand.appCommands.count
            ? SlashCommand.merged(await client.listSlashCommands(directory: folder(for: id))) : known
        if slashCommands[id] == nil || listed.count > known.count { slashCommands[id] = listed }
        guard let command = listed.first(where: { $0.name.lowercased() == name.lowercased() && $0.kind != .app }) else { return .send(text) }
        switch command.kind {
        case .skill:
            do { try await client.activateSkill(sessionID: id, id: command.skillID ?? command.name) } catch {
                errorMessage = error.localizedDescription
                return .done
            }
            // With nothing after it, ask the assistant to use the skill, so switching it on visibly does something.
            return .send(rest.isEmpty ? "Use the \(command.name) skill." : rest)
        default:
            items.append(ChatItem(id: "pending-\(UUID().uuidString)", role: .user, text: text))
            busy.insert(id)
            do { try await client.runCommand(sessionID: id, name: command.name, text: rest) } catch {
                busy.remove(id)
                errorMessage = error.localizedDescription
            }
            return .done
        }
    }

    // MARK: Plan first

    var planFirst: Bool { selectedID.map { planMode.contains($0) } ?? false }

    func togglePlanFirst() {
        guard let id = selectedID else { return }
        Task { await setPlanMode(id, !planMode.contains(id)) }
    }

    /// Turns "plan first" on or off for a conversation: the assistant plans and waits for approval before changing anything.
    func setPlanMode(_ id: String, _ on: Bool) async {
        if terminal[id] != nil, claude[id] == nil { await adopt(id) }
        if on { planMode.insert(id) } else { planMode.remove(id) }
        if isClaudeConversation(id) {
            if let live = turns[id], live.isRunning { applyPlanMode(id, to: live) }
            return
        }
        guard let client else { return }
        if on {
            if agentBeforePlan[id] == nil {
                let now = (try? await client.sessionDetails(id))?["agent"] as? String
                agentBeforePlan[id] = (now == nil || now == "plan") ? "build" : now
            }
            do { try await client.switchAgent(sessionID: id, agent: "plan") } catch {
                planMode.remove(id)
                errorMessage = "Plan first could not be turned on: \(error.localizedDescription)"
            }
        } else {
            try? await client.switchAgent(sessionID: id, agent: agentBeforePlan[id] ?? "build")
            agentBeforePlan[id] = nil
        }
    }

    /// Makes a running copy of Claude Code match what the conversation wants.
    fileprivate func applyPlanMode(_ id: String, to turn: ClaudeTurn) {
        let wanted = planMode.contains(id)
        if wanted, claudeMode[id] != "plan" {
            claudeMode[id] = "plan"
            turn.setMode("plan")
        } else if !wanted, claudeMode[id] == "plan" {
            let back = claudeModeBeforePlan[id] ?? "default"
            claudeMode[id] = back
            turn.setMode(back)
        }
    }

    /// OpenCode's planning agent has finished a reply: that reply is the plan, so ask for the decision.
    fileprivate func offerOpenCodePlan(_ id: String) async {
        guard planMode.contains(id), !isClaudeConversation(id), planReview == nil, let client,
              let messages = try? await client.listMessages(sessionID: id) else { return }
        var parts: [String] = []
        for item in messages.reversed() {
            if item.role == .user { break }
            if item.role == .assistant { parts.insert(item.text, at: 0) }
        }
        let plan = parts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !plan.isEmpty else { return }
        if selfTestAllowsEverything, selfTestPlanAnswer == nil { return }
        if selectedID != id { selectedID = id }
        planReview = PlanReview(id: UUID().uuidString, sessionID: id, plan: plan)
    }

    /// The person's decision on a plan. With `approve` the assistant starts; otherwise `changes` goes back to it
    /// and it plans again. Empty changes with no approval means "not now": it stops and waits.
    func answerPlan(approve: Bool, changes: String = "") {
        guard let review = planReview else { return }
        planReview = nil
        let id = review.sessionID
        let wanted = changes.trimmingCharacters(in: .whitespacesAndNewlines)
        if let requestID = review.claudeRequestID {
            if approve {
                planMode.remove(id)
                turns[id]?.answerPermission(requestID: requestID, allow: true, input: review.claudeInput)
            } else {
                let message = wanted.isEmpty
                    ? "The person has not approved this plan. Do not start. Stop here and wait for what they say next."
                    : "The person wants the plan changed before you start. Revise it and present it again. What they said: \(wanted)"
                if !wanted.isEmpty { appendClaudeLine(id, role: "user", text: wanted) }
                turns[id]?.answerPermission(requestID: requestID, allow: false, input: review.claudeInput, message: message)
            }
            return
        }
        Task {
            if approve {
                await setPlanMode(id, false)
                if selectedID != id { selectedID = id }
                await send("The plan is approved. Go ahead and carry it out.")
            } else if !wanted.isEmpty {
                if selectedID != id { selectedID = id }
                await send(wanted)
            }
        }
    }

    // MARK: For the self-check

    func selfTestHelpers(_ id: String) -> [HelperTask] { helpers[id] ?? [] }
    func selfTestCommands(_ id: String) -> [SlashCommand] { slashCommands[id] ?? [] }
}
