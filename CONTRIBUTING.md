# Contributing

Thank you for looking. OpenBanter is a small personal project and help is welcome.

## Good first things

- **Try it on your Mac and say what broke.** It has been used on one machine. An issue with your `--selftest` output is a real contribution.
- **Add an agent** you use (Gemini CLI, Codex, Aider...). [The guide](docs/adding-an-agent.md) lists exactly what is needed.
- **Pick something from "What could come next"** in the README.

## Building

```bash
swift build -c release                    # compile
./scripts/build-app.sh                    # make build/OpenBanter.app
build/OpenBanter.app/Contents/MacOS/OpenBanter --selftest   # check everything that can be checked without a window
./scripts/make-dmg.sh                     # make the disk image people download (see the top of the script)
```

## Ground rules

- **No third-party packages.** The app builds with nothing but the Swift toolchain, and that is a feature.
- **Nothing leaves the Mac that the person did not send.** No analytics, no remote services of the app's own.
- **Never store or print a key.** Read it when needed, hand it over, drop it.
- **Agent options that spend someone's account or plan are off by default**, with a plain note about whose account pays.
- **Add a check to `SelfTest.swift`** for anything that can be tested without a window. Where the real thing cannot be triggered on demand, use a stand-in program.
- **Say what you could not test.** The window itself cannot be checked automatically; say what you tried by hand.
- **Comments explain why, in plain words.**

## Pull requests

Keep them to one change. Describe what it does, how you checked it, and what you did not check.
