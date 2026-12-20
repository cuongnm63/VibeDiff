# File Tabs, ⌘W and Go to File Design

Status: **asked for** on 2026-12-19. Items marked *(proposed)* are details Claude chose while writing this down.

## Why

Terminals, scripts and chats have tabs; the code does not, so going back to a file means finding it in a list again. There is no way to open a file by its name, and ⌘W closes the whole window.

## What it does

**Tabs above the code**
- A file that is chosen with a click, from a search, from the chat or by its name opens in a tab, or comes forward if it has one. Two files of the same name show their folders too.
- Walking through files with the keyboard (↑ ↓ in a list, ⌘], ⌥↓) and the first file that a window shows by itself use one passing tab, its name in italics, instead of one tab per file. A double click on it, or a click on the file, keeps it. *(proposed)*
- A tab remembers where its file was scrolled to and which folds were open. *(proposed)*
- A kept file stays open when it leaves the changes, for example after a commit, and then shows as a whole. A passing one goes with its change, as before. *(proposed)*
- At most 30 tabs; the one that was not looked at for longest goes. *(proposed)*
- "+" opens Go to File.

*(Since 2026-12-20 this is ⇧⌘W, and Close Window has no key: ⌘W grows the selection.)* **⌘W** closes the tab where the keyboard is: the chat, the terminal or script, otherwise the file. It never closes the window; that is ⇧⌘W. Where there is nothing to close it beeps. *(proposed)*
- A chat in which Claude works, a terminal with a running command and a script that runs ask first, also when closed with ×.
- ⇧⌘] and ⇧⌘[ change the tab in the same place. Until now they changed the chat. *(proposed)*

**Go to File, ⇧⌘N:** one input field in the middle of the window. Results show below it while typing: every file of the project that git does not ignore.
- Each typed word must be in the path. Names that begin with it come first, then names that contain it, then folders; last, names that have its letters in this order (`crtst` finds `cart.test.ts`). Case and accents do not count. *(proposed)*
- `cart.ts:42` goes to the line. *(proposed)*
- ↑ ↓ choose, Return opens, Esc or a click elsewhere closes.

**File colors**, asked for while this was built: those of WebStorm's new interface, read from IntelliJ's public color schemes.

| State | Light | Dark |
|---|---|---|
| changed, renamed | `0033B3` | `70AEFF` |
| added to git | `067D17` | `73BD79` |
| new, not added yet | `B23247` | `E88F89` |
| deleted | `6C707E` | `6F737A` |
| in conflict | `DE1B2E` | `DE6A66` |

Names have them in Files, Changes, the tabs and Go to File; folders with changes in Files are blue.

## Not included

Tabs that come back after the window was closed, moving tabs by dragging, splitting the code pane.

## How

- The model's selection stays the one truth. `FileTabsViewController` follows it and holds only paths and places, so 30 tabs cost no memory worth naming; a file is read again when its tab is shown.
- `ProjectModel.keepsSelection` says whether the file was chosen or passed by.
- `FileTree` searches its block of bytes away from the main thread; the list is read when the field opens and dropped when it closes.
- `FloatingPanel` is what Go to File and the project search share: the field, the box, and where the keyboard goes back to.
