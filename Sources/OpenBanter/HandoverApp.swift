import SwiftUI

/// One conversation being carried over to another model, from the question to the new session.
@MainActor
final class HandoverJob: ObservableObject, Identifiable {
    enum Phase: Equatable { case reading, asking, working(done: Int, of: Int), delivering, failed(String) }

    nonisolated let id = UUID()
    let source: SessionInfo
    let model: ModelInfo
    let effort: String?
    /// A message that got no answer before the switch; it is sent once the conversation has been carried over.
    let unanswered: String?
    let files: [Attachment]
    /// The conversation already linked to this one on the other side, if any.
    let existing: SessionInfo?

    @Published var phase = Phase.reading
    @Published var messages = 0
    @Published var newMessages = 0
    @Published var sizing: Handover.Sizing?
    @Published var newSizing: Handover.Sizing?
    /// The model did not say how much it can hold, so a cautious figure is used.
    var limitGuessed = false
    fileprivate var everything: [Handover.Item] = []
    fileprivate var news: [Handover.Item] = []
    fileprivate var canRead = 60_000
    /// The waiting message as it stands in the conversation's record.
    fileprivate var unansweredItem: String?
    fileprivate var task: Task<Void, Never>?

    init(source: SessionInfo, model: ModelInfo, effort: String?, unanswered: String?, files: [Attachment], existing: SessionInfo?) {
        self.source = source
        self.model = model
        self.effort = effort
        self.unanswered = unanswered
        self.files = files
        self.existing = existing
    }

    /// Who will receive the conversation.
    var receiver: String { model.providerID == "anthropic" ? "Anthropic" : "the provider “\(model.providerID)” set up in OpenCode" }
}

extension AppState {
    // MARK: - Two sessions about the same work

    /// The conversations linked to this one, newest link first.
    func partners(of id: String) -> [SessionInfo] {
        book.links.reversed().compactMap { $0.partner(of: id) }.compactMap { other in sessions.first { $0.id == other } }
    }

    /// Whether choosing this model means a different assistant, which cannot carry on the same conversation.
    func changesAssistant(_ id: String, to model: ModelInfo) -> Bool {
        isClaudeConversation(id) ? model.providerID != "anthropic" : routesToClaude(model)
    }

    /// Everything a conversation knows: what was said in it and what was carried into it. An error means it could not
    /// be read, which must never be taken for a conversation with nothing in it.
    func timeline(of id: String) async throws -> [Handover.Item] {
        let own = try await ownItems(of: id)
        let book = book
        return try await Task.detached { HandoverBook.timeline(own: own, packs: try book.carried(into: id)) }.value
    }

    /// What was said and done in a conversation itself.
    private func ownItems(of id: String) async throws -> [Handover.Item] {
        if isClaudeConversation(id) {
            // An unused branch has no record of its own yet; the one it came from has.
            let path = ClaudeHistory.file(for: id) ?? claude[id]?.forkOf.flatMap(ClaudeHistory.file(for:))
            if let path {
                let items = try await Task.detached(priority: .userInitiated) { try Handover.readClaude(path) }.value
                if !items.isEmpty { return items }
            }
            let conversation = claude[id]
            return (conversation?.lines ?? []).filter { $0.role != "note" }.map {
                Handover.Item(id: $0.id, date: conversation?.updated ?? Date(), kind: $0.role == "user" ? .person : .assistant,
                              text: Handover.withoutKeys($0.text), speaker: $0.role == "user" ? "" : (conversation?.modelID ?? ""))
            }
        }
        guard let client else { throw OpenCodeClient.ClientError.serviceNotFound("it is not connected") }
        let messages = try await client.allMessages(sessionID: id)
        return await Task.detached(priority: .userInitiated) { Handover.readOpenCode(messages) }.value
    }

    /// How much can be carried to a model, in its own tokens, into a new conversation or one that exists.
    func carryingRoom(for model: ModelInfo, directory: String, into existing: String?) async -> (room: Int, limit: Int, guessed: Bool) {
        if routesToClaude(model) {
            var report: (limit: Int, used: Int)?
            var waiting = 0
            if let existing {
                if terminal[existing] != nil, claude[existing] == nil { await adopt(existing) }
                report = await claudeRoom(existing)
                for file in claude[existing]?.carried ?? [] { waiting += Handover.tokens((try? String(contentsOfFile: file, encoding: .utf8)) ?? "") }
            } else {
                report = await ClaudeTurn.fetchRoom(directory: directory, model: model.modelID)
            }
            let known = report ?? (200_000, existing == nil ? 40_000 : (usage[existing ?? ""]?.used ?? 100_000))
            return (Handover.room(limit: min(known.limit, model.contextLimit ?? known.limit), output: model.outputLimit,
                                  alreadyUsed: known.used + Int(Double(waiting) * 1.45)), min(known.limit, model.contextLimit ?? known.limit), report == nil)
        }
        let limit = min(model.contextLimit ?? 128_000, model.inputLimit ?? .max)
        // A new OpenCode conversation starts with its own instructions and tools, which take several thousand.
        var used = 15_000
        if let existing, let client {
            let messages = (try? await client.rawMessages(sessionID: existing)) ?? []
            if let latest = messages.first(where: { $0["type"] as? String == "assistant" && $0["tokens"] is [String: Any] }) {
                used = max(used, UsageInfo.size(ofTokens: latest["tokens"] as? [String: Any] ?? [:]))
            }
            used += Int(Double(await client.waitingBackground(sessionID: existing)) * Handover.margin(provider: model.providerID, model: model.modelID))
        }
        return (Handover.room(limit: limit, output: model.outputLimit, alreadyUsed: used), limit, model.contextLimit == nil)
    }

    /// Asks how to go on with another assistant's model, after reading the conversation and measuring it.
    /// `agreed` skips the question, for when the person has just answered it elsewhere.
    @discardableResult
    func offerHandover(from id: String, to model: ModelInfo, effort: String?, unanswered: String? = nil, files: [Attachment] = [], agreed: Bool = false) -> Bool {
        guard let source = sessions.first(where: { $0.id == id }) else { return false }
        guard !busy.contains(id) else {
            show(notice: "Wait for the assistant to finish, or stop it, before carrying the conversation over.")
            return false
        }
        guard handover == nil else {
            show(notice: "Another conversation is being carried over. Finish that first, then choose the model again.")
            return false
        }
        let wantsClaude = routesToClaude(model)
        let job = HandoverJob(source: source, model: model, effort: effort, unanswered: unanswered, files: files,
                              existing: partners(of: id).first { $0.isClaude == wantsClaude })
        handover = job
        job.task = Task {
            await prepare(job)
            if agreed, job.phase == .asking { await carry(job, intoExisting: job.existing != nil) }
        }
        return true
    }

    func prepare(_ job: HandoverJob) async {
        let id = job.source.id
        do {
            var all = try await timeline(of: id)
            // The message still waiting for an answer goes along as a message, not as history.
            if let asked = job.unanswered.map(Handover.withoutKeys), !asked.isEmpty,
               let last = all.lastIndex(where: { $0.kind == .person }), all[last].text.contains(asked) {
                job.unansweredItem = all[last].id
                all.remove(at: last)
            }
            guard !all.isEmpty || job.unansweredItem != nil else {
                job.phase = .failed("Nothing has been said in this conversation yet.")
                return
            }
            job.everything = all
            job.messages = all.filter { $0.kind != .tool }.count
            let margin = Handover.margin(provider: job.model.providerID, model: job.model.modelID)
            let about = Handover.Source(title: job.source.title, from: "", folder: folder(for: id), copy: Handover.folder.path)
            async let fresh = carryingRoom(for: job.model, directory: job.source.directory, into: nil)
            if let existing = job.existing {
                let theirs = try await timeline(of: existing.id)
                job.news = HandoverBook.news(from: all, for: theirs, packs: try book.carried(into: existing.id))
                job.newMessages = job.news.filter { $0.kind != .tool }.count
                let room = await carryingRoom(for: job.model, directory: job.source.directory, into: existing.id)
                job.newSizing = await Task.detached { [news = job.news] in Handover.measure(news, source: about, margin: margin, room: room.room) }.value
            }
            let room = await fresh
            job.limitGuessed = room.guessed
            job.canRead = room.limit / 2
            job.sizing = await Task.detached { Handover.measure(all, source: about, margin: margin, room: room.room) }.value
            if !Task.isCancelled { job.phase = .asking }
        } catch {
            if !Task.isCancelled { job.phase = .failed("The conversation could not be read, so nothing was carried over. \(error.localizedDescription)") }
        }
    }

    func startCarrying(_ job: HandoverJob, intoExisting: Bool) {
        job.task = Task { await carry(job, intoExisting: intoExisting) }
    }

    func cancelHandover(_ job: HandoverJob) {
        // Once it is being handed over it only takes a moment, and half a handover would be worse.
        guard job.phase != .delivering else { return }
        job.task?.cancel()
        if handover === job { handover = nil }
        // A spoken conversation was waiting for an answer that will not come; go back to listening.
        if job.unanswered != nil { Task { await replyFinished(sessionID: job.source.id, failed: true) } }
    }

    /// A copy of a conversation has been told the same things.
    func copyCarried(from id: String, to other: String) {
        guard let packs = book.packs[id] else { return }
        book.packs[other] = packs
        if AppState.savesLinks { book.save() }
    }

    /// Carries the conversation over and goes to the session it now continues in. Returns that session.
    @discardableResult
    func carry(_ job: HandoverJob, intoExisting: Bool) async -> String? {
        let id = job.source.id
        let existing = intoExisting ? job.existing : nil
        if let existing, busy.contains(existing.id) {
            job.phase = .failed("The other session is still working. Wait for it to finish, or stop it, then try again.")
            return nil
        }
        let items = existing == nil ? job.everything : job.news
        let viaClaude = routesToClaude(job.model)
        do {
            var destination = existing?.id
            var composed: Handover.Composed?
            if !items.isEmpty {
                guard let room = existing == nil ? job.sizing?.room : job.newSizing?.room else { throw Handover.Problem.noRoom }
                job.phase = .working(done: 0, of: 0)
                let mark = UUID().uuidString.lowercased()
                let title = Handover.withoutKeys(job.source.title)
                let copy = try await Task.detached { try Handover.save(Handover.fullCopy(items, title: title), as: "\(mark)-full.md") }.value
                let speaker = models.first { $0.modelID == job.source.modelID && $0.providerID == job.source.providerID }?.name ?? job.source.modelID ?? "another model"
                let source = Handover.Source(title: title, from: "\(speaker), through \(job.source.isClaude ? "Claude Code" : "OpenCode")", folder: folder(for: id),
                                             copy: copy, onlyNew: existing != nil, mark: mark)
                let result = try await compose(items, source: source, room: room, job: job, viaClaude: viaClaude)
                try Task.checkCancellation()
                let text = try Handover.save(result.text, as: "\(mark).txt")
                composed = result
                let pack = HandoverPack(items: items, alsoKnown: job.unansweredItem.map { [$0] } ?? [])
                let packFile = try await Task.detached { try Handover.save(String(decoding: JSONEncoder().encode(pack), as: UTF8.self), as: "\(mark)-items.json") }.value
                try Task.checkCancellation()
                job.phase = .delivering
                Log.write("handover: \(result.tokens) tokens for a room of \(room), \(result.wordForWord) messages word for word, \(result.condensed) condensed, \(result.leftOut) left out")
                // On its own, so that closing the window now cannot leave it half done.
                destination = try await Task { @MainActor in
                    let made = try await self.deliver(result, file: text, title: title, job: job, existing: existing?.id, viaClaude: viaClaude)
                    self.remember(from: id, to: made, pack: packFile)
                    return made
                }.value
            } else {
                job.phase = .delivering
                // Nothing to carry: go to the linked session, or to a new one when only the unanswered message is to go along.
                if let existing { try await useModel(job.model, effort: job.effort, in: existing.id, viaClaude: viaClaude) }
                else if let client, !viaClaude, let created = try await client.createSession(directory: job.source.directory) {
                    try await useModel(job.model, effort: job.effort, in: created.id, viaClaude: false)
                    destination = created.id
                }
                if let destination, let known = job.unansweredItem {
                    let pack = String(decoding: try JSONEncoder().encode(HandoverPack(items: [], alsoKnown: [known])), as: UTF8.self)
                    remember(from: id, to: destination, pack: try Handover.save(pack, as: "\(UUID().uuidString.lowercased())-items.json"))
                }
            }
            guard let destination else { throw Handover.Problem.nothing }
            if handover === job { handover = nil }
            await goOn(in: destination, from: id, job: job, composed: composed)
            return destination
        } catch is CancellationError {
            return nil
        } catch {
            if Task.isCancelled { return nil }
            Log.write("handover: failed: \(error.localizedDescription)")
            job.phase = .failed(error.localizedDescription)
            return nil
        }
    }

    private func compose(_ items: [Handover.Item], source: Handover.Source, room: Int, job: HandoverJob, viaClaude: Bool) async throws -> Handover.Composed {
        let model = job.model
        let canRead = job.canRead
        let margin = Handover.margin(provider: model.providerID, model: model.modelID)
        let progress: @Sendable (Int, Int) async -> Void = { done, total in await MainActor.run { job.phase = .working(done: done, of: total) } }
        if viaClaude {
            return try await Task.detached {
                try await Handover.compose(items, source: source, margin: margin, room: room, canRead: canRead, atOnce: 6,
                                           condense: { try await ClaudeTurn.write(Handover.condensePrompt($0, words: $1), model: model.modelID) }, progress: progress)
            }.valueCancellingWithParent()
        }
        guard let client else { throw Handover.Problem.couldNotCondense("OpenCode is not connected.") }
        // A session out of sight does the condensing, and only exists when there is something to condense.
        let worker = WorkingSession(client: client, model: model)
        do {
            let result = try await Task.detached {
                try await Handover.compose(items, source: source, margin: margin, room: room, canRead: canRead, atOnce: 10,
                                           condense: { try await client.write(sessionID: worker.id(), prompt: Handover.condensePrompt($0, words: $1)) }, progress: progress)
            }.valueCancellingWithParent()
            await worker.end()
            return result
        } catch {
            await worker.end()
            throw error
        }
    }

    /// Gives the text to the session that will carry on, making the session if there is none yet.
    private func deliver(_ composed: Handover.Composed, file: String, title: String, job: HandoverJob, existing: String?, viaClaude: Bool) async throws -> String {
        let from = job.source.isClaude ? "Claude Code" : "OpenCode"
        let note = AppState.carriedNote(composed, from: from, onlyNew: existing != nil)
        let id: String
        if viaClaude {
            id = existing ?? createClaudeConversation(directory: job.source.directory, model: job.model.modelID, effort: job.effort)
            updateClaude(id) {
                if existing == nil { $0.title = title }
                $0.carried = ($0.carried ?? []) + [file]
            }
            try await useModel(job.model, effort: job.effort, in: id, viaClaude: true)
            appendClaudeLine(id, role: "note", text: note)
        } else {
            guard let client else { throw Handover.Problem.couldNotCondense("OpenCode is not connected.") }
            if let existing { id = existing } else {
                guard let created = try await client.createSession(directory: job.source.directory) else { throw Handover.Problem.couldNotCondense("OpenCode did not make a session.") }
                id = created.id
            }
            do {
                if existing == nil { try? await client.renameSession(id, title: title) }
                try await useModel(job.model, effort: job.effort, in: id, viaClaude: false)
                try await client.addBackground(sessionID: id, text: composed.text, description: note)
            } catch {
                if existing == nil { try? await client.deleteSession(id) }
                throw error
            }
        }
        if existing == nil, hasOwnFilesFolder(job.source.id) { setFilesFolder(id, to: folder(for: job.source.id)) }
        return id
    }

    private func useModel(_ model: ModelInfo, effort: String?, in id: String, viaClaude: Bool) async throws {
        if viaClaude {
            if terminal[id] != nil, claude[id] == nil { await adopt(id) }
            updateClaude(id) {
                $0.modelID = model.modelID
                if let effort { $0.effort = effort == "default" ? nil : effort }
                if let kept = $0.effort, !model.efforts.contains(kept) { $0.effort = nil }
            }
        } else {
            let kept = effort ?? sessions.first { $0.id == id }?.variant
            try await client?.switchModel(sessionID: id, model: model, effort: kept.flatMap { model.efforts.contains($0) ? $0 : nil })
        }
    }

    /// Notes that a conversation has been given a pack of messages from another, and that the two belong together.
    func remember(from id: String, to other: String, pack: String) {
        book.links.removeAll { $0.partner(of: id) == other }
        book.links.append(HandoverLink(a: id, b: other))
        book.packs[other, default: []].append(pack)
        if AppState.savesLinks { book.save() }
    }

    private func goOn(in id: String, from source: String, job: HandoverJob, composed: Handover.Composed?) async {
        await refreshSessions()
        let talking = voiceSessionID == source
        if talking { stopVoice() }
        selectedID = id
        if let composed {
            show(notice: AppState.carriedNote(composed, from: job.source.isClaude ? "Claude Code" : "OpenCode", onlyNew: job.existing?.id == id))
        } else if job.existing?.id == id {
            show(notice: "Nothing new to carry over. This session already has everything.")
        }
        if let prompt = job.unanswered, !prompt.isEmpty {
            attachments = job.files
            await send(Handover.withoutKeys(prompt))
        }
        if talking { await startVoice() }
    }

    /// What was carried over, in a sentence.
    nonisolated static func carriedNote(_ composed: Handover.Composed, from: String, onlyNew: Bool) -> String {
        func count(_ n: Int) -> String { "\(n) message\(n == 1 ? "" : "s")" }
        var words = "Carried over from \(from): \(count(composed.wordForWord))\(onlyNew ? " since last time" : "") word for word"
        if composed.condensed > 0 { words += ", and the \(count(composed.condensed)) before that condensed to fit" }
        if composed.leftOut > 0 { words += ". \(count(composed.leftOut)) could not be made to fit and \(composed.leftOut == 1 ? "is" : "are") only in the saved copy, which the assistant can search" }
        return words + "."
    }

    /// Goes to the linked conversation, taking along what has happened here since it was last told.
    func bringAlong(to partner: SessionInfo) {
        guard let id = selectedID else { return }
        let known = models.first { $0.modelID == partner.modelID && $0.providerID == partner.providerID }
        let instead = known ?? (partner.isClaude ? models.first { $0.providerID == "anthropic" } : defaultModel.flatMap { $0.providerID == "anthropic" ? nil : $0 })
        guard let model = instead else {
            show(notice: "The model that session used is not available any more. Choose another from the model menu.")
            return
        }
        offerHandover(from: id, to: model, effort: partner.variant, agreed: known != nil)
    }
}

/// The hidden OpenCode session that condenses text: made when first needed, deleted at the end.
private actor WorkingSession {
    private let client: OpenCodeClient
    private let model: ModelInfo
    private var making: Task<String, Error>?

    init(client: OpenCodeClient, model: ModelInfo) {
        self.client = client
        self.model = model
    }

    func id() async throws -> String {
        if making == nil {
            let folder = FileManager.default.temporaryDirectory.appendingPathComponent("openbanter-working", isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            making = Task { [client, model] in try await client.startWorkingSession(directory: folder.path, model: model) }
        }
        do { return try await making!.value } catch { making = nil; throw error }
    }

    func end() async {
        // Apart from the work it was for: when that is cancelled, this must still go through.
        await Task.detached { [making, client] in
            if let made = try? await making?.value { try? await client.deleteSession(made) }
        }.value
        making = nil
    }
}

private extension Task where Failure == Error {
    /// Waits for work moved off the main thread, and stops it if the one waiting is stopped.
    func valueCancellingWithParent() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}

// MARK: - On screen

struct HandoverSheet: View {
    @EnvironmentObject var state: AppState
    @ObservedObject var job: HandoverJob

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Continue with \(job.model.name)").font(.title3.weight(.semibold))
            switch job.phase {
            case .reading:
                waiting("Reading the conversation…")
            case .working(_, let total) where total == 0:
                waiting("Carrying the conversation over…")
            case .delivering:
                waiting("Handing the conversation over…")
            case .working(let done, let total):
                VStack(alignment: .leading, spacing: 6) {
                    ProgressView(value: Double(done), total: Double(total))
                    Text("Condensing the oldest part, \(done) of \(total) pieces done. This can take a few minutes.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            case .failed(let why):
                Text(why).fixedSize(horizontal: false, vertical: true)
            case .asking:
                question
            }
            buttons
        }
        .padding(20)
        .frame(width: 500, alignment: .leading)
        .interactiveDismissDisabled()
    }

    private func waiting(_ words: String) -> some View {
        HStack(spacing: 8) { ProgressView().controlSize(.small); Text(words).foregroundStyle(.secondary) }
    }

    @ViewBuilder private var question: some View {
        Text("This model runs through \(job.model.providerID == "anthropic" ? "Claude Code" : "OpenCode"), which keeps its own sessions. The conversation can be carried over to a session there. This one stays as it is, and you can go back and forth.")
            .fixedSize(horizontal: false, vertical: true)
        if let existing = job.existing, let sizing = job.newSizing {
            fact("arrow.left.arrow.right", "Linked session “\(existing.title)”: " + (job.newMessages == 0 ? "it already has everything." : "\(job.newMessages) new message\(job.newMessages == 1 ? "" : "s") to bring along. " + fit(sizing)))
        }
        if let sizing = job.sizing {
            fact("doc.text", (job.existing == nil ? "" : "New session: ") + "\(job.messages) messages. " + fit(sizing))
        }
        fact("wrench.and.screwdriver", "What tools printed is shortened to a line each, except the latest. The full output is saved on this Mac, where the assistant can look it up.")
        fact("lock", "The conversation will be sent to \(job.receiver). Anything that looks like an API key is removed first.")
    }

    private func fit(_ sizing: Handover.Sizing) -> String {
        let size = "about \(sizing.whole.formatted(.number.notation(.compactName))) tokens, with room for \(sizing.room.formatted(.number.notation(.compactName)))\(job.limitGuessed ? " (a cautious guess; the model does not say)" : "")"
        if sizing.fits { return "Everything fits word for word (\(size)). The model reads it with every reply, so a long one costs more." }
        return "Too long to fit whole (\(size)). The newest part goes word for word and the oldest is condensed by \(job.model.name), using as much of the room as possible."
    }

    private func fact(_ symbol: String, _ words: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            Text(words).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var buttons: some View {
        HStack {
            if job.phase == .asking, job.unanswered == nil {
                Button("Start Empty") {
                    state.cancelHandover(job)
                    state.switchWithoutContext(job.model, effort: job.effort)
                }
            }
            Spacer()
            Button(isFailed ? "Close" : "Cancel") { state.cancelHandover(job) }.keyboardShortcut(.cancelAction).disabled(job.phase == .delivering)
            if job.phase == .asking {
                if job.existing != nil {
                    Button("New Session") { state.startCarrying(job, intoExisting: false) }
                    Button(job.newMessages == 0 ? "Go to Linked Session" : "Update Linked Session") { state.startCarrying(job, intoExisting: true) }
                        .keyboardShortcut(.defaultAction)
                } else {
                    Button("Carry Over") { state.startCarrying(job, intoExisting: false) }.keyboardShortcut(.defaultAction)
                }
            }
        }
    }

    private var isFailed: Bool { if case .failed = job.phase { return true }; return false }
}

/// Shown above the message box when the conversation has a counterpart with the other assistant.
struct LinkStrip: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        if let id = state.selectedID, let partner = state.partners(of: id).first {
            HStack(spacing: 8) {
                Image(systemName: "arrow.left.arrow.right").foregroundStyle(.secondary)
                Text("Also in \(partner.isClaude ? "Claude Code" : "OpenCode")\(name(of: partner).map { ", with \($0)" } ?? "")")
                    .font(.callout).lineLimit(1)
                Spacer()
                Button("Switch") { state.selectedID = partner.id }
                    .help("Go to that session as it is")
                Button("Switch and Update") { state.bringAlong(to: partner) }
                    .help("Go to that session and take along what was said here since it was last updated")
                    .disabled(state.busy.contains(id) || state.busy.contains(partner.id))
            }
            .controlSize(.small)
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
            .overlay(alignment: .bottom) { Divider() }
        }
    }

    private func name(of session: SessionInfo) -> String? {
        state.models.first { $0.modelID == session.modelID && $0.providerID == session.providerID }?.name ?? session.modelID
    }
}
