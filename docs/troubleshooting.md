# Troubleshooting

Start here:

```bash
build/OpenBanter.app/Contents/MacOS/OpenBanter --selftest
```

It prints one line per check. Any line starting with `FAIL` names the piece to look at. For voice problems, also read `~/Library/Logs/OpenBanter.log`.

## Starting up

**"Permission denied" when installing Claude Code, or "Could not reach OpenCode" right after installing it.** Both come from the same thing: a folder in your home folder, usually `~/.local` or `~/.local/state`, belongs to the administrator instead of your account. That happens when something was once installed with `sudo`. Assistants keep their files there, so they can neither install nor start. From version 0.5.1 the app shows a banner naming the folder with a **Fix…** button (macOS asks for your password). To do it yourself, run this in Terminal and then reopen the app:

```
sudo chown -R "$(whoami)" ~/.local
```

**A banner says OpenCode could not be reached.** The app tries a few times by itself first, since a service that was just installed can need a moment. If the banner stays, it shows OpenCode's own reason; press **Try Again** after dealing with it. Running `opencode service status` in Terminal shows the same thing.

**macOS asks for access to Apple Music, Photos, Desktop, Documents or Downloads.** OpenBanter itself only needs the microphone. These prompts appear when an assistant looks through a conversation's folder and that folder contains those places, which happens when the conversation works in your whole home folder. "Apple Music" is macOS's name for your Music folder. It is safe to choose **Don't Allow**: the assistant just will not see that folder. To avoid the prompts, give each conversation a project folder (right-click the conversation → Change Folder…). The app warns you when you pick your whole home folder.

**Several copies of Claude Code were working on the same conversation.** Versions before 0.5.4 started a new copy for each message, so speaking while it was still working left several running, each using tokens. From 0.5.4 there is exactly one per conversation and every message goes to it; opening the new version also ends copies left over from the old one. If a note says the conversation is also open in a terminal, close it there: that one is yours, and the app does not end it.

**A banner says OpenCode is not on this Mac, but it is.** The app looks in `/opt/homebrew/bin`, `/usr/local/bin`, `~/.local/bin`, `~/.opencode/bin`, `~/.bun/bin` and `~/.npm-global/bin`. If yours is elsewhere, link it into one of those.

**"Could not reach OpenCode".** Its service did not start. Run `opencode service status` in a terminal.

**An install from inside the app failed.** Settings → Assistants shows what the installer printed. You can run the same command yourself in a terminal; it is shown there too.

**The model menu is empty, or some models are missing.** Update to 0.7.3 or later: earlier versions could read OpenCode's list before it was complete and keep the short one. The app now reads it again whenever OpenCode says it changed. If models are still missing, check that OpenCode itself lists them.

**The new model does not know something from the earlier conversation.** Check the line that says what was carried over: it tells you if older messages were condensed or left out. Ask the model to search the saved copy; it was told where it is.

**The model and effort menus are greyed out.** No conversation is selected. Pick one, or press ⌘N.

## Voice

**Nothing happens when I talk.** Look at the level meter in the voice bar. If it does not move, macOS is not giving the app the microphone: System Settings → Privacy & Security → Microphone. If it moves but speech is never detected, the room may be loud; the log shows the background level and the level needed.

**It never sends, or sends too early.** Change the pause length in Settings → Voice. Too short cuts you off; too long feels slow. To get both, keep a long pause and turn on **Send as soon as I sound finished** in the same place.

**macOS asks for the microphone after every rebuild.** The app was signed without a certificate. With an Apple Development certificate in your keychain, the build script uses it and the permission sticks.

**The speech model will not download.** Try again from Settings → Voice. The file comes from Hugging Face and is thrown away if it does not match the expected fingerprint.

**The voice sounds robotic.** That is your Mac's standard voice. Download a Premium voice in System Settings → Accessibility → Spoken Content, or see [the voice](voice.md#the-voice).

**My words are sent with "um" and mistakes in them.** That is normal without the optional voice helper, and assistants usually understand anyway. If it bothers you, Settings → Voice has the button to install it.

**The agent says it cannot hear me.** That is the model talking, not the app. The app attaches a note telling the model it is in a spoken conversation; if the note could not be attached, the log says so.

**What I said comes out garbled.** Check `sttLanguage`. For technical words the tidy-up step helps; a larger local model helps more, at the cost of speed.

## Code panel

**A file I just created is not in the list.** It should appear within a second. Press the refresh button next to the search box. Files inside bulky folders such as `node_modules` do not trigger a refresh on their own.

**A notebook shows no charts.** Notebooks are shown as saved. If it was saved without outputs, there is nothing to show; run it and save it first.

**A Markdown picture is missing.** Pictures are found relative to the Markdown file. Pictures on the web need a connection.

## Pictures and files

**⌘V pastes nothing.** The clipboard holds neither a picture nor a file. A screenshot must be copied to the clipboard (⌃⇧⌘4), not saved to the Desktop; a saved one can be dropped on the message box.

**The assistant ignores my picture.** The model in use may not be able to see pictures. Switch to one that can.

## Run and debug

**"No Python was found for this project."** Use the Python menu above the file to choose one, or ask the assistant to set up the environment.

**It is using the wrong Python.** The Python menu shows which one and which project it thinks the file belongs to. The project is the git repository the file is in. A `.openbanter.json` at the project's top folder overrides everything: `{"python": "path/to/python"}`.

**The environment was created in the wrong folder.** The request sent to the agent names the project folder explicitly. If the agent put it elsewhere, tell it so, or create it yourself: `cd <project> && python3 -m venv .venv`.

**The F-keys change brightness instead of stepping.** Hold **fn**, or turn on "Use F1, F2, etc. keys as standard function keys" in System Settings → Keyboard.

**A breakpoint is never hit.** The line must be one Python actually runs: not a blank line, a comment, or the middle of a multi-line statement. Code running in another thread or another process is not followed.

**The program waits forever on `input()`.** While debugging, your program's standard input is empty. Pass values as arguments instead.

## Voice debugging and the browser

**The assistant describes what to do instead of doing it.** Check Settings → Assistants → "Let the assistant operate the debugger and browser". In a conversation started before you turned it on, send one more message so it is told.

**The assistant asks permission to run a command called ob.** That is the command it uses for this. Allow it; "always" stops it asking again.

**"next" was sent to the assistant instead of stepping.** Quick commands only apply while the debugger is paused, and only when the phrase is said on its own.

**The page looks right here but wrong in Chrome.** The built-in browser uses Safari's engine.

**The assistant says it cannot see the page.** Looking at a picture of the page needs a model that can see pictures. It can still read the page's words and errors.

## Claude Code

**Anthropic models still go through OpenCode.** The option is off by default. Turn it on in the **Claude** menu. The `claude` program must also be installed.

**My terminal sessions are not listed.** Only sessions whose folder still exists are listed, and only when the option is on. New ones appear within about 20 seconds.

**The label turned orange.** Claude Code reported a usage limit and the conversation continued on your API key. To go back to your subscription, choose a model that still has room. The app asks before using the key unless the **Claude** menu is set to switch by itself.

## Still stuck

[Open an issue](https://github.com/prashankkadam/openbanter/issues) with the output of `--selftest`. Check it for anything private first; it prints conversation titles and file names.
