# OpenCode Talk

A Mac window for OpenCode with hands-free voice conversation.

It has no configuration of its own. It talks to the OpenCode background service
that already runs on this Mac, so models, keys, conversations and permissions
are the same ones the terminal uses.

## Use

```bash
./scripts/build-app.sh
open "build/OpenCode Talk.app"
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
.build/release/OpenCodeTalk --selftest
```

Checks each piece without opening a window, using the microphone or playing sound.

## Not in this first version

- Editing files in the app, a step-through debugger (breakpoints, variables), tool output details, attachments
- Interrupting the spoken answer by talking over it
- Settings screen, menu bar icon, global hotkey, installer
