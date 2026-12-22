import SwiftUI

@main
enum Entry {
    @MainActor
    static func main() async {
        if CommandLine.arguments.contains("--selftest") {
            await SelfTest.run()
            exit(0)
        }
        OpenCodeTalkApp.main()
    }
}

struct OpenCodeTalkApp: App {
    @StateObject private var state = AppState()

    var body: some Scene {
        WindowGroup("OpenCode Talk") {
            ContentView()
                .environmentObject(state)
                .frame(minWidth: 760, minHeight: 480)
        }
        .defaultSize(width: 1440, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New Conversation") {
                    Task { await state.newConversation(askForFolder: false) }
                }
                .keyboardShortcut("n", modifiers: .command)
                Button("New Conversation in Folder…") {
                    Task { await state.newConversation(askForFolder: true) }
                }
                .keyboardShortcut("n", modifiers: [.command, .shift])
            }
        }
    }
}
