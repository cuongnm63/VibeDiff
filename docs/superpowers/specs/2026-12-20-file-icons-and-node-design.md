# File Icons, Node.js Versions and a Shorter Change List Design

Status: **asked for** on 2026-12-20. Items marked *(proposed)* are details Claude chose while writing this down.

## Icons

Files and folders get the icons and the rules of [Atom Material Icons](https://plugins.jetbrains.com/plugin/10044-atom-material-icons) (MIT): in the trees, the tabs, Go to File, the switcher, Find in Files, the chat's chips and the files of commits and pull requests. The whole pack is in the app, about 2 MB, not only React and Node.js *(proposed)*: leaving out the rest would not have saved anything that matters. Two things differ from the plugin *(proposed)*: names such as `cart.service.ts` are not taken for Angular or Nest, for which the plugin has switches, and a file of an unknown type gets the plain text icon.

The rules are 2,100 regular expressions. `Resources/pack-file-icons.py` writes out the names and endings they stand for, so only 160 are left to try. An icon is unpacked and drawn when it is first on screen.

## Git log

A click on a file at the right opens the window of the commit at that file, as a double click on the commit does, no longer a tab. The arrow keys in that list open nothing.

## Changes

Only what was added, modified, renamed or deleted, and conflicts. Files that git does not know yet are left out, and so is everything in `.idea` and `.vscode`. The title says how many unversioned files there are, and a click lists them *(proposed)*: what Claude Code creates is new to git, and would otherwise be missed. The choice is kept for each project. Revert Files lists the same files.

## Node.js

The button next to the script lists: From `.nvmrc`, every installed version, and that of the shell. A choice is kept for the branch that is checked out. A branch without one uses, in this order: what was chosen with Use for All Branches, the file, what was chosen last. `.nvmrc` is looked for from the folder of the package up to the repository, as nvm does, and `.node-version` as well *(proposed)*. Aliases such as `lts/*` are read from nvm's files.

Only folders are read; nvm, fnm, Volta, asdf and mise are never run, and nothing is installed. When a version is missing, the script does not start and says which one it needs. Terminals and git hooks keep the Node.js of the shell.
