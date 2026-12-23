# Getting started

This takes you from nothing to a spoken conversation with your coding agent.

## 1. What you need first

- An Apple silicon Mac running macOS 14 or later.
- The Xcode command line tools: `xcode-select --install`
- `cmake`, used once to build the speech-to-text program that goes inside the app: `brew install cmake`

## 2. Build and open

```bash
git clone https://github.com/prashankkadam/openbanter.git
cd openbanter
./scripts/build-app.sh
open build/OpenBanter.app
```

The first build takes a few minutes because it also builds the speech-to-text program. Later builds are quick.

The build script signs the app with an Apple Development certificate if you have one, so macOS remembers the microphone permission between rebuilds. Without one, everything still works; macOS may ask for the microphone again after each rebuild.

## 3. OpenCode

OpenBanter talks to models through [OpenCode](https://opencode.ai). If it is not on your Mac, a banner offers to install it, using OpenCode's own installer. You can also install it yourself first.

OpenCode needs at least one model set up. Do that in OpenCode itself (`opencode auth login` in a terminal); OpenBanter then shows the same models.

## 4. Your first conversation

Press **⌘N**. The app asks which folder the conversation should work in, and opens that folder's files beside it. Pick a project folder, not your whole home folder: the assistant looks through whatever you choose. Type a message.

## 5. Talk

Press the round waveform button in the message box (or **⌘R**). macOS asks for microphone permission the first time.

- The first time, the app fetches its speech model: 570 MB, once, with a progress bar.
- Pause for a moment and your message sends itself.
- The reply is read aloud in your Mac's own voice, then it listens again.
- Say "stop listening", or press the red **End** button, to finish.

## 6. Optional extras

All of these are in **Settings** (⌘,).

| Extra | What it adds | Where |
|---|---|---|
| Voice helper | A small model on your Mac (about 2 GB) that removes "um", and fixes misheard technical words. Installs [Ollama](https://ollama.com) if needed. | Settings → Voice |
| A nicer voice | Download a Premium voice in System Settings → Accessibility → Spoken Content, or run a natural voice service. See [Voice](voice.md#the-voice). | Settings → Voice |
| Claude Code | Use the Claude Code program for Claude models, and see its sessions in the list. Off by default; read the note first. | Settings → Assistants |
| Pause length | How long a silence ends your turn. | Settings → Voice |
| Send as soon as I sound finished | Sends without waiting out the pause when you have clearly finished. Off by default; needs the voice helper. | Settings → Voice |

## 7. Check everything

```bash
build/OpenBanter.app/Contents/MacOS/OpenBanter --selftest
```

It checks each piece in turn and prints `ok` or `FAIL` for each, without opening a window, using the microphone or playing any sound. It creates and deletes one empty conversation in a temporary folder along the way.

Next: [how voice works](voice.md), [the code panel](code-panel.md), [run and debug](run-and-debug.md).
