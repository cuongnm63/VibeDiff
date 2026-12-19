# Sidebar, File Tree and npm Scripts Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:executing-plans to implement this plan task-by-task.

**Goal:** Icons at the left edge for files, changes and npm scripts; scripts run in a panel below the code, with Run/Restart/Stop and a history in the header.

**Architecture:** `VibeDiffCore` gets the compact file tree, the change tree and the package scripts, all read in `ProjectModel`'s refresh loop. AppKit gets one tree list view for three lists, and a `ScriptRunner` per window that owns the running scripts.

**Tech Stack:** Swift, AppKit, SwiftTerm, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-19-sidebar-and-scripts-design.md`

## Global Constraints

Everything in `CLAUDE.md`. No real package manager in tests: a fake `npm` on a fake `PATH`.

## Review Focus

- A script that ignores SIGINT and leaves children: all are gone after Stop, closing and quitting.
- Restart while the old one still ends: the new one starts after it, or the port is still taken.
- A `package.json` that is broken, huge, or has scripts of the wrong type.
- 100,000 files, and a folder with 10,000 entries.
- A pull that adds files without changing the list of changes: the tree follows.

## Tasks

- [ ] **1. Trees in the core**: `FileTree.swift`, `ChangeTree.swift`, `ProjectModel`
- [ ] **2. Package scripts in the core**: `PackageScripts.swift`, `ProjectModel`
- [ ] **3. `TreeListView`, the three lists, `SidebarViewController` with the icons**
- [ ] **4. `ScriptRunner`, `ScriptRun`, `RunPanelViewController` below the code**
- [ ] **5. Header controls, history, menu, closing and quitting**
- [ ] **6. Documents, pictures, measurements, review by a fresh reader, merge**
