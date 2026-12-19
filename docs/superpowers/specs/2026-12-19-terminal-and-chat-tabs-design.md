# Terminal Tabs and Chat Tabs Design

Status: asked for by the user on 2026-12-19. Items marked *(proposed)* are details Claude chose.

## Why

The terminal shared the right pane with the chat, so only one of them was visible, and there was one of each. A terminal belongs with the scripts below the code, and more than one conversation with Claude should be open at a time.

```
┌──┬────────────┬────────────────────────┬──────────────────────┐
│📁│ npm ②      │ src/cart.ts            │ Fix the cart × │ New Chat × │ + │
│± │  ● dev     │  diff …                │                      │
│⬢②│    build   ├────────────────────────┤                      │
│  │    test    │ Terminal × │ ● dev × │ + │                   │
│>_│            │ $                      │ Write to Claude …    │
└──┴────────────┴────────────────────────┴──────────────────────┘
```

## What it does

**Panel below the code**: terminals and scripts share one row of tabs, in the order they were opened. "+" opens another terminal. × closes a tab; a terminal with a running command asks first *(proposed)*. Closing the last tab hides the panel. ⌥⌘J hides and shows it while everything in it goes on.

**Terminal icon**, at the bottom of the left bar: shows the terminal, or hides it when it is shown. While a script is shown it changes to the terminal *(proposed)*. A shell starts the first time its terminal is shown. The next window opens with a terminal if one was visible last *(proposed)*.

**Chats**: the right pane holds only chats. Each tab is a conversation with its own `claude`, which starts when the tab is first shown. "+" or ⌘T opens another. *(The rest proposed:)* The title is the beginning of the first message. A dot shows that Claude works (green), waits for an answer (orange) or has a problem (red). Closing a tab where Claude works asks first. Closing the last one leaves a new chat.

**Continue Last Conversation** uses the shown chat if it has no messages yet, else a new tab. It never takes a conversation that another tab or window has open, because two processes would write the same one, and it waits until a chat that was just closed has ended.

**Scripts in the header**: the dropdown lists the scripts used before in this project. Choosing one runs it; one that is running is only shown. A number on the npm icon and on the header's button says how many are running.

**Closing a window, quitting and switching the branch** look at every chat and every terminal, not just the visible ones.

## Not included

Restoring tabs in the next window, moving tabs, splitting the panel, renaming.

## Approaches

| Choice | Result |
|---|---|
| One `claude` for all tabs, resumed on each change of tab | Less memory, but only one tab could work at a time |
| **One `claude` per tab** | **Chosen.** Tabs work side by side. Each takes about 150 to 170 MB, outside the app, which is why a tab starts one only when it is shown |
| Two rows of tabs, for terminals and for scripts | Takes height from the code |
| **One row** | **Chosen by the user**, who wanted the tabs as they were with a "+" |
