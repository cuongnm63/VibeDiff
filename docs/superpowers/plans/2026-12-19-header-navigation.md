# Header Navigation Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Project and branch dropdowns in the header, and a welcome window, all filtered by typing.

**Architecture:** `VibeDiffCore` gets the recent list, the matcher and the branch commands. One AppKit view, `FilterListView`, is shown in a dropdown panel and in the welcome window.

**Tech Stack:** Swift, AppKit, Swift Testing, `/usr/bin/git`.

**Spec:** `docs/superpowers/specs/2026-12-19-header-navigation-design.md`

## Global Constraints

- Everything in `CLAUDE.md`: AppKit only, English, few comments, tests first, no real `claude`, no private data.
- `git switch` is the only command that changes a repository; never with a forcing option.
- No new git process while the app is idle.

## Review Focus

- A branch switch that would overwrite uncommitted work: refused, files byte for byte as before.
- A folder name with accents, also in decomposed form: found by typing without them.
- A recent project on a volume that does not answer: the list opens at once.
- A repository without commits, and a detached HEAD: the header says something true.
- A filter program that exists only on the login shell's `PATH`: the switch works.

## Tasks

- [x] **1. Recent list and matcher** (`Sources/VibeDiffCore/RecentProjects.swift`, `FilterMatch.swift`)
  - `RecentProjects(storage:)`: `entries: [Entry(path, openedAt)]`, `note(_ url:, at:)`, `remove(_ path:)`, `clear()`, `importOnce(_ urls:)`. Limit 50.
  - `FilterMatch.filter(_ rows: [(title, detail)], by: String) -> [FilterMatch(index, titleRanges, detailRanges)]`.
- [x] **2. Branch commands** (`Sources/VibeDiffCore/GitBranches.swift`, `ProjectModel.swift`)
  - `GitClient.head() -> Head` (`.branch(String)`, `.detached(String)`), `branches() -> [Branch(name, isRemote, date)]`, `switchTo(_ branch:, environment:)`.
  - `ProjectModel.head: Head?`, refreshed with the file list, `branches()`, `switchTo(_:)`, `isSwitching`.
- [x] **3. List view and dropdown** (`Sources/VibeDiff/FilterListView.swift`, `DropdownPanel.swift`)
- [x] **4. Header** (`Sources/VibeDiff/ProjectWindowController+Header.swift`, `MainMenu.swift`, `AppDelegate.swift`)
- [x] **5. Welcome window** (`Sources/VibeDiff/WelcomeWindowController.swift`, `AppDelegate.swift`)
- [ ] **6. Documents, pictures, measurements, review by a fresh reader, merge**

Each task: failing tests, code, `make test`, commit.
