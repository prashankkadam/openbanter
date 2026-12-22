# Getting started

This takes you from nothing to a spoken conversation with your coding agent. The chat, code panel and debugger need only the first two steps. Voice needs the rest.

## 1. What you need first

- A Mac running macOS 14 or later.
- The Xcode command line tools: `xcode-select --install`
- [OpenCode](https://opencode.ai), set up with at least one model. OpenBanter starts OpenCode's background service for you if it is not running.

## 2. Build and open

```bash
git clone https://github.com/prashankkadam/openbanter.git
cd openbanter
./scripts/build-app.sh
open build/OpenBanter.app
```

Your OpenCode conversations appear on the left. Pick one, or press **⌘N** for a new one, and type a message.

The build script signs the app with an Apple Development certificate if you have one, so macOS remembers the microphone permission between rebuilds. Without one, everything still works; macOS may ask for the microphone again after each rebuild.

## 3. Speech to text

```bash
brew install whisper-cpp
mkdir -p ~/.local/share/whisper-cpp
curl -L -o ~/.local/share/whisper-cpp/ggml-large-v3-turbo-q5_0.bin \
  https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin
```

The model file is about 570 MB. On Apple silicon it turns a few seconds of speech into text in about a second.

## 4. A small local model

Used for two quick jobs: tidying what you said (removing "um", fixing obvious mishearings) and condensing long replies into something worth saying aloud.

```bash
brew install ollama
ollama serve &          # or run the Ollama app
ollama pull llama3.2
```

OpenBanter expects it at `http://localhost:11434`. You can point it at a different model or server; see [Voice](voice.md#settings).

## 5. A voice

OpenBanter speaks through a [Kokoro](https://github.com/remsky/Kokoro-FastAPI) speech server at `http://127.0.0.1:8880`, using the same request format as OpenAI's speech API. Any server that offers Kokoro that way will do. Follow that project's instructions to run one on your Mac.

## 6. Check everything

```bash
.build/release/OpenBanter --selftest
```

It checks each piece in turn and prints `ok` or `FAIL` for each, without opening a window, using the microphone or playing any sound.

## 7. Talk

Open the app, pick a conversation, and press the round waveform button in the message box (or **⌘R**). macOS asks for microphone permission the first time. Then just talk.

- Pause for a moment and your message sends itself.
- The reply is read aloud, then it listens again.
- Say "stop listening", or press the red **End** button, to finish.

Next: [how voice works](voice.md), [the code panel](code-panel.md), [run and debug](run-and-debug.md).
