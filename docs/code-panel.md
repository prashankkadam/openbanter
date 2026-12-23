# The code panel

The panel on the right shows the project the selected conversation is working in. Show or hide it with **⌘E**.

It has three tabs: **Files**, **Changes** and **Browser**. Run and debug live in the Files tab, above and below the open file; they have [their own guide](run-and-debug.md), and so does [the browser](browser.md).

## Files

**The tree.** Every file and folder, hidden ones included (`.venv`, `.git`, `.env` and so on). Only `.DS_Store` is left out. Click a folder's name or its arrow to open it.

**Always current.** The app watches the folder. A file created by the agent, by a command in a terminal, or by another app appears within about a second. There is also a refresh button next to the search box.

**Find a file.** Type part of a name in the box at the top. Matches come from anywhere in the project, best matches first. Bulky folders such as `node_modules` and `.venv` are not searched.

**Reading code.** Line numbers, syntax colours, and find-in-file (⌘F). Long lines scroll sideways. When a reply edits the file you have open, it reloads and keeps your place.

**The bar above the file:**

| Control | What it does |
|---|---|
| Rendered / Source | Switches views, for files that have both |
| Python menu | Shows which Python will run this file. See [environments](run-and-debug.md#the-right-python) |
| Run, Debug | See [Run and debug](run-and-debug.md) |
| Ask about it | Starts a message that names this file (and line, if one is marked) |
| Output panel | Shows or hides the output and debugger panel |
| Reload | Reads the file again from disk |
| Open | Opens the file in its usual app |

## Rendered file kinds

| Kind | What you see |
|---|---|
| Markdown (`.md`, `.markdown`, `.mdx`) | Headings, lists, tables, code blocks, links, pictures. Links to other files in the project open them in the panel. |
| Jupyter notebooks (`.ipynb`) | Text cells, code cells with their run numbers, printed output, charts and pictures, tables, and errors in red. |
| Tables (`.csv`, `.tsv`) | A grid with a sticky header and row numbers. The first 5,000 rows are drawn; Source has every row. |
| Web pages and drawings (`.html`, `.htm`, `.svg`) | The page itself. |
| PDF | A scrolling, searchable view that keeps your page when the file is rebuilt. |
| Pictures, Office files, audio, video | Shown the way Finder's Quick Look shows them. |

Notebooks are shown as they were last saved. Cells cannot be run in the app. Math written in LaTeX is shown as plain text.

Rendering is done by code in the app itself (`Render.swift`), with no downloads and no outside services. Scripts are switched off for Markdown and tables, and allowed for web pages and notebooks, where outputs may need them.

## Changes

Everything not yet committed in the project's git repository: new, changed, deleted and renamed files. Click one to see a coloured diff. The list refreshes after every reply from the agent and whenever files change on disk.

If the folder is not a git repository, the tab says so.
