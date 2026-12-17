# VibeDiff

VibeDiff is a small macOS app for people who let [Claude Code](https://www.claude.com/product/claude-code) write the code and want to review what it did. One window shows the changed files on the left, the changes in the middle, and a terminal with `claude` on the right. The list and the open file follow along while Claude works. There is nothing to refresh.

It only reads your project. You cannot edit, stage or commit in it: ask Claude, or use the terminal. Leaving those out is what keeps it light: it takes between 35 and 140 MB of memory.

![A changed file as one column, next to the list of changes](docs/images/unified-dark.png)

![The same change side by side, in light mode](docs/images/split-light.png)

The terminal pane is hidden in both pictures (⌘J).

VibeDiff is an independent project. It is not made, checked or supported by Anthropic. Claude Code is a separate program that you install yourself.

## What it does

- Lists modified, added, deleted and renamed files, and new files that git does not know yet. Files in `.gitignore` are left out.
- Shows a change in one column, side by side, or within the whole file. Unchanged parts are folded; click a fold to open it.
- Marks the exact words that differ within a changed line.
- Compares with the latest commit, or with the commit from when you opened the project. The second choice still shows Claude's work after Claude has committed it.
- Finds text in the open file and in the whole project.
- Opens your own shell in the project folder and starts `claude` in it. When you quit `claude`, the shell stays.
- Follows the light or dark appearance of macOS. Uses the JetBrains Mono font if it is installed, otherwise the system's own.

## Requirements

- macOS 26 or later on a Mac with Apple silicon
- Apple's Command Line Tools, for `git` and to build the app: `xcode-select --install`. Xcode is not needed.
- Claude Code, if you want it in the terminal pane. Without it the terminal says that the command was not found, and everything else works.

## Build and install

```bash
git clone https://github.com/cuongnm63/VibeDiff.git
cd VibeDiff
make install
```

This builds the app and copies it to `/Applications`. An older VibeDiff there is replaced; if it is running, `make install` stops and asks you to quit it first. The first build also downloads the terminal library.

Other commands: `make run` builds and opens the app without installing it, `make dmg` makes a disk image in `build/`, `make test` runs the tests.

**About the signature.** The app has no Apple developer certificate and is not checked by Apple ("notarized"). A copy you build yourself opens normally on the same Mac. A copy you download, for example as a disk image, is blocked the first time. If you trust where it came from, try to open it once, then go to System Settings, Privacy & Security, and choose Open Anyway. Building it yourself avoids the question.

## How to use it

1. Open a git repository: choose its folder when the app starts, press ⌘O, drop the folder on the app's icon, or run `open -a VibeDiff path/to/project`. Each project gets its own window.
2. Work with `claude` on the right as in any terminal.
3. Press ⌥↓ to go from change to change. After the last change of a file it goes on to the next file.

The first time a project is inside your Desktop, Documents or Downloads folder, macOS asks whether VibeDiff may read it.

The two controls at the top of the window choose how a change is shown and what it is compared with.

### Shortcuts

| Keys | Action |
|---|---|
| ⌥↓ / ⌥↑ | next / previous change, continuing into the next file |
| ⌘] / ⌘[ | next / previous file |
| ⌘1 / ⌘2 / ⌘3 | go to the changes / code / terminal |
| ⌃⌘1 / ⌃⌘2 / ⌃⌘3 | Unified / Split / Full File |
| ⌘B / ⌘J | show or hide the changes / the terminal |
| ⌘F | find in the open file |
| ⌘G / ⇧⌘G | next / previous match |
| ⇧⌘F | search in the project |
| ⌘O | open a folder |
| ⌘W | close the window |
| ⌘C / ⌘A | copy / select all |
| ⌘X / ⌘V | cut / paste; cut works in the two search fields |
| ⌘Z / ⇧⌘Z | undo / redo in the two search fields |
| ⌘M / ⌘H / ⌥⌘H / ⌘Q | minimize / hide / hide other apps / quit |

While the terminal has the keyboard, ⌥↓ and ⌥↑ go to the terminal, because shells and `claude` use them. In the find bar and the search panel, Return goes to the next match or opens the result, and Esc closes them.

A search in the project ignores upper and lower case until you type a capital letter. Find in the open file always ignores it.

## Measured figures

Version 1.0.0 on an 8-core Apple silicon Mac with a Retina display and macOS 27.3, in a window of 1920 x 961 points. "Large file" is a TypeScript file of 10,000 lines (505 KB) with 15% of its lines changed.

| What | Figure |
|---|---|
| Memory after starting, with nothing to show | 35 MB |
| Memory with the large file open | 95 MB, up to 140 MB for a moment while it changes |
| Memory over 30 minutes and 100 different files | 44 to 60 MB between two files, no growth |
| From saving a file to seeing the change | about 0.5 seconds, at most 0.8 |
| Our own drawing code, for the full code pane while scrolling the large file | at most 6 ms; single whole frames in split mode, with the work of macOS, reached 10.5 ms |
| Processor time when nothing happens | 0.01 seconds in two minutes |

These figures are for VibeDiff alone. `claude` is a separate program and needs its own memory. The drawing times were taken in a test program, the rest in the app itself. When its window is hidden, macOS slows the app down and changes can take about 2 seconds to arrive. All figures and how they were measured are in the [design document](docs/superpowers/specs/2026-12-17-vibediff-design.md#measured-results).

## Limits

- Read-only. No editing, staging, committing or code completion.
- One git repository per window. A folder that holds several repositories does not work as one project; open each repository on its own.
- Files over 2 MB and binary files show a short message instead of their content.
- Lines over 2,000 characters are cut on screen and have no colors.
- Syntax colors exist for JavaScript, JSX, TypeScript, TSX, CSS, SCSS and JSON, in files up to 512 KB. Everything else is plain text.
- A project search shows the first 500 results.
- macOS 26 or later and Apple silicon only.

## Privacy

VibeDiff has no account, no statistics, no update check, and no code that connects to the network. It reads your project through local `git` commands that do not change the repository. It remembers the window layout and the list of recent folders on your Mac.

Two things in its window can use the network, neither of them by VibeDiff itself:

- **What runs in the terminal.** `claude` sends your prompts and parts of your code to its provider, as it does in any other terminal.
- **Git, in one rare case.** In a partial clone (`git clone --filter=...`), git downloads a file version that is missing on your Mac when something asks for it. Showing a change can ask for it, and so can a search in the project.

A link in the terminal opens in your browser only when you click it.

## Libraries

| Library | Use | License |
|---|---|---|
| [SwiftTerm](https://github.com/migueldeicaza/SwiftTerm) 1.99.6 | terminal | MIT, with parts from xterm.js, Ghostty and libsixel (MIT) and data tables from Unicode (Unicode License) |
| [tree-sitter](https://github.com/tree-sitter/tree-sitter) 0.27.3 | reading code for syntax colors | MIT, with parts from ICU (Unicode and ICU licenses) |
| Grammars for [JavaScript](https://github.com/tree-sitter/tree-sitter-javascript), [TypeScript](https://github.com/tree-sitter/tree-sitter-typescript), [JSON](https://github.com/tree-sitter/tree-sitter-json), [CSS](https://github.com/tree-sitter/tree-sitter-css) and [SCSS](https://github.com/tree-sitter-grammars/tree-sitter-scss) | the same | MIT |

The license texts are in [LICENSES](LICENSES) and inside the app, under `Contents/Resources`.

## License

VibeDiff is under the [MIT license](LICENSE).
