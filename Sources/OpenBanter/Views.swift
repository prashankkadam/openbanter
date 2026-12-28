import SwiftUI

struct ContentView: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        NavigationSplitView {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 380)
        } detail: {
            ConversationView()
        }
        .task { await state.start() }
        .alert("Something went wrong", isPresented: Binding(
            get: { state.errorMessage != nil },
            set: { if !$0 { state.errorMessage = nil } }
        )) {
            Button("OK") { state.errorMessage = nil }
        } message: {
            Text(state.errorMessage ?? "")
        }
        .sheet(item: $state.permission) { request in
            PermissionView(request: request)
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject var state: AppState
    @State private var renaming: SessionInfo?
    @State private var newName = ""
    @State private var deleting: SessionInfo?

    var body: some View {
        List(selection: $state.selectedID) {
            ForEach(state.sessions) { session in
                VStack(alignment: .leading, spacing: 2) {
                    Text(session.title)
                        .lineLimit(1)
                    HStack(spacing: 4) {
                        if state.busy.contains(session.id) {
                            ProgressView().controlSize(.mini)
                        }
                        Text(session.isClaude ? "Claude Code" : "OpenCode")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(session.isClaude ? Color.orange : Color.blue)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background((session.isClaude ? Color.orange : Color.blue).opacity(0.15), in: Capsule())
                            .fixedSize()
                        Text(state.hasOwnFilesFolder(session.id) ? URL(fileURLWithPath: state.folder(for: session.id)).lastPathComponent : session.folderName)
                        Text("·")
                        Text(session.updated, format: .relative(presentation: .named))
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .padding(.vertical, 2)
                .tag(session.id)
                .contextMenu {
                    Button("Rename…") {
                        newName = session.title
                        renaming = session
                    }
                    Button("Branch Conversation") { Task { await state.branch(session.id) } }
                    Button("Undo Last Reply…") { state.confirmUndo(session.id) }
                    Divider()
                    Button("Change Folder…") { state.chooseFilesFolder(session.id) }
                    if state.hasOwnFilesFolder(session.id) {
                        Button("Go Back to \(session.folderName)") { state.setFilesFolder(session.id, to: nil) }
                    }
                    Divider()
                    Button("Delete…", role: .destructive) { deleting = session }
                }
            }
        }
        .alert("Rename conversation", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") {
                if let session = renaming {
                    let name = newName
                    Task { await state.rename(session.id, to: name) }
                }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text("Shown in this list. For a Claude Code conversation the name is kept by OpenBanter only.")
        }
        .confirmationDialog(
            "Delete “\(deleting?.title ?? "")”?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })
        ) {
            Button("Delete", role: .destructive) {
                if let session = deleting { Task { await state.delete(session.id) } }
                deleting = nil
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: {
            Text(deleting?.isClaude == true
                 ? "It is removed from OpenBanter. The record Claude Code keeps on this Mac is left alone."
                 : "It is deleted from OpenCode too, so it also disappears from the terminal. This cannot be undone.")
        }
        .toolbar {
            ToolbarItem {
                Button {
                    Task { await state.newConversation() }
                } label: {
                    Label("New conversation", systemImage: "square.and.pencil")
                }
                .help("New conversation")
            }
        }
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 6) {
                Circle()
                    .fill(state.connected ? Color.green : Color.orange)
                    .frame(width: 7, height: 7)
                Text(state.status)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                Spacer()
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
        }
    }
}

struct ConversationView: View {
    @EnvironmentObject var state: AppState
    private let bottomID = "bottom"
    @State private var showStatus = false

    var body: some View {
        HSplitView {
            chat
                .frame(minWidth: 360)
            if state.showWorkbench {
                WorkbenchView(bench: state.workbench)
            }
        }
        .sheet(item: $state.planReview) { review in
            PlanReviewView(review: review)
        }
        .sheet(item: $state.handover) { job in
            HandoverSheet(job: job)
        }
        .sheet(item: $state.question) { ask in
            QuestionSheet(ask: ask)
        }
        .navigationTitle(state.selected?.title ?? "OpenBanter")
        .navigationSubtitle(state.selectedID.map { state.folder(for: $0) } ?? "")
        .toolbar { toolbarItems }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        if state.items.isEmpty && state.liveText.isEmpty {
                            EmptyHint()
                        }
                        ForEach(state.items) { item in
                            MessageRow(item: item)
                        }
                        if !state.liveText.isEmpty {
                            MessageRow(item: ChatItem(id: "live", role: .assistant, text: state.liveText))
                        } else if state.isBusy {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Working…").foregroundStyle(.secondary)
                            }
                        }
                        Color.clear.frame(height: 1).id(bottomID)
                    }
                    .padding(20)
                    .frame(maxWidth: 820, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: state.items) { _, _ in proxy.scrollTo(bottomID, anchor: .bottom) }
                .onChange(of: state.liveText) { _, _ in proxy.scrollTo(bottomID, anchor: .bottom) }
            }
            Divider()
            LinkStrip()
            if let notice = state.notice {
                NoticeBar(words: notice)
            }
            if !state.currentTodos.isEmpty {
                TodoStrip(todos: state.currentTodos)
            }
            if !state.shownHelpers.isEmpty {
                HelpersStrip()
            }
            SetupBanners()
            if state.voice != .off {
                VoiceBar()
            }
            Composer()
        }
    }

    @ToolbarContentBuilder
    private var toolbarItems: some ToolbarContent {
            ToolbarItem {
                if !state.routeLabel.isEmpty {
                    Text(state.routeLabel)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(state.routeIsPaid ? Color.orange : Color.secondary)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background((state.routeIsPaid ? Color.orange : Color.secondary).opacity(0.15), in: Capsule())
                        .help(state.routeIsPaid
                              ? "The latest reply here was billed to your API key, because a subscription limit was reached."
                              : "Which program is answering in this conversation, and how it is paid for.")
                        .padding(.trailing, 10)
                }
            }
            ToolbarItem {
                Button {
                    showStatus.toggle()
                } label: {
                    Label(state.currentUsage?.short ?? "Usage", systemImage: "gauge.with.dots.needle.33percent")
                        .labelStyle(.titleAndIcon)
                }
                .disabled(state.selectedID == nil)
                .help("How full this conversation is, what it has cost, and which outside tools the assistant has")
                .popover(isPresented: $showStatus, arrowEdge: .bottom) {
                    StatusPopover().environmentObject(state)
                }
                .padding(.trailing, 10)
            }
            ToolbarItem {
                if state.offersAgents {
                    Menu("Agent: \(state.currentAgentName)") {
                        ForEach(state.agents) { agent in
                            Button {
                                state.chooseAgent(agent)
                            } label: {
                                if agent.name == state.currentAgentName {
                                    Label(agent.name, systemImage: "checkmark")
                                } else {
                                    Text(agent.name)
                                }
                            }
                            .help(agent.summary)
                        }
                    }
                    .help("Which of OpenCode's agents answers in this conversation")
                    .padding(.trailing, 14)
                }
            }
            ToolbarItem {
                Menu(state.currentModelName) {
                    ForEach(state.models) { model in
                        Button(model.name) { state.switchModel(model) }
                    }
                }
                .disabled(state.selectedID == nil)
                .help("Model for this conversation")
                .padding(.trailing, 14)
            }
            ToolbarItem {
                Menu("Effort: \(state.currentEffort)") {
                    ForEach(["default"] + (state.currentModel?.efforts ?? []), id: \.self) { effort in
                        Button {
                            state.switchEffort(effort)
                        } label: {
                            if effort == state.currentEffort {
                                Label(effort, systemImage: "checkmark")
                            } else {
                                Text(effort)
                            }
                        }
                    }
                }
                .disabled((state.currentModel?.efforts ?? []).isEmpty)
                .help("How hard the model thinks before answering. Lower is faster.")
                .padding(.trailing, 14)
            }
            ToolbarItemGroup {
                Button {
                    state.showWorkbench.toggle()
                } label: {
                    Label("Code panel", systemImage: "sidebar.right")
                }
                .keyboardShortcut("e", modifiers: .command)
                .help("Show or hide the code panel (⌘E)")
            }
    }
}

struct EmptyHint: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Talk or type to start")
                .font(.title2.weight(.semibold))
            Text("Press ⌘R and just speak. Your message sends by itself after a \(format(state.pauseSeconds))-second pause, the answer is read out, then it listens again.")
                .foregroundStyle(.secondary)
        }
        .padding(.top, 40)
    }

    private func format(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(value)
    }
}

struct MessageRow: View {
    @EnvironmentObject var state: AppState
    let item: ChatItem

    var body: some View {
        switch item.role {
        case .user:
            HStack {
                Spacer(minLength: 60)
                VStack(alignment: .trailing, spacing: 6) {
                    if !item.attachments.isEmpty {
                        Label(item.attachments.joined(separator: ", "), systemImage: "paperclip")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if !item.text.isEmpty {
                        Text(item.text)
                            .textSelection(.enabled)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12))
            }
        case .assistant:
            VStack(alignment: .leading, spacing: 8) {
                Text(rendered(item.text))
                    .textSelection(.enabled)
                    .lineSpacing(3)
                    .frame(maxWidth: .infinity, alignment: .leading)
                // The reply still being written is left alone until it is whole.
                if item.id != "live" {
                    let pictures = state.pictures(in: item.text)
                    if !pictures.isEmpty { ReplyPicturesView(urls: pictures) }
                }
            }
        case .note:
            Label(item.text, systemImage: "wrench.and.screwdriver")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private func rendered(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

struct VoiceBar: View {
    @EnvironmentObject var state: AppState

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon)
                .foregroundStyle(state.voice == .hearing ? Color.red : Color.accentColor)
                .symbolEffect(.pulse, isActive: state.voice == .listening || state.voice == .hearing)
            Text(state.voice.label)
            if state.voice == .listening || state.voice == .hearing {
                ProgressView(value: Double(state.micLevel))
                    .frame(width: 90)
                    .help("How loud the microphone hears you")
            }
            if !state.lastHeard.isEmpty && state.voice != .hearing {
                Text("“\(state.lastHeard)”")
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            if state.voice == .speaking {
                Button("Skip") { state.stopSpeaking() }
                    .keyboardShortcut(.escape, modifiers: [])
            }
            Button("Stop") { state.stopVoice() }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(.bar)
    }

    private var icon: String {
        switch state.voice {
        case .speaking: return "speaker.wave.2.fill"
        case .thinking, .transcribing: return "ellipsis"
        default: return "waveform"
        }
    }
}

struct Composer: View {
    @EnvironmentObject var state: AppState
    @FocusState private var focused: Bool
    @State private var dropping = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if !state.attachments.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(state.attachments) { AttachmentChip(attachment: $0) }
                    }
                }
            }
            let matches = state.slashMatches
            if !matches.isEmpty {
                SlashMenu(commands: matches)
            }
            row
        }
        .padding(12)
        .onAppear { focused = true }
        .onChange(of: state.draft) { _, text in
            if text.hasPrefix("/") { state.loadSlashCommands() }
        }
        .onDrop(of: [.fileURL], isTargeted: $dropping) { providers in
            for provider in providers {
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    guard let url else { return }
                    Task { @MainActor in state.attach([url]) }
                }
            }
            return true
        }
        .overlay {
            if dropping {
                RoundedRectangle(cornerRadius: 10).stroke(Color.accentColor, style: StrokeStyle(lineWidth: 2, dash: [6])).padding(6)
            }
        }
    }

    private var row: some View {
        HStack(alignment: .bottom, spacing: 8) {
            Button {
                state.chooseAttachments()
            } label: {
                Image(systemName: "paperclip").font(.system(size: 16)).frame(width: 26, height: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .help("Attach pictures or files. You can also paste (⌘V) a copied picture, screenshot or file, or drop files here.")
            Button {
                state.togglePlanFirst()
            } label: {
                Image(systemName: state.planFirst ? "list.clipboard.fill" : "list.clipboard").font(.system(size: 15)).frame(width: 24, height: 36)
            }
            .buttonStyle(.plain)
            .foregroundStyle(state.planFirst ? Color.accentColor : Color.secondary)
            .disabled(state.selectedID == nil)
            .help(state.planFirst
                  ? "Plan first is on: the assistant shows a plan and waits for your approval before changing anything. Click to turn off."
                  : "Plan first: have the assistant show a plan and wait for your approval before it changes anything.")
            TextField(state.planFirst ? "Say what to plan (type / for commands)" : "Message the assistant (type / for commands)", text: $state.draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($focused)
                .onKeyPress(.tab) {
                    // Tab finishes the command being typed.
                    guard let first = state.slashMatches.first else { return .ignored }
                    state.choose(first)
                    return .handled
                }
                .onSubmit { state.sendDraft() }
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .frame(minHeight: 36)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).stroke(Color.secondary.opacity(0.25)))
            if state.isBusy && state.voice == .off {
                Button {
                    state.interrupt()
                } label: {
                    Image(systemName: "stop.circle.fill").font(.title).frame(width: 30, height: 36)
                }
                .buttonStyle(.plain)
                .help("Stop the reply")
            } else if state.voice != .off {
                // In a spoken conversation: one tap ends it.
                Button {
                    state.toggleVoice()
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "waveform")
                        Text("End")
                    }
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .frame(height: 30)
                    .background(Color.red, in: Capsule())
                    .frame(height: 36)
                }
                .buttonStyle(.plain)
                .help("End the spoken conversation (⌘R)")
            } else if state.draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && state.attachments.isEmpty {
                // Nothing typed: the button starts a spoken conversation instead of sending.
                Button {
                    state.toggleVoice()
                } label: {
                    Image(systemName: "waveform")
                        .font(.system(size: 14, weight: .bold))
                        .foregroundStyle(Color(nsColor: .windowBackgroundColor))
                        .frame(width: 30, height: 30)
                        .background(Color.primary, in: Circle())
                        .frame(width: 30, height: 36)
                }
                .buttonStyle(.plain)
                .disabled(state.selectedID == nil)
                .help("Talk instead of typing: start a spoken conversation (⌘R)")
            } else {
                Button {
                    state.sendDraft()
                } label: {
                    Image(systemName: "arrow.up.circle.fill").font(.title).frame(width: 30, height: 36)
                }
                .buttonStyle(.plain)
                .help("Send")
            }
        }
    }
}

/// One picture or file waiting to be sent: a small preview, its name, and a button to take it off.
struct AttachmentChip: View {
    @EnvironmentObject var state: AppState
    let attachment: Attachment

    var body: some View {
        HStack(spacing: 6) {
            if attachment.isPicture, let image = NSImage(contentsOf: attachment.url) {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
                    .frame(width: 34, height: 34)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                Image(systemName: "doc").frame(width: 22, height: 34)
            }
            Text(attachment.name).font(.caption).lineLimit(1).truncationMode(.middle).frame(maxWidth: 160)
            Button {
                state.removeAttachment(attachment.id)
            } label: {
                Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help("Remove")
        }
        .padding(.leading, 5)
        .padding(.trailing, 8)
        .padding(.vertical, 4)
        .background(Color.secondary.opacity(0.12), in: RoundedRectangle(cornerRadius: 9))
    }
}

struct PermissionView: View {
    @EnvironmentObject var state: AppState
    let request: PermissionRequest

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("The assistant is asking for permission")
                .font(.headline)
            Text(request.message ?? "It wants to: \(request.action)")
            if !request.resources.isEmpty {
                ScrollView {
                    Text(request.resources.joined(separator: "\n"))
                        .font(.system(.callout, design: .monospaced))
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 160)
                .padding(8)
                .background(Color.secondary.opacity(0.1), in: RoundedRectangle(cornerRadius: 8))
            }
            HStack {
                Button("Deny", role: .cancel) { state.answerPermission("reject") }
                Spacer()
                Button("Always allow") { state.answerPermission("always") }
                Button("Allow once") { state.answerPermission("once") }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 460)
    }
}
