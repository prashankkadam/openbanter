# Run and debug

Open a Python file in the code panel and two buttons appear above it: a green **Run** and an orange **Debug**. Shell scripts (`.sh`, `.bash`, `.zsh`) get Run only.

## Running

Press **Run** (or **⇧⌘↩**). The output panel opens under the file and the program's output streams in as it is printed.

- **Arguments:** type them in the box at the right of the output panel's bar, for example `--epochs 50 --lr 0.1`. They are remembered for that file.
- **Stop:** the red stop button, or **⇧F5**.
- **Jump to:** when the output names lines in your own code (a Python traceback, a test failure), buttons appear that take you straight there. Lines inside libraries are left out.
- **Ask the assistant to fix it:** sends what was run, how it ended, the output and those locations to the conversation. The complete output is saved to a file and its path is included, so nothing is cut off.

The program runs from the top folder of the project the file belongs to, the way you would run it in a terminal there.

## Debugging

**1. Set a breakpoint.** Click a line number. A red dot appears. Click again to remove it. Breakpoints are remembered, and you can add or remove them while the program runs.

**2. Press Debug** (or **F5**). The program runs until it reaches a breakpoint and pauses there. The line is highlighted in green with an arrow in the margin. With no breakpoints at all, it pauses on the first line.

**3. Move through it.**

| Key | Button | What it does |
|---|---|---|
| **F5** | ↳ | Next line |
| **F6** | ⤓ | Go into the function called on this line |
| **F7** | ⤒ | Finish this function and come out of it |
| **F8** | ▶ / ⏸ | Run on, to the next breakpoint or the end. While running, pauses instead |
| **⇧F5** | ■ | Stop |

The buttons sit at the left of the output panel's bar and do not move. If the F-keys change your screen brightness or volume, hold **fn**, or turn on "Use F1, F2, etc. keys as standard function keys" in System Settings → Keyboard.

**4. Look around.** While paused, the right side of the output panel shows:

- **Variables** at the current line, each with its type and value. Arrays, tensors and data frames also show their shape; lists and dictionaries their length.
- **How it got here:** the chain of calls. Click any step to see that function's variables and its line in the code.
- **Try an expression:** type something such as `batch.shape`, `len(rows)` or `x = 3` and press Return. It runs in the selected step, with that step's variables.

**5. When it crashes.** If the program raises an error nobody catches, the traceback prints as usual and the debugger stays paused on the failing line. The variables are still there to inspect. Press F8 or Stop when you are done.

**6. Hand it over.** *Ask the assistant to fix it* works while paused too, and then includes the variables at the paused line.

## By voice, or by asking

You do not have to touch the buttons. There are two ways, and they work together.

**Quick commands.** In a spoken conversation, these short phrases act at once, without going to the assistant, and are answered in a few words ("Line 43."):

| Say | It does |
|---|---|
| "next" · "next line" · "step over" | Next line |
| "step in" · "step into it" | Go into the function |
| "step out" · "come out" | Finish the function |
| "continue" · "keep going" · "run to the end" | Run on |
| "stop the program" · "stop debugging" | Stop |
| "breakpoint on line 42" · "remove the breakpoint on line 42" | In the file you have open |
| "debug it" · "run it" | Start the file you have open |

**Anything else, in your own words.** The assistant can operate the debugger for you, so you can say:

- "Put a breakpoint where the data gets scaled and run it. What does the table look like there?"
- "Step through the loop and tell me when total goes negative."
- "Why is this crashing? Run it and look."

It works out which line you mean, sets the breakpoint, starts the program, waits for the pause, reads the values, and tells you. You see all of it in the panel: the red dot, the green paused line, the variables.

It does this with a small command, `ob`, that the app provides: `ob debug break train.py:42`, `ob debug start train.py`, `ob debug next`, `ob debug eval "df.shape"`. See [how it works](browser.md#how-it-works). It is on by default and can be turned off in Settings → Assistants.

## The right Python

The Python menu above the file shows what will be used and why.

OpenBanter works this out per file, not per conversation. That matters if you open a conversation on a folder that holds many projects.

1. It finds the file's **project**: the git repository the file is in. Without git, the nearest folder above the file that lists dependencies (`pyproject.toml`, `requirements.txt`, `setup.py` and the like).
2. Looking from the file's folder up to the project's top folder, it uses the first of:
   - the Python named in a `.openbanter.json` file: `{"python": ".venv/bin/python"}`
   - a `.venv`, `venv` or `env` folder
3. Otherwise, the Python your terminal uses (pyenv and conda are respected).

**No environment yet?** Choose **Ask the assistant to set up this project's environment**. The agent is asked to create `.venv` at the top of that project (with `uv` if you have it), install everything the project lists, read the file's imports and add anything still missing, and check the imports load. When it finishes, the menu picks the new environment up on its own.

**Choose a Python…** lets you pick one by hand; the choice is saved in the project's `.openbanter.json`.

## How the debugger works

It is a small helper written with Python's standard library only (`bdb`), so it works in any environment without installing anything. The app starts your script under it and exchanges short messages with it: breakpoints and step commands one way, "paused here with these variables" the other. Your program's own printing is untouched.

## Limits

- Python only.
- The main thread only. Other threads keep running and cannot be paused.
- Programs your script starts (subprocesses, worker pools) are not followed.
- Stepping makes Python-level loops slower. Heavy work inside libraries such as numpy or PyTorch is not affected.
- Your program's standard input is empty while debugging, so `input()` returns nothing.

### Breakpoints that would never be reached

When you ask by voice or the assistant sets one, a breakpoint on an empty line, a comment, or a line past the end of the file is refused with the reason and the next line that has code, so nobody waits for a stop that cannot happen.
