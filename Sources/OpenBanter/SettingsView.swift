import SwiftUI

/// A menu or banner button that opens Settings on a given tab.
struct OpenSettingsButton: View {
    let title: String
    let tab: String
    @Environment(\.openSettings) private var openSettings

    var body: some View {
        Button(title) {
            UserDefaults.standard.set(tab, forKey: "settings-tab")
            openSettings()
        }
    }
}

/// One strip above the message box: something is missing, here is the button that fixes it.
struct Banner<Actions: View>: View {
    let icon: String
    let text: String
    var progress: Double?
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: icon).foregroundStyle(Color.accentColor)
            Text(text).font(.callout).fixedSize(horizontal: false, vertical: true)
            if let progress {
                ProgressView(value: progress).frame(width: 110)
                Text("\(Int(progress * 100))%").font(.caption).monospacedDigit().foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            actions
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .background(Color.accentColor.opacity(0.08))
        .overlay(alignment: .bottom) { Divider() }
    }
}

/// The banners shown above the message box while something is missing or being fetched.
struct SetupBanners: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var setup: Setup

    var body: some View {
        VStack(spacing: 0) {
            if let folder = setup.blockedFolder {
                let short = (folder as NSString).abbreviatingWithTildeInPath
                Banner(icon: "lock.trianglebadge.exclamationmark",
                       text: setup.fixProblem.map { "\($0) \(Setup.fixCommand(for: folder))" }
                           ?? "macOS is not letting your account write to \(short), so assistants cannot be installed or started. This usually comes from an old install done with sudo. Fixing it gives the folder back to your account.") {
                    if setup.fixingFolder { ProgressView().controlSize(.small) }
                    Button("Fix…") { Task { await state.fixBlockedFolder() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(setup.fixingFolder)
                        .help("macOS will ask for your password. Runs: " + Setup.fixCommand(for: folder))
                    Button("Copy Command") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Setup.fixCommand(for: folder), forType: .string)
                    }
                    .help("To run it yourself in Terminal: " + Setup.fixCommand(for: folder))
                }
            }
            if let problem = state.connectProblem, setup.blockedFolder == nil, !state.needsOpenCode, !state.connected {
                Banner(icon: "bolt.horizontal.circle", text: problem) {
                    if state.connecting { ProgressView().controlSize(.small) }
                    Button("Try Again") { Task { await state.connect() } }
                        .buttonStyle(.borderedProminent)
                        .disabled(state.connecting)
                }
            }
            if state.needsOpenCode {
                if setup.installing == Assistant.openCode.name {
                    Banner(icon: "arrow.down.circle", text: "Installing OpenCode…") {
                        ProgressView().controlSize(.small)
                        OpenSettingsButton(title: "Show Details", tab: "assistants")
                    }
                } else {
                    Banner(icon: "exclamationmark.circle",
                           text: setup.installProblem ?? "OpenBanter talks to models through OpenCode, which is not on this Mac yet. Install OpenCode?") {
                        Button("Install OpenCode") { Task { await state.installOpenCode() } }
                            .buttonStyle(.borderedProminent)
                            .help(Assistant.openCode.installCommand ?? "")
                    }
                }
            }
            if let progress = setup.speechModelProgress {
                Banner(icon: "arrow.down.circle", text: "Getting the speech model (570 MB). This happens once.", progress: progress) {
                    Button("Cancel") { setup.cancelSpeechModel() }
                }
            }
            // The voice helper is optional and is offered only in Settings. Its progress shows here once someone starts it.
            if let progress = setup.helperProgress {
                    Banner(icon: "arrow.down.circle", text: setup.helperStatus ?? "Installing the voice helper…", progress: progress > 0 ? progress : nil) {
                        if progress == 0 { ProgressView().controlSize(.small) }
                    }
            }
            if setup.checked, !state.needsOpenCode, !setup.hideClaudeBanner, !state.useClaudeCode {
                if setup.found[.claudeCode] != nil {
                    Banner(icon: "person.2", text: "Claude Code is on this Mac. You can use it here for Claude models.") {
                        OpenSettingsButton(title: "Set Up…", tab: "assistants")
                        dismissClaude
                    }
                } else if setup.installing == nil {
                    Banner(icon: "person.2", text: "Use Claude Code too? It is not on this Mac yet.") {
                        OpenSettingsButton(title: "Install…", tab: "assistants")
                        dismissClaude
                    }
                }
            }
        }
    }

    private var dismissClaude: some View {
        Button {
            setup.hideClaudeBanner = true
        } label: {
            Image(systemName: "xmark")
        }
        .buttonStyle(.borderless)
        .help("Hide this. Assistants can be added any time in Settings → Assistants.")
    }
}

struct SettingsView: View {
    @AppStorage("settings-tab") private var tab = "assistants"

    var body: some View {
        TabView(selection: $tab) {
            AssistantsSettings()
                .tabItem { Label("Assistants", systemImage: "person.2") }
                .tag("assistants")
            VoiceSettingsPane()
                .tabItem { Label("Voice", systemImage: "waveform") }
                .tag("voice")
        }
        .frame(width: 620, height: 560)
    }
}

struct AssistantsSettings: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var setup: Setup
    static let guide = URL(string: "https://github.com/prashankkadam/openbanter/blob/main/docs/adding-an-agent.md")!

    var body: some View {
        Form {
            Section {
                row(.openCode)
            }
            Section {
                row(.claudeCode)
                if setup.found[.claudeCode] != nil {
                    Toggle("Use Claude Code for Claude models", isOn: $state.useClaudeCode)
                    Text("This runs the ordinary Claude Code program on this Mac under the login it already has. Anthropic's terms say plan logins are for your own individual use of Claude Code. Whether your use fits those terms is your responsibility. If you are unsure, leave this off and use Claude models through OpenCode with an API key.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if state.useClaudeCode {
                        Picker("When the plan's limit is reached", selection: $state.fallbackMode) {
                            Text("Ask me first").tag("ask")
                            Text("Switch to the API key and tell me").tag("auto")
                            Text("Stop, never use the API key").tag("never")
                        }
                    }
                }
            }
            Section {
                Toggle("Let the assistant operate the debugger and browser", isOn: $state.assistantControl)
                Text("The assistant can then set breakpoints, run and step through your code, read the paused values, and open, look at and click through pages in the Browser tab, so you can ask for these by voice and watch them happen. It does this by running a small command on this Mac; nothing outside this Mac can reach it.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Section("Not supported yet") {
                row(.codex)
                row(.gemini)
            }
            if !setup.installLog.isEmpty {
                Section(setup.installing.map { "Installing \($0)…" } ?? "Last install") {
                    ScrollView {
                        Text(setup.installLog)
                            .font(.system(size: 11, design: .monospaced))
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .textSelection(.enabled)
                    }
                    .frame(height: 110)
                    .defaultScrollAnchor(.bottom)
                }
            }
            Section {
                HStack {
                    Text("Added or removed something outside the app?").foregroundStyle(.secondary)
                    Spacer()
                    Button("Check Again") { Task { await setup.refresh() } }
                }
            }
        }
        .formStyle(.grouped)
        .task { await setup.refresh() }
    }

    @ViewBuilder
    private func row(_ assistant: Assistant) -> some View {
        let path = setup.found[assistant]
        HStack(alignment: .firstTextBaseline) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(assistant.name).fontWeight(.medium)
                    if !setup.checked {
                        ProgressView().controlSize(.mini)
                    } else if path != nil {
                        Label("On this Mac", systemImage: "checkmark.circle.fill")
                            .labelStyle(.titleAndIcon).font(.caption).foregroundStyle(.green)
                    } else {
                        Text("Not installed").font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(assistant.summary).font(.caption).foregroundStyle(.secondary)
                if let path { Text(path).font(.caption2).foregroundStyle(.tertiary).lineLimit(1).truncationMode(.middle) }
                if path == nil, let command = assistant.installCommand {
                    Text("Install runs: \(command)").font(.caption2).foregroundStyle(.tertiary).textSelection(.enabled)
                }
            }
            Spacer()
            if !assistant.supported {
                Link("How to add it", destination: AssistantsSettings.guide)
            } else if setup.checked, path == nil {
                if setup.installing == assistant.name {
                    ProgressView().controlSize(.small)
                } else {
                    Button("Install") {
                        Task {
                            if assistant == .openCode { await state.installOpenCode() } else { _ = await setup.install(assistant) }
                        }
                    }
                    .disabled(setup.installing != nil)
                }
            }
        }
        if path == nil, setup.installing == nil, let problem = setup.installProblem, problem.hasPrefix(assistant.name) {
            Text(problem).font(.caption).foregroundStyle(.red)
        }
    }
}

struct VoiceSettingsPane: View {
    @EnvironmentObject var state: AppState
    @EnvironmentObject var setup: Setup
    @State private var pause = VoiceSettings.load().pauseSeconds
    @State private var autoDetect = VoiceSettings.autoDetect
    @State private var talkOver = TalkOver.enabled
    @State private var tidyWords = VoiceSettings.tidyWords
    static let guide = URL(string: "https://github.com/prashankkadam/openbanter/blob/main/docs/voice.md")!

    var body: some View {
        Form {
            Section("Hearing you") {
                status("Speech-to-text program", ready: Transcriber.program != nil,
                       detail: Transcriber.program != nil ? "Built in." : "Missing from this copy of the app.")
                HStack {
                    statusText("Speech model", ready: setup.speechModelReady,
                               detail: setup.speechModelReady ? "Ready." : (setup.speechModelProblem ?? "570 MB, downloaded once. It is also fetched the first time you start a spoken conversation."))
                    Spacer()
                    if let progress = setup.speechModelProgress {
                        ProgressView(value: progress).frame(width: 110)
                        Button("Cancel") { setup.cancelSpeechModel() }
                    } else if !setup.speechModelReady {
                        Button("Download") { Task { _ = await setup.downloadSpeechModel() } }
                    }
                }
            }
            Section("Voice helper") {
                HStack {
                    statusText("Helper model", ready: setup.helperReady,
                               detail: setup.helperStatus ?? (setup.helperReady
                                   ? "Ready. It can tell when you have finished talking and, if you turn it on below, tidy what you say."
                                   : "Optional, about 2 GB. Installs Ollama and a small model that runs on this Mac. It can tell when you have finished talking and, if you want, tidy what you say."))
                    Spacer()
                    if let progress = setup.helperProgress {
                        if progress > 0 { ProgressView(value: progress).frame(width: 110) } else { ProgressView().controlSize(.small) }
                    } else if !setup.helperReady {
                        Button("Install (2 GB)") { Task { await setup.installHelper() } }
                    }
                }
                Toggle("Tidy up what I say", isOn: $tidyWords)
                    .disabled(!setup.helperReady)
                Text("Off: your words go to the assistant exactly as heard. On: the helper first drops filler words and fixes mishearings of technical terms, which can also change your wording and tone.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Speaking") {
                status(setup.naturalVoice ? "Natural voice" : "This Mac's voice", ready: true,
                       detail: setup.naturalVoice
                           ? "A voice service is running on this Mac and is used for replies."
                           : "Works with nothing installed. For a nicer sound, download a Premium voice in System Settings → Accessibility → Spoken Content, or run a natural voice service.")
                if !setup.naturalVoice { Link("How to set up the natural voice", destination: VoiceSettingsPane.guide) }
            }
            Section("Turn taking") {
                HStack {
                    Text("Send after a pause of")
                    Slider(value: $pause, in: 1...8, step: 0.5)
                    Text(String(format: "%.1f s", pause)).monospacedDigit().frame(width: 44, alignment: .trailing)
                }
                Text("Shorter feels snappier but can cut you off while you think.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Send as soon as I sound finished", isOn: $autoDetect)
                Text(setup.helperReady
                     ? "After a short pause the voice helper judges whether you finished your thought. If you did, your message goes right away. If you stopped mid-sentence, the app keeps listening for the full pause above."
                     : "Needs the voice helper above. Until it is installed, the app waits for the full pause.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Let me interrupt the reply by talking", isOn: $talkOver)
                Text("While a reply is being read out, start talking and it stops and listens to you. Works best with headphones: through loudspeakers the microphone also hears the reply, so you may need to speak up, and a loud reply could cut itself off.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .task { await setup.refresh() }
        .onChange(of: talkOver) { _, value in TalkOver.enabled = value }
        .onChange(of: tidyWords) { _, value in VoiceSettings.tidyWords = value }
        .onChange(of: autoDetect) { _, value in
            VoiceSettings.autoDetect = value
            state.voiceSettingsChanged()
        }
        .onChange(of: pause) { _, value in
            VoiceSettings.chosenPause = value
            state.voiceSettingsChanged()
        }
    }

    private func status(_ title: String, ready: Bool, detail: String) -> some View {
        HStack { statusText(title, ready: ready, detail: detail); Spacer() }
    }

    private func statusText(_ title: String, ready: Bool, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Label(title, systemImage: ready ? "checkmark.circle.fill" : "circle.dashed")
                .labelStyle(.titleAndIcon)
                .foregroundStyle(ready ? .primary : .primary)
                .symbolRenderingMode(.multicolor)
            Text(detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }
}
