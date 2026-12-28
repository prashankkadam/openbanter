# Architecture

OpenBanter is a SwiftUI app for macOS 14 and later, built with Swift Package Manager. It has no third-party packages. Everything it leans on is either part of macOS or a separate program on your Mac.

## The idea

The app is a window and a voice. It owns three things:

- the **voice loop** (listen, transcribe, optionally tidy, send, speak, listen);
- the **code panel** (files, rendered views, changes, run, debug);
- the **list** that brings sessions from different agents together.

It does not own models, keys, tools or permission rules. Those stay in the agents.

```mermaid
flowchart TB
    subgraph App[OpenBanter]
        State[AppState<br>conversations · voice · routing]
        Views[Views]
        Bench[Workbench<br>files · run · debug]
        Views --- State
        State --- Bench
    end
    State -->|web requests + live events| OC[OpenCode service]
    State -->|one running copy per conversation| CC[claude program]
    State -->|runs, carried inside the app| W[whisper-cli]
    State -->|web request| L[local model server]
    State -->|web request| K[voice server]
    Bench -->|runs your script under| H[debug helper<br>Python standard library]
    Bench -->|watches| FS[(your project folder)]
    Bench -->|runs| Git[git]
```

## File by file

**The app and its state**

| File | Role |
|---|---|
| `App.swift` | Entry point, the window, menu commands. Also routes `--selftest`. |
| `AppState.swift` | The centre. Holds the list, the selected conversation, the voice state machine, permission prompts, and the routing between agents. |
| `Handover.swift` | Carrying a conversation to another model: measuring, condensing, reading both kinds of session, and what each session has been told. |
| `HandoverApp.swift` | The question, the hand-off itself and the strip linking two sessions. |
| `Attachments.swift` | Pictures and files added to a message: reading them from the clipboard, saving pasted pictures. |
| `Models.swift` | Plain data: a session, a model, a permission request, one item in a conversation. |
| `Views.swift` | The list, the conversation, the message box, the voice bar, the permission dialog. |

**Agents**

| File | Role |
|---|---|
| `OpenCodeClient.swift` | Finds and starts the OpenCode service, then speaks its local web interface: sessions, messages, models, permissions, and the live event stream. |
| `ClaudeCode.swift` | Runs the `claude` program for one message and translates its output into events. Also the small store for these conversations. |
| `ClaudeHistory.swift` | Reads sessions Claude Code keeps on disk, without changing them. |

**Voice**

| File | Role |
|---|---|
| `Recorder.swift` | The microphone, and the decision about when you started and stopped speaking. |
| `Speech.swift` | Speech to text, the optional helper (tidying words, judging whether you have finished talking), and the voice. |
| `VoiceSettings.swift` | Settings: defaults, OpenCode's config file, the pause length chosen in the app, and the "send as soon as I sound finished" option. |
| `Setup.swift` | What is on this Mac and how to get what is missing: finds assistants, runs their installers, downloads and verifies the speech model, installs the voice helper. |
| `SettingsView.swift` | The Settings window (Assistants, Voice) and the banners above the message box. |

**Code panel**

| File | Role |
|---|---|
| `Workbench.swift` | The file tree, opening files, watching the folder for changes, the change list. |
| `Runner.swift` | Run and debug: choosing the Python, starting the program, breakpoints, stepping, building the "fix it" message. |
| `DebugHelper.swift` | The Python helper, carried inside the app as text and written to a temporary folder when needed. |
| `CodeView.swift` | The code view: line numbers, breakpoint dots, the paused-line marker, syntax colours. |
| `Render.swift` | Markdown, notebooks and tables turned into web pages, in plain Swift. |
| `Browser.swift` | The Browser tab: one web view the person and the assistant share, with the page's console captured. |
| `Control.swift` | Lets an assistant operate the debugger and browser. A listener on this Mac only, the `ob` command that talks to it, every command it understands, and the quick spoken commands. |
| `PreviewViews.swift` | The web, PDF and Quick Look views. |
| `WorkbenchView.swift` | The panel's layout, the bar above a file, the output and debugger panel. |

**Support**

| File | Role |
|---|---|
| `Tools.swift` | Finds command-line programs (an app opened from Finder does not get your terminal's PATH) and runs them. |
| `Log.swift` | Writes `~/Library/Logs/OpenBanter.log`. |
| `SelfTest.swift` | `--selftest`: checks every outside piece and exercises the code panel, debugger and agent routes without a window. |

## A few decisions worth knowing

**The voice state machine.** Voice is always in exactly one of: off, listening, hearing, transcribing, thinking, speaking. Each step hands over to the next, and anything unexpected goes back to listening instead of getting stuck.

**Deciding when you have stopped talking.** The recorder measures the room's background level, then needs several loud moments in a row to count as speech starting, and more than one to reset the silence timer. That is what stops a cough or a key press from sending half a sentence, or from keeping the microphone open forever.

**The debugger is a helper, not a library.** It uses Python's own `bdb`, so there is nothing to install into your environment. The app sends it commands on its standard input and reads events from a named pipe, leaving your program's output alone. Your script's own standard input is replaced with an empty one, so it cannot swallow debugger commands.

**Project per file.** The Python, the working folder and the environment request all come from the git repository the open file belongs to, not from the folder the conversation was opened on. People often open a conversation on a folder holding many projects.

**Rendering without dependencies.** The Markdown, notebook and table renderers are a few hundred lines of Swift. They are not complete implementations of those formats, and that is on purpose: no downloads, nothing to update, nothing running that you did not build.

**Nothing to install for voice.** The speech-to-text program is built from source by `scripts/build-whisper.sh` as one self-contained file and placed inside the app. Its model is downloaded on first use and checked against a pinned fingerprint. The voice falls back to the Mac's own.

**One command instead of a plug-in per assistant.** To let an assistant drive the debugger and browser, the app does not register tools with each assistant. It writes one small shell command, `ob`, and tells the assistant about it. Anything that can run a shell command can use it, including an assistant added later. The command reaches the app through a listener bound to this Mac only, with a pass that changes at every start and is stored readable by the user alone.

**Secrets.** OpenCode's model list includes provider settings. The app reads names and ids from it and discards the rest. The one time a key is used (the optional Claude Code fallback) it is fetched at that moment, passed to the child program through its environment, and dropped.

## Testing

There are no unit tests in the usual sense. `--selftest` plays that role, and it tests the real thing: it connects to the real OpenCode service, runs the real speech pieces, builds a throwaway project and runs the real debugger against it, and uses stand-in programs only where the real one cannot be triggered on demand (a usage limit, for example).

```bash
./scripts/build-app.sh
build/OpenBanter.app/Contents/MacOS/OpenBanter --selftest
```

What it cannot test is the window itself: layout, buttons, keyboard shortcuts. Those are checked by using the app.

**Carrying a conversation over never trusts a model with a length.** `Handover.swift` measures text by its kind (words, digits, other alphabets), because characters per token range from about 1.5 to 5.5. The rule was checked against the real counts of four models: for three OpenCode models it was 3 to 24% high, and Claude's newer models count up to 1.43 times as much as the rule does, hence `margin`. Condensing is done in pieces of about 1,500 tokens of output, each measured when it comes back; the request is repeated after the piece, since some models return nothing for a long piece without it. What each session has been told is kept as the exact messages (`HandoverBook`), not as a date, so chains, branches and deleted sessions work out. The text goes to OpenCode as a synthetic message and to Claude Code as a separate block before your next message. `--handover-live` and `--handover-long-live` check it with real models.

**One copy of Claude Code per conversation.** The app keeps a single `claude` program running for each Claude Code conversation and writes every message to it. A message sent while it is working is taken into the work in progress; Stop ends the reply and leaves the program ready. The program is ended before another is started (a different model or folder needs a fresh start), when the conversation is deleted, when the app quits, and after half an hour idle. At launch, and before any start, copies left over from an earlier run are ended. Events from anything but the conversation's current copy are ignored. Starting one program per message, as early versions did, let several copies of the same conversation work at once.
