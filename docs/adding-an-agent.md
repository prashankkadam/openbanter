# Add your own agent

OpenBanter treats a coding agent as something that can do three things:

1. **Take a message and answer it**, telling the app what is happening along the way.
2. **Remember a conversation**, so the next message continues it.
3. Optionally, **list the conversations it already has**, so sessions started elsewhere show up.

Anything that can do the first two can be added: Codex, Gemini CLI, Aider, a local model behind your own script, an agent at your company. Voice, the code panel, run and debug need nothing from the agent; they work with any of them. An agent that can run shell commands can also operate the debugger and browser through the `ob` command: pass it `AppState.controlNote` as extra instructions, the way the two built-in connections do.

This page gives the directions. It uses the Claude Code connection as the worked example, because it is the one that drives a command-line program. **OpenBanter does not ship connections for these other agents**, and does not need to: the point is that you can add the one you use.

## What exists today, honestly

Two agents are wired in:

- **OpenCode**, through its local web interface (`OpenCodeClient.swift`).
- **Claude Code**, by keeping one copy of its command-line program running per conversation and sending every message to that copy (`ClaudeCode.swift`, `ClaudeHistory.swift`).

The hooks that connect an agent to the rest of the app live in `AppState.swift`. They are currently written for these two specifically. Adding a third means following the same pattern, and ideally turning the pattern into a small shared interface while you are there. A suggested shape for that interface is below. A pull request that does this is very welcome.

## The four pieces

### 1. A turn: one message in, a stream of events out

Look at `ClaudeTurn` in `ClaudeCode.swift`. It starts the agent's program for one message and reports back with these events:

| Event | Meaning | What the app does with it |
|---|---|---|
| `writing(text)` | A few more characters of the reply | Shows the reply as it is written |
| `said(text)` | A finished piece of the reply | Adds it to the conversation; this is what gets spoken |
| `usedTool(name, detail)` | The agent ran a command, read a file, and so on | Adds a small note |
| `needsPermission(...)` | The agent wants to do something that needs a yes | Shows the permission dialog, and says so aloud in voice mode |
| `billing(usingKey)` | Who is paying for this reply | Sets the label in the top bar |
| `finished(outcome)` | Done, failed, interrupted, or stopped by a limit | Ends the turn, refreshes the code panel, speaks the reply |

Your agent needs the same: a way to start one message, a way to stop it, and these events. If the agent cannot stream, send one `said` at the end. If it never asks permission, never send `needsPermission`.

Two details worth copying from `ClaudeTurn`:

- **A clean environment.** It removes inherited variables that could change who pays, then adds back only what it means to.
- **One running copy per conversation, never two.** If your agent is a program you start, a message sent while it is still working must go to the copy already running, not start another. Two copies of one conversation both do the work, both get paid for, and edit the same files. Keep the program running between messages if it can take more than one, or hold the new message until the running one has finished.
- **Messages from helper agents are ignored**, so only the reply meant for the person is shown and spoken.

### 2. A place to keep conversations

`ClaudeConversation` and `ClaudeStore` (also in `ClaudeCode.swift`) keep each conversation's id, title, folder, model and the lines shown on screen, as one small file per conversation. The id is the agent's own session id, which is what makes "continue this conversation" work.

You can reuse this as it is. Add a field naming the agent, so conversations from different agents do not mix.

### 3. Optional: reading sessions started elsewhere

`ClaudeHistory.swift` finds the sessions Claude Code keeps on disk and turns them into the same simple lines: what was said, the replies, and tools used. It reads only the two ends of each file to list them quickly, and the whole file only when one is opened.

If your agent keeps sessions somewhere readable, write the equivalent. If it does not, skip this piece; sessions started in OpenBanter still work.

### 4. Wiring it in

These are the places in `AppState.swift` that decide which agent handles what. Search for `claude` to find them.

| Where | What to add |
|---|---|
| `routesToClaude(_:)` | The rule for when your agent handles a model. For Claude Code it is "the provider is Anthropic and the option is on". |
| `newConversation` | Create one of your conversations when the starting model belongs to your agent. |
| `send` | Hand the message to your turn runner when the conversation is yours. |
| `interrupt` | Stop your running turn. |
| `switchModel` | Change the model inside your agent, or start a new conversation when the choice crosses to another agent. |
| `answerPermission` | Pass the person's answer back to your running turn. |
| `reloadMessages`, `replyFinished` | Read the lines to show, and to speak, from your store. |
| `rebuildSessions` | Add your conversations to the one list. |

And two small things for display: `SessionInfo` in `Models.swift` carries the flag that tells the list which tag to draw, and `SidebarView` in `Views.swift` draws the tag. With a third agent, the yes/no flag should become a name.

## A suggested shared interface

If you are adding a third agent, this is the refactor that would make the fourth one easy. It is a suggestion, not code that exists yet.

```swift
protocol AgentBackend {
    /// Shown as the tag in the list and the label in the top bar.
    var name: String { get }

    /// Whether this agent should handle a conversation on the given model.
    func handles(_ model: ModelInfo) -> Bool

    /// Start one message. Events arrive on the main thread until `.finished`.
    func send(_ request: TurnRequest, onEvent: @escaping @MainActor (TurnEvent) -> Void) -> RunningTurn

    /// Sessions started outside the app, if the agent keeps any. Empty is fine.
    func sessionsStartedElsewhere() async -> [OutsideSession]

    /// The lines of one such session, for reading before it is continued.
    func load(_ session: OutsideSession) async -> [ConversationLine]
}

protocol RunningTurn {
    func answerPermission(requestID: String, allow: Bool)
    func stop()
}
```

`TurnEvent` is `ClaudeTurn.Event` under a neutral name. With this in place, `AppState` would keep a list of backends and ask each one, instead of having a branch per agent.

## Recipe: a command-line agent (Gemini CLI, Codex, Aider, your own)

Nothing in this section ships with the app or has been tested. It is the path to follow, and it is the same for any agent that has a command-line program.

Most of these programs can do what Claude Code's does: take one message without opening their own screen, print progress as structured lines, and resume an earlier session. If yours can, the work is mostly translation.

1. **Find three things in your agent's documentation:** how to send one message non-interactively, how to get structured output (usually one JSON object per line), and how to continue an earlier session. Options differ between agents and change between versions, so check the current documentation and do not rely on memory.
2. **Copy `ClaudeCode.swift`** to a new file named for your agent. Replace the command and its options.
3. **Rewrite the translation** in `handle(_:onEvent:)` for your agent's output: its text pieces become `said`, its command and file actions become `usedTool`, its last line becomes `finished`.
4. **Choose the routing rule.** For example "the provider is Google and my option is on", or simply "the person picked this agent for the conversation".
5. **Decide how approvals work.** If the program cannot ask a question while running this way, pick its approval setting up front and say so in the interface.
6. **Optional:** find where the agent keeps its sessions and write a reader, so sessions started in a terminal are listed.
7. **Add checks** to `SelfTest.swift`, using a small pretend program that prints the same kind of lines. The Claude Code checks do this to test the usage-limit path without hitting a real limit.

Keep it off by default, with a plain note about whose account pays.

| If your agent... | Then |
|---|---|
| has no structured output | Read its plain text and send it as one `said` at the end |
| cannot resume a session | Send the earlier lines of the conversation along with each new message |
| is a local web service, not a program | Follow `OpenCodeClient.swift` instead of `ClaudeCode.swift` |
| is only a model, not an agent | You do not need any of this. Add the model to OpenCode and it appears in the model menu |

## Checklist for a pull request

- [ ] One message can be sent and the reply appears and is spoken.
- [ ] A second message continues the same conversation.
- [ ] Stopping mid-reply works.
- [ ] The conversation shows the right tag in the list and the right label in the top bar.
- [ ] Failure is shown as a note in the conversation, not silently.
- [ ] `--selftest` covers it without needing a real account, using a stand-in program.
- [ ] The option is off by default and documented in `docs/agents.md`.
