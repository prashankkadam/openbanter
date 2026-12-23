# The browser

The code panel has a third tab, **Browser**: a web browser inside the app, beside your conversation. You can use it by hand, and the assistant can look at it and operate it.

## Using it yourself

Type in the address bar and press Return:

| You type | It opens |
|---|---|
| `localhost:3000` | A site running on your Mac |
| `example.com` | A site on the web |
| `index.html` or `site/index.html` | A file in the conversation's folder |
| `/full/path/page.html` | A file anywhere |

- **Back, forward, reload** are at the left.
- **Auto-reload** (the circular arrows) reloads a page served from your Mac whenever files in the project change. Turn it off if your development server already reloads the page itself.
- **The warning triangle** shows how many errors the page has raised. Click it to see everything the page wrote to its console.

## Letting the assistant use it

Ask in plain words, typed or spoken:

- "Open localhost 3000 and tell me if anything looks broken."
- "Make the header bigger and the button orange." It edits the code, the page reloads, and it looks at the result before saying it is done.
- "Sign up with a test email and tell me what happens."
- "Why is the page blank?" It reads the page's errors.

You watch it happen in the tab. The assistant can:

| It can | How it sees or does it |
|---|---|
| Open, reload, go back and forward | |
| Look at the page | Takes a picture of it and looks at the picture. Needs a model that can see pictures. |
| Read the page | The words on it, its HTML, and a list of what can be clicked or typed into |
| Click, type, press keys | By the visible words ("the Sign in button") or by a CSS selector |
| Read errors | Everything the page logged, and errors it raised |
| Run code in the page | JavaScript, for anything else |

This is on by default. Turn it off in Settings → Assistants ("Let the assistant operate the debugger and browser").

## How it works

The assistant runs a small command, `ob`, in its shell: `ob browser open localhost:3000`, `ob browser screenshot`, `ob browser click "text=Sign in"`. The app writes that command to `~/.openbanter/bin/ob` each time it starts and tells the assistant it exists. The command talks to the app over a connection that exists only on your Mac and needs a pass the app generates at each start. Run `~/.openbanter/bin/ob help` to see every command; you can use it yourself too.

## Limits

- It behaves like Safari, because it is built on the same engine. A site that only breaks in Chrome will not show the problem here.
- A page's pop-up alerts are noted in the console and dismissed, so they cannot block the assistant.
- Clicks and typing are done from inside the page. A few sites that guard against that may not respond.
- It does not show an automation script (Playwright, Selenium) running; those drive their own browser.
- Each step the assistant takes is a few seconds.

### Honest answers

If the assistant asks to click, type into or wait for something that is not on the page, it is told "nothing matches" and never "clicked". If a page fails to load, it is told which address failed and why, without the name of the page that was showing before.
