# Voice

OpenBanter's voice mode is a loop, not a dictation button. You talk, it answers aloud, you talk again.

## The loop

1. **Listening.** The microphone is open. A small meter shows it can hear you.
2. **Hearing you.** It notices speech has started. Short noises such as a cough or a key press are ignored.
3. **Your pause ends the turn.** When you stop talking for the pause length, the recording ends. No key press.
4. **Working out what you said.** Speech becomes text on your Mac. Your words go to the assistant exactly as heard. If you would rather have them tidied first, install the voice helper and turn on **Tidy up what I say** in Settings → Voice: filler words go and obvious mishearings of technical words are fixed. It is off by default because tidying can also change your wording and tone.
5. **Thinking.** The message goes to the agent, exactly as if you had typed it.
6. **Speaking.** The reply is read as written, starting right away: the first sentence plays while the rest is still being turned into sound. Blocks of code are not read out; you hear "the code is on screen" instead. How long the replies are is between you and the assistant: tell it how brief or detailed you want it to be. Press **Skip** to cut a reply off.
7. **Back to listening.**

### Sending as soon as you sound finished

By default your message goes after the pause you chose in Settings → Voice (1 to 8 seconds). A long pause never cuts you off but makes every turn wait; a short one is snappy but interrupts you when you stop to think.

**Send as soon as I sound finished** (Settings → Voice, off by default) gets you both. After about a second of quiet, the app works out what you have said so far and judges whether it is a whole thought:

- It ends in a question mark: sent right away.
- It trails off ("so what I want is", "and then", a comma): the app keeps listening.
- Anything else: the voice helper decides. It leans towards "not finished" when unsure, because a wrong "not finished" only means waiting out your normal pause, while a wrong "finished" would cut you off.

If you start talking again before the judgment comes back, it is thrown away. The pause you chose stays as the upper limit, so the worst case is exactly what you have today. This option needs the optional voice helper; without it the app simply waits for the full pause.

Everything in steps 1 to 4 and step 6 happens on your Mac. No audio is sent anywhere.

## Starting and stopping

| Action | How |
|---|---|
| Start a spoken conversation | The round waveform button in the message box, or **⌘R** |
| End it | The red **End** button, **⌘R**, or say "stop listening" |
| Cut the spoken reply short | **Skip**, or **esc** |
| Type instead | Just type. Replies to typed messages are spoken too while voice is on |

When the message box has text in it, the waveform button becomes the usual send arrow.

## What the agent is told

When voice starts, a short note is attached to the conversation: the person is speaking, replies will be read aloud exactly as written, how long or short to be is up to the person, and never claim that voice is unavailable. The note is removed when voice ends. The app does not set the length or style of replies; tell the assistant what you want.

## Permission prompts

If the agent needs your permission for something, OpenBanter says so aloud and shows the question on screen. Answer it there; the conversation then carries on.

## What is built in and what is optional

| Piece | Status |
|---|---|
| Speech-to-text program | Inside the app. |
| Speech model | 570 MB, fetched once, the first time you start a spoken conversation (or from Settings → Voice). The download is checked against a known fingerprint before it is used. |
| Voice | Your Mac's own voice, with nothing to install. |
| Voice helper | Optional, about 2 GB. The app does not ask you to install it. The button is in Settings → Voice, also reachable from the Voice menu ("Improve Voice…"). |

### The voice helper

A small model that runs on your Mac through [Ollama](https://ollama.com). It does one thing: before your words are sent, it removes filler like "um" and fixes obviously misheard technical words. You do not need it: voice works without it, assistants usually understand a slightly messy sentence, and skipping it means one less step between you finishing a sentence and the assistant starting. It does not touch what the assistant says back; replies are always read as written. **Install** does three things, skipping any already done: installs Ollama (with Homebrew if you have it, otherwise it opens Ollama's download page), starts it, and downloads the model.

### The voice

The app picks the best voice installed for your language: a Premium or Enhanced one if you have downloaded any (System Settings → Accessibility → Spoken Content → System Voice → Manage Voices), otherwise the standard one.

If a [Kokoro](https://github.com/remsky/Kokoro-FastAPI) speech server is running at `http://127.0.0.1:8880`, the app uses that instead, with the voice `af_sky`. It sounds more natural. Settings → Voice shows which one is in use.

## Settings

The pause length is in Settings → Voice.

The other settings are read from the `opencode-voice` plugin entry in `~/.config/opencode/cli.json`, if there is one, so the app matches the terminal plugin. You do not need the plugin; without the entry the defaults apply.

```json
{
  "plugins": [
    {
      "package": "@renjfk/opencode-voice",
      "options": {
        "endpoint": "http://localhost:11434/v1",
        "model": "llama3.2",
        "loopPauseSeconds": 5,
        "sttLanguage": "en"
      }
    }
  ]
}
```

| Option | Meaning | Default |
|---|---|---|
| `endpoint` | The local model server used for tidying what you say | `http://localhost:11434/v1` |
| `model` | The model on that server | `llama3.2` |
| `loopPauseSeconds` | How long a pause ends your turn | `1.5` |
| `sttLanguage` | The language you speak | `en` |

**On the pause length:** a short pause feels snappy but cuts you off when you stop to think. If you tend to think aloud, try 4 or 5 seconds.

The pause length chosen in Settings wins over the one in this file.

The speech model is kept in `~/Library/Application Support/OpenBanter/models`. If you already have the same file at `~/.local/share/whisper-cpp/ggml-large-v3-turbo-q5_0.bin`, that copy is used and nothing is downloaded.

## The log

Voice events are written to `~/Library/Logs/OpenBanter.log`: when recording started, how loud the room was, when speech was detected, how long each step took. It never contains what you said. If voice misbehaves, that file usually says why. See [Troubleshooting](troubleshooting.md).

## Not yet

- A wake word.
- Choosing the voice from inside the app.

## Interrupting a reply by talking

Off by default. Turn on **Let me interrupt the reply by talking** in Settings → Voice.

With it on, the microphone stays open while a reply is read out. Start talking and the reply stops; what you say becomes your next message.

- It works best with headphones. Through loudspeakers the microphone also hears the reply, so the app only reacts to something clearly louder than the reply that lasts about half a second. You may need to speak up, and a loud reply in a quiet room could cut itself off.
- **Skip** (or Escape) still stops a reply at any time.

