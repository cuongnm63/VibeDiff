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
- What the user approved leaves the list. When they are asked again, it is back under Waiting *(proposed)*. Their own pull requests stay, as somebody has to merge them.

## Groups of projects

A project can be in one group. Groups are folders in the list of recent projects, from A to Z and above the projects without one, and close with a click. New Group on the welcome page asks for a name and which projects belong to it; Add Folder puts folders into it that were never opened. The same sheet changes a group (`GroupSheet`). The menu of the right button moves a project, changes a group or takes it apart, on the welcome page and in the header. A group without projects is gone. Typing finds names of projects and of groups.

## Pointer

Buttons with a tooltip showed nothing: the tooltip has a tracking area of its own, and ours was added only to views without any.
