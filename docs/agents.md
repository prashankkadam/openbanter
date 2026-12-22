# Agents and sessions

OpenBanter is a window, not an agent. The thinking and the work on your files are done by a coding agent you already use. This page covers the agents it can talk to and how their sessions appear.

## The session list

The left side lists conversations from every connected agent, newest first. Each row shows a tag (**OpenCode** in blue, **Claude Code** in orange), the folder it is working in, and when it was last used.

- **⌘N** starts a new conversation in the same folder as the current one. **⇧⌘N** lets you choose the folder.
- **Right-click → Rename…** gives a conversation a name.
- A small label in the top bar shows which agent is answering in the selected conversation.

## OpenCode

Built in, and all you need.

OpenBanter talks to the OpenCode background service on your Mac, and starts it if it is not running. Because it is the same service the terminal uses:

- every model, key, tool, permission rule and instruction file you set up in OpenCode works here unchanged;
- a session started in the terminal shows up in OpenBanter, and one started in OpenBanter shows up in the terminal;
- the model menu and the effort menu change the model for that session, as they would in the terminal;
- renaming a session here renames it in OpenCode.

OpenCode reaches many model providers, so this is also the route for OpenAI, Google, open models and local models.

## Claude Code

Optional, and **off by default**. Turn it on in the **Claude** menu.

### Read this before turning it on

OpenBanter runs the ordinary, unmodified `claude` program installed on your Mac, under whatever login that program already has. Anthropic's terms say subscription logins are for ordinary individual use of Claude Code, and that products built for other people should use API keys. Whether your use fits those terms is your responsibility. If you are unsure, leave this off and use Anthropic models through OpenCode with an API key.

### What it does when on

- **Routing by model.** Conversations on an Anthropic model go through Claude Code. Every other model goes through OpenCode.
- **One agent per conversation.** If you switch a conversation from a Claude model to a non-Claude model, or back, a new conversation is started in the same folder.
- **Terminal sessions appear.** Claude Code sessions you started elsewhere are listed, under the name you gave them with `/rename` if you did. Click one to read it. Send a message to continue it.
- **It is Claude Code's setup that applies:** its tools, permission rules and instruction files, not OpenCode's. Permission questions appear in OpenBanter's own dialog.

### When a usage limit is reached

If Claude Code reports that your plan's limit is reached, OpenBanter can continue the same conversation on the Anthropic API key from your OpenCode setup. The **Claude** menu decides how:

| Setting | What happens |
|---|---|
| Switch to the API key and tell me (default) | Continues on the key, says so in the conversation, and turns the top-bar label orange: "API key (paid)". Each paid reply shows its approximate cost. |
| Ask me first | Shows a question before spending anything. |
| Stop, never use the API key | Stops and tells you when the limit resets. |

It goes back to the plan when the limit resets. The key is read at the moment it is needed and handed straight to Claude Code; the app never stores or shows it.

### Things to know

- Sessions whose folder no longer exists are not listed, because they cannot be continued.
- Very long sessions show their latest part, with a note at the top.
- Use a session in one place at a time. Sending to it from OpenBanter while it is active in a terminal can make the two diverge.
- A name you give a Claude Code session in OpenBanter is kept by OpenBanter. The app does not write into Claude Code's own files.
- OpenBanter's copy of these conversations is in `~/Library/Application Support/OpenBanter/claude`.

## Gemini CLI, Codex, and anything else

Not built in. OpenBanter ships with the two connections above.

It is shaped so that another agent can sit beside them: the same list, the same tags, the same voice loop and code panel. If you use Gemini CLI, Codex, Aider or an agent of your own, [the guide to adding an agent](adding-an-agent.md) gives the directions.

If all you want is another *model* (Gemini, GPT, a local one), you need nothing new: add it to OpenCode and it appears in the model menu.
