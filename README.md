<p align="center"><img src="assets/AppIcon.svg" width="140" alt="OpenBanter"></p>

<h1 align="center">OpenBanter</h1>

<p align="center"><b>Talk with your coding agents, out loud, hands-free.</b></p>

<p align="center">
They answer, set the breakpoints and walk you through your code.<br>
An open source Mac app for OpenCode and Claude Code, with your files, a debugger and a browser beside the conversation.
</p>

<p align="center">
<b><a href="https://prashankkadam.github.io/openbanter/">Website</a></b> ·
<b><a href="https://github.com/prashankkadam/openbanter/releases/latest/download/OpenBanter.dmg">Download for Mac</a></b>
</p>

<p align="center">
<a href="https://prashankkadam.github.io/openbanter/demo.mp4"><img src="docs/demo-poster.jpg" width="820" alt="Watch the one-minute tour of OpenBanter"></a><br>
<a href="https://prashankkadam.github.io/openbanter/demo.mp4"><b>▶ Watch the one-minute tour</b></a> (with sound; an illustration of the app, not a screen recording)
</p>

<p align="center">
<a href="docs/getting-started.md">Get started</a> ·
<a href="docs/voice.md">Voice</a> ·
<a href="docs/code-panel.md">Code panel</a> ·
<a href="docs/run-and-debug.md">Run and debug</a> ·
<a href="docs/browser.md">Browser</a> ·
<a href="docs/agents.md">Agents</a> ·
<a href="docs/adding-an-agent.md">Add your own agent</a>
</p>

---

## Three things it does

**1. A spoken conversation with your coding agent.** Just talk. It hears you, answers out loud and listens again. No key to hold, no transcript to approve. Speech is handled on your Mac.

**2. Say what you are debugging, and it takes you there.** "Why does the loss jump after step 200?" The agent sets the breakpoints, runs to them and walks you through what it finds, while you watch the code and the values. Files, a Python debugger and a browser are in the same window.

**3. All your coding agents in one list.** OpenCode and Claude Code sessions together, including the ones you started in a terminal. Switch agent or model in a click, and add your own.

## Why this exists

Two things bothered me about working with coding agents. OpenBanter is my answer to both, and they matter equally.

**1. You should be able to talk with it.**

Working with a coding agent is a conversation. You explain, it tries, you correct, it tries again. But the tools make you do it through a keyboard, one typed message at a time.

Some editors now ship a voice mode of their own. The agents I use, OpenCode and Claude Code, do not: the most you get is dictation. You press a key, speak, read the transcript, press Enter, and read the answer in silence. That is talking *at* a model. It is one-way.

I wanted the other thing: to say what I am thinking, hear the answer, and answer back, hands off the keyboard, the way you would with a colleague at the next desk. And while we talk, I wanted to *see* the work: the file being discussed, what just changed, the notebook with its charts, the program paused on the line that is failing.

**2. Everything should be in one place.**

I did not want a different window for every agent. Sessions in one terminal tab, another agent in another, a debugger in an editor, a notebook in a browser. I wanted every agent and every session in one list, next to the code.

OpenBanter is that place. OpenCode and Claude Code are built in; OpenCode alone reaches almost every model provider with an API key. It is open source and built so any other agent can be added.

## What you get

### 🎙️ A conversation, not dictation

Press the waveform button and talk. When you pause, your message sends itself. The reply is spoken back to you. Then it listens again. No push-to-talk, no review step, no Enter key.

- Runs entirely on your Mac: speech-to-text and the voice.
- Works without setting anything up: the speech-to-text program is inside the app, and replies are spoken in your Mac's own voice.
- Optional: send your message the moment you sound finished, without waiting out the whole pause.
- Replies are read as written and start right away. Code is skipped for speaking and stays on screen.
- The agent is told it is in a spoken conversation, so it answers like one.
- Typing still works, in the same conversation, any time.
- Show it what you mean: paste a screenshot (⌘V), drop a file on the message box, or use the paperclip. It goes with your next message, typed or spoken.

→ [How voice works](docs/voice.md)

### 🗂️ Your code, beside the conversation

A panel next to the chat shows the project the conversation is about.

- **A live file tree**, hidden files included, that updates the moment anything changes on disk.
- **Rendered views** for the files developers actually open: Markdown, Jupyter notebooks with their outputs and charts, CSV tables, web pages, PDFs, pictures, Office files. A switch flips between rendered and source.
- **Changes**: everything not yet committed, as a coloured diff, refreshed after every reply.

→ [The code panel](docs/code-panel.md)

### ▶️ Run and debug, without leaving

Open a Python file and you get a **Run** button and a **Debug** button.

- Click a line number to set a breakpoint.
- Step line by line, into a function, out of it, or run on (F5, F6, F7, F8).
- See every variable, with shapes for arrays and tensors. Walk up the chain of calls. Try an expression on the spot.
- When the program crashes, it stays paused on the failing line so you can look around.
- One click sends the output, the error location and the live variables to the agent: **Ask the assistant to fix it.**
- **Or just say it.** "Put a breakpoint where the data gets scaled, run it, and tell me what the table looks like." The assistant sets the breakpoint, runs to it and reads the values while you watch. Short commands like "next" and "step in" act instantly.

It uses the right Python too. Each file runs with the virtual environment of the git repository it belongs to, even if you opened the conversation on a folder full of projects. No environment yet? One menu item asks the agent to build it and install the dependencies.

→ [Run and debug](docs/run-and-debug.md)

### 🌐 A browser the assistant can use

A Browser tab sits next to your files. Point it at the site you are building and it reloads as files change.

- Ask for a change by voice and watch the page update.
- The assistant can look at the page, read its errors, click, type and move around, so "sign up with a test email and tell me what breaks" just works.

→ [The browser](docs/browser.md)

### 🧭 All your coding agents, every session, one list

The left side lists your conversations, whichever agent they belong to, each with a small tag.

| Agent | Status | How it connects |
|---|---|---|
| **OpenCode** | ✅ Built in | Talks to the OpenCode service on your Mac. Every model, key and tool you set up there works here. |
| **Claude Code** | ✅ Optional, off by default | Runs the `claude` program on your Mac. Sessions you started in a terminal appear in the list and can be continued here. [Read this first](docs/agents.md#claude-code). |
| **Gemini CLI, Codex, Aider, your own** | 🧩 Add it yourself | Open source and built to be extended. [The guide](docs/adding-an-agent.md) gives the directions for connecting another agent. |

The app finds the assistants already on your Mac and offers to install the ones it supports (Settings → Assistants).

Sessions you start in a terminal show up here. Sessions you continue here are still there in the terminal. Right-click any of them to rename it, delete it, or point it at a different folder. A new conversation always asks which folder to work in and opens that folder's files beside it.

The same three things work with every built-in agent:

- **Helpers, in view.** When the assistant hands part of the job to helper agents, a strip above the message box shows each one, what it is doing and when it finishes. Click one to read what it was asked and what it reported. The conversation carries on while they work.
- **Slash commands.** Type `/` and the assistant's own commands and skills appear, with a short description of each.
- **Plan first.** Press the clipboard button (or type `/plan`) and the assistant shows a plan and waits. Approve it, ask for changes, or leave it. Nothing is changed until you approve.
- **Questions, answered in the app.** When the assistant asks you to choose, its question and choices come up on screen (and are read out in a spoken conversation). Pick one, or type your own.
- **Undo and branch.** Right-click a conversation: *Undo Last Reply* puts files back, *Branch Conversation* copies it so you can try another direction.
- **Carry a conversation to another model.** Start with Claude Code, continue with an OpenCode model, and go back. The conversation comes along, word for word when it fits, and each session is told only what it missed.
- **Usage at a glance.** The gauge in the toolbar shows how full the conversation is and what it has cost, plus which outside tools the assistant has and whether each is working.
- **Pictures in replies.** A chart or image the assistant saves and mentions shows up under its reply.
- **To-do list.** If the assistant keeps one, it shows above the message box.
- **Agent menu** for OpenCode conversations, and an option to **interrupt a spoken reply by talking**.

→ [Agents and sessions](docs/agents.md)

## Quick start

You need an Apple silicon Mac on macOS 14 or later.

**[Download OpenBanter.dmg](https://github.com/prashankkadam/openbanter/releases/latest/download/OpenBanter.dmg)**, open it, and drag OpenBanter into Applications. It is signed and checked by Apple.

Or build it yourself, which needs the Xcode command line tools and `cmake` (`brew install cmake`):

```bash
git clone https://github.com/prashankkadam/openbanter.git
cd openbanter
./scripts/build-app.sh
open build/OpenBanter.app
```

Then the app takes care of the rest:

- **No OpenCode yet?** It offers to install it.
- **First spoken conversation:** it fetches its speech model (570 MB, once).
- **Optional voice helper:** a small model on your Mac (about 2 GB) that can tell when you have finished talking and, if you turn it on, tidy what you say. Voice works well without it. If you are curious, it is in Settings → Voice.

This command checks every piece and tells you what is missing:

```bash
build/OpenBanter.app/Contents/MacOS/OpenBanter --selftest
```

## How it fits together

```mermaid
flowchart LR
    You((You)) -- speak --> Mic[Microphone]
    Mic --> STT[Speech to text<br>whisper, local]
    STT --> App[OpenBanter]
    STT -. optional helper:<br>tidy words, spot the end of your turn .-> App
    You -- type --> App
    App --> OC[OpenCode service]
    App -. optional .-> CC[Claude Code]
    App -. your agent here .-> Other[...]
    OC --> Reply[Reply]
    CC --> Reply
    Reply --> Screen[Shown in full]
    Reply --> Voice[Read aloud as written<br>voice, local] -- hear --> You
    App --- Panel[Code panel<br>files · changes · run · debug · browser]
    OC -. ob command .-> Panel
    CC -. ob command .-> Panel
```

OpenBanter keeps no settings of its own. Models, keys, tools and permissions live in the agents you already use. Audio never leaves your Mac.

→ [Architecture](docs/architecture.md)

## Documentation

| Guide | What it covers |
|---|---|
| [Getting started](docs/getting-started.md) | Installing each piece, building, first conversation |
| [Voice](docs/voice.md) | The conversation loop, settings, what to say, tuning |
| [Code panel](docs/code-panel.md) | File tree, rendered file kinds, changes |
| [Run and debug](docs/run-and-debug.md) | Breakpoints, shortcuts, variables, environments, debugging by voice, limits |
| [Browser](docs/browser.md) | The built-in browser, and letting the assistant operate it |
| [Agents and sessions](docs/agents.md) | OpenCode, Claude Code, the session list, renaming |
| [Add your own agent](docs/adding-an-agent.md) | Directions for connecting Gemini CLI, Codex, or any other agent |
| [Architecture](docs/architecture.md) | How the app is put together, file by file |
| [Troubleshooting](docs/troubleshooting.md) | Common problems and what to check |

## Honest status

This is a personal project that grew quickly. It has been built and used on one Mac (Apple silicon, macOS 14+, OpenCode 2.0).

- Apple silicon only.
- Installing OpenCode or Claude Code from inside the app runs their own official installers. That step has been checked with stand-in installers, not on a Mac that lacks them.
- The debugger is Python only, main thread only.
- Notebooks are view-only.
- You cannot edit files in the app yet.
- Interrupting a spoken reply by talking is off by default and works best with headphones.
- Undo in a Claude Code conversation covers files Claude Code edited itself, not changes made by commands it ran.

If something breaks on your machine, that is useful to know. Please [open an issue](https://github.com/prashankkadam/openbanter/issues).

## What could come next

- More agents, added by the people who use them. See the [guide](docs/adding-an-agent.md).
- Running notebook cells.
- Editing files in the panel.
- Debugging beyond Python.

Want one of these? See [CONTRIBUTING](CONTRIBUTING.md).

## Not affiliated

OpenBanter is an independent project. It is not affiliated with or endorsed by OpenCode, Anthropic or OpenAI.

## Licence

MIT. See [LICENSE](LICENSE).
