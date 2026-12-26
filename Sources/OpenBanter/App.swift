import SwiftUI

@main
enum Entry {
    @MainActor
    static func main() async {
        if CommandLine.arguments.contains("--selftest") {
            await SelfTest.run()
            exit(0)
        }
        OpenBanterApp.main()
    }
}

struct OpenBanterApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("OpenBanter") {
            ContentView()
                .environmentObject(state)
                .environmentObject(state.setup)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Conversation…") {
                    Task { await state.newConversation() }
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("Claude") {
                Toggle("Use Claude Code for Anthropic Models", isOn: $state.useClaudeCode)
                Divider()
                Picker("When the Subscription Limit Is Reached", selection: $state.fallbackMode) {
                    Text("Ask Me First").tag("ask")
                    Text("Switch to the API Key and Tell Me").tag("auto")
                    Text("Stop, Never Use the API Key").tag("never")
                }
            }
            CommandMenu("Voice") {
                Button(state.voice == .off ? "Start Spoken Conversation" : "End Spoken Conversation") {
                    state.toggleVoice()
                }
                .keyboardShortcut("r", modifiers: .command)
                .disabled(state.selectedID == nil)
                Divider()
                OpenSettingsButton(title: "Improve Voice…", tab: "voice")
            }
        }
        Settings {
            SettingsView()
                .environmentObject(state)
                .environmentObject(state.setup)
        }
    }
}
