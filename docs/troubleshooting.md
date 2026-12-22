# Troubleshooting

Start here:

```bash
.build/release/OpenBanter --selftest
```

It prints one line per check. Any line starting with `FAIL` names the piece to look at. For voice problems, also read `~/Library/Logs/OpenBanter.log`.

## Starting up

**"Could not reach OpenCode".** OpenCode is not installed where the app looks (`/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`), or its service did not start. Run `opencode service status` in a terminal.

**The model menu is empty or says "Model".** The app asks OpenCode for its models at start and retries for a few seconds. If it stays empty, check that OpenCode itself lists models, then reopen the app.

**The model and effort menus are greyed out.** No conversation is selected. Pick one, or press ⌘N.

## Voice

**Nothing happens when I talk.** Look at the level meter in the voice bar. If it does not move, macOS is not giving the app the microphone: System Settings → Privacy & Security → Microphone. If it moves but speech is never detected, the room may be loud; the log shows the background level and the level needed.

**It never sends, or sends too early.** The pause length is `loopPauseSeconds` in your OpenCode config. See [Voice settings](voice.md#settings). Too short cuts you off; too long feels slow.

**macOS asks for the microphone after every rebuild.** The app was signed without a certificate. With an Apple Development certificate in your keychain, the build script uses it and the permission sticks.

**The reply is not spoken.** The voice server is not answering on port 8880. The self-check line "voice service made … bytes of audio" tells you.

**The agent says it cannot hear me.** That is the model talking, not the app. The app attaches a note telling the model it is in a spoken conversation; if the note could not be attached, the log says so.

**What I said comes out garbled.** Check `sttLanguage`. For technical words the tidy-up step helps; a larger local model helps more, at the cost of speed.

## Code panel

**A file I just created is not in the list.** It should appear within a second. Press the refresh button next to the search box. Files inside bulky folders such as `node_modules` do not trigger a refresh on their own.

**A notebook shows no charts.** Notebooks are shown as saved. If it was saved without outputs, there is nothing to show; run it and save it first.

**A Markdown picture is missing.** Pictures are found relative to the Markdown file. Pictures on the web need a connection.

## Run and debug

**"No Python was found for this project."** Use the Python menu above the file to choose one, or ask the assistant to set up the environment.

**It is using the wrong Python.** The Python menu shows which one and which project it thinks the file belongs to. The project is the git repository the file is in. A `.openbanter.json` at the project's top folder overrides everything: `{"python": "path/to/python"}`.

**The environment was created in the wrong folder.** The request sent to the agent names the project folder explicitly. If the agent put it elsewhere, tell it so, or create it yourself: `cd <project> && python3 -m venv .venv`.

**The F-keys change brightness instead of stepping.** Hold **fn**, or turn on "Use F1, F2, etc. keys as standard function keys" in System Settings → Keyboard.

**A breakpoint is never hit.** The line must be one Python actually runs: not a blank line, a comment, or the middle of a multi-line statement. Code running in another thread or another process is not followed.

**The program waits forever on `input()`.** While debugging, your program's standard input is empty. Pass values as arguments instead.

## Claude Code

**Anthropic models still go through OpenCode.** The option is off by default. Turn it on in the **Claude** menu. The `claude` program must also be installed.

**My terminal sessions are not listed.** Only sessions whose folder still exists are listed, and only when the option is on. New ones appear within about 20 seconds.

**The label turned orange.** Claude Code reported a usage limit and the conversation continued on your API key. The **Claude** menu can change that behaviour to "ask me first" or "never".

## Still stuck

[Open an issue](https://github.com/prashankkadam/openbanter/issues) with the output of `--selftest`. Check it for anything private first; it prints conversation titles and file names.
