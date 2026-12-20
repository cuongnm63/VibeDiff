# Groups, Remembered Tabs and the Left Pane Design

Status: **asked for** on 2026-12-20. Items marked *(proposed)* are details Claude chose while writing this down.

## Left pane

- npm Scripts are no list of their own any more: they are below the one that is shown, in 30 % of the height until the divider is moved. Their icon is at the bottom of the strip, above those of the git log and the terminal, and only shows or hides them *(proposed)*. They are shown by default *(proposed)*.
- No name of a file is cut. A list is as wide as its longest name and scrolls sideways; numbers stand right behind names, so that they stay in view.

## Tabs

- Tabs of files are as wide as their names. The bar scrolls.
- At its right end are three symbols for Unified, Split and Full File. The choice between Uncommitted and Since Opened is gone; changes are always those since the latest commit.
- The tabs of files come back with the window, also the one that was shown. Files that are gone are left out, and so are versions of the past and a file that was only passed by *(proposed)*.
- ⌘+ opens a tab of the kind where the keyboard is. Closing and opening blocks moved to ⌥⌘- and ⌥⌘=.
- After the last file is closed, an open pull request is shown.

## Header

The branch is named in full, unless the other buttons would leave the window for it. The lists of projects and branches grow to 760 points with long names.

## Pull requests

- A click on a file opens it in a window over the page, with the list of all files at its left. Lines are commented on there. Files of pull requests have no tabs any more.
- What the user approved left the list for a day; it is back since they asked for that. Their own are listed while they are open, also when they are approved.
- For their own, the user asks others for a review: Add next to the reviewers opens a list of people with boxes and a field that finds them. GitHub gives those who can be assigned, GitLab the members, Bitbucket only who took part in the latest 50 pull requests, as the list of members wants a token that may do more *(proposed)*. The free edition of GitLab keeps one reviewer, which is said. Nobody can be taken off there *(proposed)*.

## Groups of projects

A project can be in one group. Groups are folders in the list of recent projects, from A to Z and above the projects without one, and close with a click. New Group on the welcome page asks for a name and which projects belong to it; Add Folder puts folders into it that were never opened. The same sheet changes a group (`GroupSheet`). The menu of the right button moves a project, changes a group or takes it apart, on the welcome page and in the header. A group without projects is gone. Typing finds names of projects and of groups.

## Pointer

Buttons with a tooltip showed nothing: the tooltip has a tracking area of its own, and ours was added only to views without any.

## Added later the same day

- **Keys:** ⌘1 files, ⌘2 changes, ⌘3 pull requests. Those at the bottom: ⌥1 npm scripts, ⌥2 git log, ⌥3 terminal, each shows and hides. ⇧⌘J stays for the terminal. (First they were ⇧⌘1 to ⇧⌘3, but macOS takes ⇧⌘3 for screenshots.)
- **Window of a commit:** its title is the first line of the message; the rest of it is only in the git log. The symbols for how changes are shown are at the right of the title.
- **Functions in objects**, as in `const api = { load: () => … }` at the top of a file, also in objects inside: their usages are counted by name, as for methods, and ⌘-click on the name lists them. They are gray without usages, unless the object is handed on as a whole (`run(api)`, `<View api={api} />`): whoever gets it may call them.
- **Lines that stay:** up to five first lines of the functions, classes and other named things around the code at the top, outer ones first, with who wrote them. The end of one pushes it out. A click goes there. Also when a fold hides the line itself.
- **Markdown:** a file without changes opens as a page, drawn as the chat draws answers; one with changes opens as its diff. A symbol in the header above the code switches. Find and a jump to a line switch to the text.
- **`.env` files** have colors, line by line: there is no grammar for them. Files that are JSON without its extension, such as `.prettierrc`, count as JSON.
- **Paths:** ⇧⌘C copies the full path; the context menus also have Show in Finder, and those of the lists Copy Relative Path.
- **Opening a folder** took about 120 ms in a debug build with a large project, nearly all of it for making every visible row again. Now only the rows that come or go are made, without constraints: about 10 ms.
- **Pull requests of the project:** only those of the repositories in its remotes are listed and counted on the icon. The service filters (`repo:` on GitHub, `projectPath` on GitLab), so other projects do not use up the 50 places. A project without remotes still lists all of the user's on GitHub.
- **Files of a pull request or a commit:** the list at the left of the window is a folder tree, 300 wide, instead of long paths that were cut to the same beginning.
- **`/resume`:** Claude Code offers it only in its own terminal window, so the app does it: it lists the conversations that Claude Code saved for this folder and account, newest first, by name or first message. The chosen one opens in the chat if that is still empty, else in a tab of its own; one that is open already is shown, never continued twice.
- **Shell scripts** are in the list of scripts, below the packages, and run like them: a double click, a tab with the output, Run, Restart and Stop, and the history in the header. They start in the top folder of the project, as if one typed the path there, through the program in their first line (else bash), so they need not be executable. Node.js is the one chosen for the project. The list is called Scripts now.
- **Shell and YAML colors** come from a small scanner that reads lines, not from a grammar: tree-sitter's for bash alone is several megabytes of C. It can be wrong in rare places, such as quotes inside `"$(…)"`.

## Look of the chat

The conversation was small and gray, and everything in it looked alike. The aim is the look of Claude's own desktop app:

- Text is 14 points with more room between lines, brighter than code; headings have four sizes, and bold is brighter than the text around it.
- A name in a sentence has its own color and a small box. Code has a border and a darker ground, colors also for shell, YAML, `.env` and diffs, and a copy button below the pointer.
- Tables use the normal font, a line below each row, and wrap inside their cells. `NSTextTable` would do this but switches the view to TextKit 1, so the cells are cut into lines when they are rendered, with tab stops for the columns.
- Tool calls in a row are one line, "Ran 3 commands, edited 2 files", with the one that runs and how many failed. It opens to the titles, and each title to its input and result. Agents, plans and questions stay on their own. A command is called what Claude said about it, else by itself without the `cd` in front.
- A thought without any text, which is most of them, is not shown.
- What a tool did is quiet, what it did it to stands out. An opened title shows its input and result in boxes: a command in colors, an edit as the lines it took out and put in, a new file as code.
- While earlier messages are put in, the chat stays at its end: their heights are estimates until they are laid out, and it took the difference for a reader who had scrolled up.
