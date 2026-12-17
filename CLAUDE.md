# VibeDiff

A macOS app that shows the changes Claude Code makes in a git repository: changed files on the left, a read-only diff in the middle, a terminal running `claude` on the right. It exists to use little RAM. The design and its reasons are in `docs/superpowers/specs/`.

## Commands

| Command | What it does |
|---|---|
| `make build` | debug build |
| `make test FILTER=GitClientTests` | one suite, or one test by name |
| `make test` | all tests |
| `make app`, `make run` | release app in `build/`, and open it |
| `make install`, `make dmg` | copy to /Applications, and make a disk image |
| `make icon` | draw `Resources/AppIcon.icns` again after a change to `Resources/make-icon.swift` |

Run `make test` before every commit. `Tests/VibeDiffTests/RealRepoChecks.swift` holds measurements on a real repository; they run only with `VIBEDIFF_CHECK_REPO=<path>`, best in release (`swift test -c release`, with the flags from the Makefile).

## Structure

- `Sources/VibeDiffCore`: no UI. Git commands, diff rows, syntax trees, search, file watching, and `ProjectModel`, the state of one window.
- `Sources/VibeDiff`: AppKit. `ProjectWindowController` joins the three panes, `CodeView` draws the code, `TerminalViewController` runs the shell, `MainMenu` holds all shortcuts.
- `Sources/CTreeSitter`: copied C sources of tree-sitter and the grammars. Do not edit them; versions are in `VERSIONS.md`.
- Flow: a file event, about 0.3 s of grouping, git in the background, `ProjectModel`, then the panes.

## Constraints

**Build**
- macOS 26 and arm64. Everything must build and pass its tests with Command Line Tools alone: no Xcode project, no Metal shaders.
- No SwiftUI `@State`: its macro ships only with Xcode. The app is pure AppKit.
- No `Bundle.module`: it looks in the wrong place in a hand-made `.app`. Use `.embedInCode`.
- Pin exact library versions. A new library needs its license text in `LICENSES/`, which is copied into the app.

**Git**
- Always `/usr/bin/git` with `GIT_OPTIONAL_LOCKS=0`, run at the repository root, so the app never blocks Claude's own git commands.
- `diff` always gets `--no-color --no-ext-diff --no-textconv`, so it never starts an outside program set up as diff or text converter.
- Run `git diff` on a copy of the index (`runOnIndexCopy`): it can write the index even without optional locks, and the file watcher would then react to our own reads. Copy the bytes, not an APFS clone, which is reported as a change of the original. Keep the original's times, or git misses edits made in the same second.

**Drawing**
- `CTLineDraw` takes the context's color only if the text has `kCTForegroundColorFromContextAttributeName`. Without it the text is black.
- In `draw`, fill `bounds`, not `dirtyRect`: the dirty area can be the whole pane, and the view then keeps a bitmap of that size (17 MB on a large window).
- Only visible lines are laid out. Check new colors in light and dark.

**Limits**
- App RAM at most 150 MB, a saved file on screen within 1 second, at most 8 ms of drawing per frame in a 10,000-line file, about 0% CPU when idle. Measure after a change to drawing, loading or watching, with the window visible: macOS slows hidden apps down.
- Files over 2 MB and binary files show a message. Lines over 2,000 characters are cut and not colored.

**Style**
- Everything is in English: code, comments, documents, commit messages and interface text.
- Few comments, one short line each, only where the code does not show the reason.
- Tests first, with Swift Testing (`import Testing`), on temporary repositories with invented content.
- The repository is public: no private project names, local paths or personal data.
