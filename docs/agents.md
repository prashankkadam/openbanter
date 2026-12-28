# Agents and sessions

OpenBanter is a window, not an agent. The thinking and the work on your files are done by a coding agent you already use. This page covers the agents it can talk to and how their sessions appear.

## The session list

The left side lists conversations from every connected agent, newest first. Each row shows a tag (**OpenCode** in blue, **Claude Code** in orange), the folder it is working in, and when it was last used.

- **⌘N** starts a new conversation. It always asks which folder to work in, and opens that folder's files beside the conversation.
- **Right-click → Rename…** gives a conversation a name.
- **Right-click → Change Folder…** points a conversation at a different folder. Files shows it, the label under the title names it, and the assistant is told to work there from now on. (An assistant's own starting folder cannot be changed once a conversation exists, so the app tells it instead; it follows that in practice, but a command it runs without thinking may still start in the old folder.) **Go Back to …** undoes it.
- **Right-click → Delete…** removes it. An OpenCode conversation is deleted in OpenCode too, so it also disappears from the terminal. A Claude Code conversation is only removed from OpenBanter; the record Claude Code keeps is left alone.
- A small label in the top bar shows which agent is answering in the selected conversation.

## Pictures and files in a message

Add a picture or file to your next message in any of three ways:

- **Paste** (⌘V) a copied screenshot, picture or file. Copied text still pastes as text.
- **Drop** files onto the message box.
- **The paperclip** button opens a file chooser.

Each one appears as a small chip above the message box, with an ✕ to take it off. They are sent with your next message, whether you type it or say it, so in a spoken conversation you can paste a screenshot and just ask about it.

Files you attach from disk are sent from where they are. A pasted picture is saved as a PNG in `~/Library/Application Support/OpenBanter/attachments`, and cleared out after a month.

Both assistants receive them. Whether a picture is understood depends on the model: one that cannot see pictures will say so or ignore it.

## Helpers, slash commands and plan first

These work the same way with OpenCode and with Claude Code.

### Helpers

An assistant can hand parts of a job to helper agents, sometimes several at once, and sometimes in the background while it keeps talking to you. When that happens a strip appears above the message box:

- one row per helper, with its name, what kind it is, what it is doing right now and how long it has been at it
- a tick when it finishes, a warning sign if it failed
- click a row to read what the helper was asked to do and what it reported back

You do not have to wait. Keep talking or typing; when a background helper finishes, the assistant tells you by itself. Finished helpers stay in the strip for ten minutes.

### Slash commands

Type `/` in the message box and a list appears: the assistant's own commands and skills for that folder, each with a short description. Keep typing to narrow it, click one or press Tab to pick it, add anything it needs, and send.

Four commands are answered by OpenBanter itself and work with every assistant:

| Command | What it does |
|---|---|
| `/plan` | Turns on plan first. Anything after it is sent as the thing to plan. |
| `/compact` | Shortens the conversation so far into a summary, to free up room. |
| `/undo` | Undoes the changes the last reply made to your files. Asks first. |
| `/branch` | Copies the conversation into a new one. |

A message that merely starts with a file path, such as `/usr/bin/python3 is slow`, is sent as an ordinary message.

### Plan first

Press the clipboard button beside the paperclip, or type `/plan`. The button turns blue and stays on for that conversation.

While it is on, the assistant looks around and writes a plan, but changes nothing. The plan opens in its own sheet with three choices:

- **Approve and Start**: the assistant carries the plan out. Plan first turns itself off.
- **Ask for Changes**: type what should be different. The assistant plans again and shows you the new plan.
- **Not Now**: the assistant stops and waits for whatever you say next.

In a spoken conversation the app says "The plan is ready. Please check the screen."

### Questions from the assistant

Sometimes the assistant stops to ask you something with a set of choices. The question opens in its own sheet: pick a choice (or several, when it says so), or type your own answer, then **Send Answer**. **Skip** sends no answer and the assistant carries on with its own judgment. In a spoken conversation the question and its choices are read out first.

### Undo and branch

Right-click a conversation in the list, or type `/undo` or `/branch`.

**Undo Last Reply** puts files back to how they were before your last message. The app asks first.

| | What is put back | What happens to the conversation |
|---|---|---|
| OpenCode | Files the reply changed, in a git project | Your last message and the reply are removed |
| Claude Code | Files Claude Code edited itself. Changes made by commands it ran (a script that wrote files, say) are not covered | Stays as it is; the assistant is told with your next message |

**Branch Conversation** makes a second conversation with the same history. What you do in the branch leaves the original untouched, so you can try a different direction and keep both.

### Carry a conversation to another model

OpenCode and Claude Code each keep their own sessions, so a session cannot simply change from one to the other. Instead, the conversation is carried over to a second session, and the two stay linked.

**To start:** choose a model that belongs to the other assistant from the model menu. The app reads the conversation, tells you whether it fits and who it will be sent to, and offers:

- **Carry Over**: a new session with that model, which knows everything so far. Your next message continues there.
- **Update Linked Session**: when the two are already linked, takes along only what the other one has not heard yet.
- **Start Empty**: a new session that knows nothing.

**Going back and forth:** a linked session shows a strip above the message box. **Switch** goes to the other one as it is. **Switch and Update** also takes along what was said since. The session you leave is never changed.

**What goes along:**

- Everything you and the assistant said, word for word, whenever it fits. That includes messages you sent while it was working.
- What tools printed is shortened to one line each, except the most recent. The full output is saved on your Mac in `~/Library/Application Support/OpenBanter/handovers`, readable only by you, and the new model is told where to look.
- Not carried: pictures, the model's private thinking, and anything shaped like an API key, which is replaced by "[key removed]". This catches the usual kinds of key, not every possible secret.

**When it is too long for the new model:** the newest part still goes word for word. Only the oldest part is condensed, by the model you are switching to, in small pieces. The app measures every piece and decides what goes in, so the result cannot overshoot or be cut off. It uses most of the room there is, leaving about a third for the model to work in. This can take a few minutes for a very long conversation, and it uses that model's tokens. If something cannot be made to fit, the app says so and it stays in the saved copy.

**At a usage limit:** the question about the limit also lists your OpenCode models. Pick one and the conversation is carried over, and the message that got no answer is answered there.

Two things to keep in mind: a model reads the carried conversation with every reply, so a long one costs more per message; and both sessions work on the same files, so let one finish before the other starts.

### Usage, cost and connected tools

The gauge in the toolbar shows how full the conversation is, for example "12% full". Click it for:

- how much of the model's room is used, and a warning when it is nearly full (type `/compact` to shorten the conversation)
- what the conversation has cost. For Claude Code it shows two separate figures: what was billed to your API key, if anything, and what the whole conversation comes to at API prices, which is not a bill when your subscription covers it
- **Connected tools**: each outside tool connection (an "MCP server") the assistant has, and whether it is connected, still connecting, needs you to sign in, failed (with the reason) or is turned off

### To-do list

When an assistant keeps a to-do list for a longer job, it appears above the message box: how many items are done and which one it is on. Click to see the whole list. Not every assistant version has a to-do tool; when it has none, nothing is shown.

### Pictures in replies

When a reply names a picture file that exists (a chart it just saved, say) or includes a picture in Markdown, the picture is shown under the reply. Click it to open it in the code panel.

### Choosing an OpenCode agent

OpenCode conversations have an **Agent** menu in the toolbar listing the agents you can pick, including any of your own. Choosing Plan is the same as turning on plan first.

## What the assistant can operate

Besides reading and changing your files, an assistant in OpenBanter can operate the debugger and the built-in browser, so you can ask for those by voice and watch them happen. See [debugging by voice](run-and-debug.md#by-voice-or-by-asking) and [the browser](browser.md). The switch is in Settings → Assistants.

## Finding and installing assistants

**Settings → Assistants** lists the assistants the app knows about and whether each is on your Mac. For OpenCode and Claude Code, a missing one has an **Install** button that runs that assistant's own official installer; the exact command is shown before you press it, and its output afterwards. Signing in still happens in the assistant itself.

## OpenCode

Built in, and all you need.

OpenBanter talks to the OpenCode background service on your Mac, and starts it if it is not running. Because it is the same service the terminal uses:

- every model, key, tool, permission rule and instruction file you set up in OpenCode works here unchanged;
- a session started in the terminal shows up in OpenBanter, and one started in OpenBanter shows up in the terminal;
- the model menu and the effort menu change the model for that session, as they would in the terminal;
- renaming a session here renames it in OpenCode.

OpenCode reaches many model providers, so this is also the route for OpenAI, Google, open models and local models.

## Claude Code

Optional, and **off by default**, even when the app finds it on your Mac. Turn it on in Settings → Assistants or the **Claude** menu.

### Read this before turning it on

OpenBanter runs the ordinary, unmodified `claude` program installed on your Mac, under whatever login that program already has. Anthropic's terms say subscription logins are for ordinary individual use of Claude Code, and that products built for other people should use API keys. Whether your use fits those terms is your responsibility. If you are unsure, leave this off and use Anthropic models through OpenCode with an API key.

### What it does when on

- **Routing by model.** Conversations on an Anthropic model go through Claude Code. Every other model goes through OpenCode.
- **One agent per conversation.** If you switch a conversation from a Claude model to a non-Claude model, or back, a new conversation is started in the same folder.
- **Terminal sessions appear.** Claude Code sessions you started elsewhere are listed, under the name you gave them with `/rename` if you did. Click one to read it. Send a message to continue it.
- **It is Claude Code's setup that applies:** its tools, permission rules and instruction files, not OpenCode's. Permission questions appear in OpenBanter's own dialog.

### When a usage limit is reached

A limit can apply to one kind of model while the others still have room, so OpenBanter keeps track of each kind separately. Reaching the limit for Fable does not affect Opus or Sonnet. The **Claude** menu decides what happens next:

| Setting | What happens |
|---|---|
| Ask me first (default) | Asks whether to continue with another model on your subscription, use the Anthropic API key from your OpenCode setup, or stop. A yes to the API key holds for that conversation and that kind of model, until the limit resets. |
| Switch to the API key and tell me | Continues on the key without asking, says so in the conversation, and turns the top-bar label orange: "API key (paid)". Each paid reply shows its approximate cost. |
| Stop, never use the API key | Stops and tells you when the limit resets. |

It goes back to the plan when the limit resets. The key is read at the moment it is needed and handed straight to Claude Code; the app never stores or shows it.

### Things to know

- Sessions whose folder no longer exists are not listed, because they cannot be continued.
- Very long sessions show their latest part, with a note at the top.
- Use a session in one place at a time. Sending to it from OpenBanter while it is active in a terminal can make the two diverge.
- A name you give a Claude Code session in OpenBanter is also passed to Claude Code (with its own rename command), so `claude --resume` in a terminal shows the same name. Run it from the conversation's folder: Claude Code lists sessions per folder.
- OpenBanter's copy of these conversations is in `~/Library/Application Support/OpenBanter/claude`.

## Gemini CLI, Codex, and anything else

Not built in. OpenBanter ships with the two connections above.

It is shaped so that another agent can sit beside them: the same list, the same tags, the same voice loop and code panel. If you use Gemini CLI, Codex, Aider or an agent of your own, [the guide to adding an agent](adding-an-agent.md) gives the directions.

If all you want is another *model* (Gemini, GPT, a local one), you need nothing new: add it to OpenCode and it appears in the model menu.
