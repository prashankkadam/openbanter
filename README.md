# OpenBanter

A Mac window for OpenCode with hands-free voice conversation.

It has no configuration of its own. It talks to the OpenCode background service
that already runs on this Mac, so models, keys, conversations and permissions
are the same ones the terminal uses.

## Use

```bash
./scripts/build-app.sh
open "build/OpenBanter.app"
```

- Pick a conversation on the left, or press ⌘N for a new one.
- Press ⌘R and just talk. After a pause the message sends by itself, the
  answer is read out, then it listens again.
- "Skip" (esc) cuts the spoken answer short.
- Say "stop listening", or press ⌘R again, to end.

## Code panel (⌘E)

- **Files:** browse the conversation's project folder, find a file by name, read
  it with line numbers and coloring.
- **Changes:** every file not yet committed, with a red/green view of what changed.
  Refreshes after each reply.
- **Run:** run a command in the project folder (python, pytest, a script). Output
  streams in live. Lines in your code that the errors point to appear as "Jump to"
  buttons, and "Ask OpenCode to fix it" sends the command, exit code and output
  to the conversation.

## What it needs (all local)

| Piece | Used for |
|---|---|
| `opencode` background service | conversations, models, permissions |
| `whisper-cli` + model in `~/.local/share/whisper-cpp/` | turning speech into text |
| Ollama on port 11434 | tidying what was said, shortening long answers |
| Kokoro on port 8880 | the voice |

Voice settings (pause length, cleanup model, speaking prompt) are read from the
`opencode-voice` plugin entry in `~/.config/opencode/cli.json`.

## Check the setup

```bash
.build/release/OpenBanter --selftest
```

Checks each piece without opening a window, using the microphone or playing sound.

## Not in this first version

- Editing files in the app, a step-through debugger (breakpoints, variables), tool output details, attachments
- Interrupting the spoken answer by talking over it
- Settings screen, menu bar icon, global hotkey, installer

## Code panel

- **Files**: read code with colors and line numbers. Markdown, Jupyter notebooks, CSV tables, web pages, PDFs, pictures and Office files are shown rendered, with a Rendered / Source switch where it applies.
- **Run and Debug**: open a Python file and press Run or Debug (F5). Click a line number to add a breakpoint. While paused: next line (F5), go into a function (F6), come out of it (F7), run on (F8), stop (Shift-F5), plus variables, the chain of calls, and a box to try expressions.
- **Python**: the app uses the Python named in `.openbanter.json` (`{"python": ".venv/bin/python"}`), else `.venv`, `venv` or `env` in the project, else the terminal's Python. The Python menu can ask the assistant to build the environment.
- **Changes**: what is not yet committed, with the differences.

Debugger limits: Python only, the main thread only, and not programs the script starts itself.

## Anthropic models go through Claude Code

- Picking an Anthropic model runs that conversation through the `claude` program on this Mac, under the Claude subscription you are signed in to. Every other model goes to OpenCode.
- A conversation belongs to one of the two. Switching across that line starts a new conversation in the same folder.
- When the subscription's usage limit is reached, the same conversation continues on the Anthropic API key from OpenCode's setup, and a label in the top bar turns orange: "Claude Code · API key (paid)". It goes back to the subscription when the limit resets.
- The **Claude** menu turns the whole route off, or changes the limit behaviour to "ask me first" or "never use the API key".
- Claude Code conversations use Claude Code's own tools, permissions and instruction files, and are stored by the app in `~/Library/Application Support/OpenBanter/claude`.
- `--selftest --claude-live` also sends two real one-line messages (one on the subscription, one on the key).
- Claude Code sessions started elsewhere (for example in a terminal) are listed alongside the OpenCode ones, each row tagged **Claude Code** or **OpenCode**. Click one to read it; send a message to continue it here. Sessions whose folder no longer exists are left out. Use a session in one place at a time.
