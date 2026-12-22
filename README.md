<p align="center"><img src="assets/AppIcon.svg" width="128" alt="OpenBanter icon"></p>

# OpenBanter

A Mac app for talking to your coding agent out loud, with your code beside the conversation.

OpenBanter is a native window on top of [OpenCode](https://opencode.ai). You speak, it sends what you said, the reply is read back, and it listens again. Next to the conversation is a code panel where you can read files, see what changed, and run or debug Python with breakpoints.

It keeps no configuration of its own. Models, keys, tools, permissions and conversations all come from the OpenCode service already running on your Mac, so they are the same ones you see in the terminal. Speech-to-text, text cleanup and the voice all run locally.

> **Status:** a personal project, built and used on one Mac (Apple silicon, macOS 14+, OpenCode 2.0). Expect rough edges. There is no installer yet; you build it from source.

## What it does

**Conversation**
- Hands-free voice: press the waveform button (or ⌘R) and just talk. After a pause the message sends itself, the answer is spoken, and it listens again. Say "stop listening" to end.
- Typed chat works too, in the same conversation.
- Model and effort menus, permission prompts, and every OpenCode conversation listed on the left. Right-click a conversation to rename it.

**Code panel (⌘E)**
- **Files:** a file tree (hidden files included) that updates as files change on disk, with find-by-name.
- **Rendered views:** Markdown, Jupyter notebooks (code, output, charts, tables, errors), CSV tables, web pages, PDFs, pictures and Office files, with a Rendered / Source switch.
- **Changes:** everything not yet committed, with a coloured diff.
- **Run and Debug for Python:** click a line number for a breakpoint, then step with F5 (next line), F6 (into), F7 (out), F8 (run on), Shift-F5 (stop). Variables with array shapes, the call chain, and a box to try expressions. A crash stops on the failing line with the variables still readable.
- **Per-project environments:** the Python used is the `.venv` of the git repository the open file belongs to, even when the conversation was opened on a folder holding many projects. One menu item asks the agent to create that environment and install the dependencies.
- **Ask the assistant to fix it:** sends the output, the error locations and the paused variables to the conversation.

## What you need

| Piece | Used for | How to get it |
|---|---|---|
| macOS 14 or later, Xcode command line tools | building the app | `xcode-select --install` |
| [OpenCode](https://opencode.ai) 2.x | conversations, models, tools | its background service is started for you if needed |
| `whisper-cli` and a model file | speech to text | `brew install whisper-cpp`, then put `ggml-large-v3-turbo-q5_0.bin` in `~/.local/share/whisper-cpp/` |
| [Ollama](https://ollama.com) with `llama3.2` | tidying what you said, shortening long replies for speech | `brew install ollama && ollama pull llama3.2` |
| A [Kokoro](https://github.com/remsky/Kokoro-FastAPI) speech server on port 8880 | the voice | any OpenAI-compatible Kokoro server |

Without the last three the app still works as a typed chat with the code panel; only voice needs them.

## Build and run

```bash
git clone https://github.com/prashankkadam/openbanter.git
cd openbanter
./scripts/build-app.sh
open build/OpenBanter.app
```

The script signs the app with an Apple Development certificate if you have one, so macOS remembers the microphone permission between rebuilds. Without one it still works; macOS may ask again after each rebuild.

Check your setup without opening a window, using the microphone or playing sound:

```bash
.build/release/OpenBanter --selftest
```

## Settings

Voice settings are read from the `opencode-voice` plugin entry in `~/.config/opencode/cli.json` if you have one, so the app and the terminal plugin behave the same:

| Option | Meaning | Default |
|---|---|---|
| `endpoint`, `model` | the local model used for cleanup | Ollama, `llama3.2` |
| `loopPauseSeconds` | how long a pause ends your turn | 1.5 |
| `sttLanguage` | language you speak | `en` |
| `ttsAutoPrompt` | file with instructions for shortening spoken replies | built in |

A project can name its Python in `.openbanter.json` at its top folder (`{"python": ".venv/bin/python"}`). Otherwise `.venv`, `venv` or `env` in the project is used, then the Python your terminal uses.

## Optional: Claude Code for Anthropic models

OpenBanter can run conversations that use Anthropic models through the [Claude Code](https://claude.com/claude-code) program installed on your Mac instead of through OpenCode. It runs the ordinary, unmodified `claude` program under whatever login that program already has.

**This is off by default.** Turn it on in the **Claude** menu only after reading this:

- Anthropic's terms say subscription logins are for ordinary individual use of Claude Code, and that products built for others should use API keys. Whether your use fits those terms is your responsibility. If in doubt, leave it off and use an API key through OpenCode.
- When it is on: Anthropic models go through Claude Code and every other model goes through OpenCode. A conversation belongs to one of the two; switching across starts a new conversation in the same folder.
- If Claude Code reports that a usage limit is reached, the same conversation can continue on the Anthropic API key from your OpenCode setup. A label in the top bar turns orange ("API key (paid)") and each paid reply shows its approximate cost. The Claude menu can change this to "ask me first" or "never".
- Claude Code sessions you started elsewhere, for example in a terminal, are listed next to the OpenCode ones, tagged **Claude Code** or **OpenCode**. Click to read, send a message to continue. Use a session in one place at a time.
- These conversations use Claude Code's own tools, permissions and instruction files. The app keeps its copy of them in `~/Library/Application Support/OpenBanter/claude`.

## Limits

- The debugger is Python only, follows the main thread only, and does not follow programs your script starts.
- Notebooks are view-only; cells cannot be run.
- Math in Markdown and notebooks shows as plain text.
- No file editing in the app, no talking over the spoken reply to interrupt it, no settings screen, no installer.

## How it is put together

Swift and SwiftUI, built with Swift Package Manager, no third-party packages.

| File | What it holds |
|---|---|
| `AppState.swift` | conversations, voice loop, routing |
| `OpenCodeClient.swift` | the OpenCode service's web interface |
| `Recorder.swift`, `Speech.swift` | microphone, pause detection, speech to text, the voice |
| `Workbench.swift`, `Runner.swift`, `DebugHelper.swift` | file tree, run and debug (a small standard-library Python helper) |
| `Render.swift`, `PreviewViews.swift`, `CodeView.swift` | Markdown, notebook and table rendering, PDF and web views, the code view |
| `ClaudeCode.swift`, `ClaudeHistory.swift` | the optional Claude Code route |

## Not affiliated

OpenBanter is an independent project. It is not affiliated with or endorsed by OpenCode or Anthropic.

## Licence

MIT. See [LICENSE](LICENSE).
