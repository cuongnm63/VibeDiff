# Open File, Selection, Folding and Usages Design

Status: **asked for** on 2026-12-19: Claude should know the open file when a chat begins, a selection gets a button that sends it to Claude, functions open and close as in WebStorm, and a small hint in the editor shows who calls a function. Items marked *(proposed)* are details Claude chose while writing this down.

## The open file goes to the chat

Above the message stands a chip with the name of the file in the middle of the window. Every message says which file that is, in the tags that Claude Code's own editor extensions use (`<ide_opened_file>`), after the user's words. Claude gets the path, not the text: it reads the file itself when it matters.
- × on the chip leaves the file out until another one is opened. *(proposed)*
- The message in the chat shows the names of what went with it below it. Continued conversations show the user's words only.
- A slash command goes alone: what follows its name is its argument. *(proposed)*

## Selected code goes to the chat

After selecting code, a button "Send to Claude" floats at the end of the selection; ⌥⌘K and Edit > Send Selection to Claude do the same. It adds a chip such as `cart.ts:12-18` to the message and puts the keyboard there. The next message takes the code along (`<ide_selection>`), with its path and lines, then the chip is gone.
- Old and new lines selected together read as a diff, with `+` and `-`. Only old lines: the message says that they are from the version before the changes. *(proposed)*
- At most 20,000 characters. *(proposed)*

## More files go to the chat

Right-click a file in Files or Changes, or in the code, and choose Add to Claude: it becomes a chip, and so does the next one. The message then says that it refers to these files, by their paths. They go with one message, as selected code does. The keyboard stays in the list, so that several can be added one after the other; many chips take more rows.

## Functions open and close

An arrow in the gutter at every block of more than one line: functions, classes, objects, JSX elements, `if` and loops, CSS rules, JSON objects. A closed block shows "⋯ 12 lines" and its last line; "changed" is added when it hides a change.
- ⌘- and ⌘= close and open the block around the line that was clicked last, ⇧⌘- closes all functions, ⇧⌘= opens everything.
- Closed blocks stay closed when the file changes, in all three modes, and while the file has a tab.
- What has to be seen opens its block: the next change (⌥↓), a match of a search, a line that a link names.
- Copying or sending a closed block takes the hidden lines along.
- This comes on top of the folds of unchanged lines, which stay as they are.

How: the syntax tree that colors the code also gives the blocks (`CodeOutline`). `CollapsedRows` takes the hidden rows out of those of the diff and knows where each row was; whatever counts rows with everything open goes through it.

## The caret

The code is read-only and still has a caret *(asked for on 2026-12-20)*: the system's own (`NSTextInsertionIndicator`), seen while the code has the keyboard. ← → move by letters, with ⌥ by words, with ⌘ to the ends of the line; ↑ ↓ by lines, keeping the column; Page Up and Page Down by pages; Home, End and ⌘↑ ⌘↓ to the ends of the file; ⇧ selects. The view follows it. Folds have no text, so it steps over them, and in split mode it walks one half. *(proposed)*

A new file has it at the first change, or at the line that was asked for, and the keys for changes take it along unless something is selected. After an edit on disk and in another mode it stays with its line.

## Who uses a function

Above the first line of every function, class, method, interface, type or enum that is used somewhere stands "3 usages", in small grey text as WebStorm's code vision. What is not used has nothing above it. (At first the number stood after every such line, then only above the clicked one; on 2026-12-20 it was asked to show always, where there is one.) When the numbers arrive or change, the text at the top of the pane stays where it is. After an edit a function keeps its number until the new one is known, so lines do not jump. A click on the number lists the places: the line, the function it is in, the file. A click on one opens it.

How: there is no index that is kept, because it would cost memory and has to follow every edit. `git grep -l` names the files that have one of the names of the open file, which takes a fraction of a second; those files are parsed one after the other in the background and forgotten. A file counts when it imports the name from this file, also under another name, through `import * as`, an alias such as `@/cart`, or a file that passes it on. The search runs when a file is opened and, at least a second later, after files changed.

Limits, on purpose:
- JavaScript and TypeScript only, as with the colors.
- Methods are found by name alone, on any object: there is no type inference. Their number has a `~`.
- A default export that is imported under another name, names made available without an import, and uses through `obj[name]` are not found. A local variable with the same name in the same file counts.
- Names in more than 2,000 files are counted in the first 2,000, shown as "812+".
