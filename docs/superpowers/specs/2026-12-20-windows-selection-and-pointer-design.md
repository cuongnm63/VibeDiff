# Windows, Growing Selection and Pointer Design

Status: **asked for** on 2026-12-20. Items marked *(proposed)* are details Claude chose while writing this down.

## Windows

- `OpenProjects` holds the folders that have a window, the one used last at the end. They are opened again at launch, each with its own frame; folders that are gone are forgotten. Tabs, chats and terminals are not restored.
- After the last project window is closed the welcome window comes. Closing that quits, without a question.
- ⌘Q always asks, except while the Mac logs out or restarts and nothing works *(proposed)*. The red button of a window asks only, as before, while something works in it.

## Growing selection

⌘W in the code selects the word at the caret, then what the syntax tree has around it: what is between brackets or quotes, the brackets, the expression, the statement, the function, the function around that, the file. ⌥⌘W takes back one step *(proposed)*. Folds that hide an end of it open. In a file without a syntax it goes from the word to the line and the file. ⇧⌘W closes tabs now, and Close Window lost its key. Where no project is shown, such as the welcome window, ⌘W still closes.

## Pointer

- Every button that is only a symbol has a quiet background below the pointer.
- In the lists of the header no row is marked before the pointer or a key goes there; Return still goes to the first other entry. On a branch a panel beside the list shows what can be done, after 0.15 s; it closes 0.35 s after the pointer left both. A click on a branch shows it at once and switches nothing.
- In npm Scripts one click selects and two run.
- ⌘-click on the cross of a tab keeps that one and closes the others. Chats, terminals and scripts that still work stay *(proposed)*.

## Skills in the chat

Claude Code lists only what is in the config folder of the chat's account and in the project. A skill of another account is shown below these with its name, read from the folders alone, and cannot be chosen. Skills that were added while a chat runs come with its next turn.
