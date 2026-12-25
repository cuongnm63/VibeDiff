import AppKit
import VibeDiffCore

enum MainMenu {
    static func make(recent: NSMenu) -> NSMenu {
        let main = build(recent: recent)
        Shortcuts.shared.learn(main)
        NSApplication.shared.windowsMenu = main.items.compactMap(\.submenu).first { $0.title == "Window" }
        return main
    }

    /// With the usual shortcuts; see `Shortcuts`.
    static func build(recent: NSMenu) -> NSMenu {
        let main = NSMenu()
        main.addItem(submenu(appMenu()))
        main.addItem(submenu(fileMenu(recent: recent)))
        main.addItem(submenu(editMenu()))
        main.addItem(submenu(viewMenu()))
        main.addItem(submenu(navigateMenu()))
        main.addItem(submenu(gitMenu()))
        main.addItem(submenu(runMenu()))
        main.addItem(submenu(windowMenu()))
        main.addItem(submenu(helpMenu()))
        return main
    }

    private static func submenu(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem()
        item.submenu = menu
        return item
    }

    /// With Shift in `modifiers` the letter must be a capital: that is what AppKit compares with.
    private static func item(_ title: String, _ action: Selector?, _ key: String = "",
                             _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        if !key.isEmpty { item.keyEquivalentModifierMask = modifiers }
        return item
    }

    private static func appMenu() -> NSMenu {
        let menu = NSMenu(title: "VibeDiff")
        menu.addItem(item("About VibeDiff", #selector(NSApplication.orderFrontStandardAboutPanel(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Keyboard Shortcuts\u{2026}", #selector(AppDelegate.showShortcuts(_:)), ","))
        menu.addItem(item("Project Settings\u{2026}", #selector(ProjectWindowController.showProjectSettings(_:))))
        menu.addItem(item("Full Disk Access\u{2026}", #selector(AppDelegate.askForDiskAccess(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Hide VibeDiff", #selector(NSApplication.hide(_:)), "h"))
        menu.addItem(item("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option]))
        menu.addItem(item("Show All", #selector(NSApplication.unhideAllApplications(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Quit VibeDiff", #selector(NSApplication.terminate(_:)), "q"))
        return menu
    }

    private static func fileMenu(recent: NSMenu) -> NSMenu {
        let menu = NSMenu(title: "File")
        menu.addItem(item("Open\u{2026}", #selector(AppDelegate.openDocument(_:)), "o"))
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recent
        menu.addItem(recentItem)
        menu.addItem(item("Go to File or Folder\u{2026}", #selector(ProjectWindowController.goToFile(_:)), "N", [.command, .shift]))
        menu.addItem(item("Switch Project\u{2026}", #selector(ProjectWindowController.switchProject(_:)), arrow(NSF1FunctionKey), []))
        menu.addItem(hidden(item("Switch Project\u{2026}", #selector(ProjectWindowController.switchProject(_:)), "p", [.control, .command])))
        menu.addItem(.separator())
        menu.addItem(item("New Tab", #selector(ProjectWindowController.newTab(_:)), "="))
        // The plus of a keyboard where it needs Shift.
        menu.addItem(hidden(item("New Tab", #selector(ProjectWindowController.newTab(_:)), "+", [.command, .shift])))
        menu.addItem(item("New Chat", #selector(ProjectWindowController.newChat(_:)), "t"))
        menu.addItem(item("New Terminal", #selector(ProjectWindowController.newTerminal(_:)), "T", [.command, .shift]))
        menu.addItem(item("Continue Last Conversation", #selector(ProjectWindowController.continueLastConversation(_:))))
        menu.addItem(item("Claude Account\u{2026}", #selector(ProjectWindowController.showAccounts(_:))))
        menu.addItem(.separator())
        // Windows without tabs leave it to the application, which closes them.
        menu.addItem(item("Close Tab", #selector(ProjectWindowController.closeTab(_:)), "W", [.command, .shift]))
        menu.addItem(item("Close Window", #selector(NSWindow.performClose(_:))))
        return menu
    }

    private static func editMenu() -> NSMenu {
        let menu = NSMenu(title: "Edit")
        // Selectors of the window, which asks the undo manager of the view that has the keyboard.
        menu.addItem(item("Undo", Selector(("undo:")), "z"))
        menu.addItem(item("Redo", Selector(("redo:")), "Z", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Cut", #selector(NSText.cut(_:)), "x"))
        menu.addItem(item("Copy", #selector(NSText.copy(_:)), "c"))
        menu.addItem(item("Copy File Path", #selector(ProjectWindowController.copyFilePath(_:)), "C", [.command, .shift]))
        menu.addItem(item("Paste", #selector(NSText.paste(_:)), "v"))
        menu.addItem(item("Select All", #selector(NSText.selectAll(_:)), "a"))
        menu.addItem(item("Duplicate Line", #selector(CodeView.duplicateLines(_:)), "d"))
        menu.addItem(item("Toggle Comment", #selector(CodeView.toggleComment(_:)), "/"))
        // Windows without code leave it to the application, which closes them.
        menu.addItem(item("Extend Selection", #selector(CodeView.extendSelection(_:)), "w"))
        menu.addItem(item("Shrink Selection", #selector(CodeView.shrinkSelection(_:)), "w", [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Send Selection to Claude", #selector(ProjectWindowController.sendSelectionToClaude(_:)), "k", [.command, .option]))
        menu.addItem(item("Add Selection or File to Claude", #selector(ProjectWindowController.addFileToClaude(_:)), "s"))
        menu.addItem(.separator())
        menu.addItem(item("Find in File\u{2026}", #selector(ProjectWindowController.showFindBar(_:)), "f"))
        menu.addItem(item("Find Next", #selector(ProjectWindowController.findNextMatch(_:)), "g"))
        menu.addItem(item("Find Previous", #selector(ProjectWindowController.findPreviousMatch(_:)), "G", [.command, .shift]))
        menu.addItem(item("Find in Files\u{2026}", #selector(ProjectWindowController.showSearchPanel(_:)), "F", [.command, .shift]))
        return menu
    }

    private static func viewMenu() -> NSMenu {
        let menu = NSMenu(title: "View")
        menu.addItem(item("Toggle Left Pane", #selector(ProjectWindowController.toggleChanges(_:)), "b"))
        menu.addItem(item("Toggle Chat", #selector(ProjectWindowController.toggleSidePane(_:)), "j"))
        menu.addItem(item("Toggle Panel Below the Code", #selector(ProjectWindowController.togglePanel(_:)), "j", [.command, .option]))
        menu.addItem(item("Toggle Terminal", #selector(ProjectWindowController.toggleTerminal(_:)), "J", [.command, .shift]))
        menu.addItem(.separator())
        for (index, mode) in DiffMode.allCases.enumerated() {
            let choice = item(mode.title, #selector(ProjectWindowController.chooseMode(_:)), String(index + 1), [.control, .command])
            choice.tag = index
            menu.addItem(choice)
        }
        menu.addItem(.separator())
        menu.addItem(item("Collapse Block", #selector(ProjectWindowController.collapseBlock(_:)), "-", [.command, .option]))
        menu.addItem(item("Expand Block", #selector(ProjectWindowController.expandBlock(_:)), "=", [.command, .option]))
        menu.addItem(item("Collapse All Functions", #selector(ProjectWindowController.collapseAllBlocks(_:)), "_", [.command, .option, .shift]))
        menu.addItem(item("Expand All", #selector(ProjectWindowController.expandAllBlocks(_:)), "+", [.command, .option, .shift]))
        return menu
    }

    /// A second shortcut for the item above.
    private static func hidden(_ item: NSMenuItem) -> NSMenuItem {
        item.isHidden = true
        item.allowsKeyEquivalentWhenHidden = true
        return item
    }

    private static func arrow(_ code: Int) -> String { String(Character(UnicodeScalar(code)!)) }

    private static func navigateMenu() -> NSMenu {
        let menu = NSMenu(title: "Navigate")
        menu.addItem(item("Next Change", #selector(ProjectWindowController.nextChange(_:)), arrow(NSDownArrowFunctionKey), .option))
        menu.addItem(item("Previous Change", #selector(ProjectWindowController.previousChange(_:)), arrow(NSUpArrowFunctionKey), .option))
        menu.addItem(item("Next File", #selector(ProjectWindowController.nextFile(_:)), "]"))
        menu.addItem(item("Previous File", #selector(ProjectWindowController.previousFile(_:)), "["))
        menu.addItem(item("Back", #selector(ProjectWindowController.goBack(_:)), arrow(NSLeftArrowFunctionKey), [.command, .option]))
        menu.addItem(item("Forward", #selector(ProjectWindowController.goForward(_:)), arrow(NSRightArrowFunctionKey), [.command, .option]))
        menu.addItem(.separator())
        menu.addItem(item("Show Files", #selector(ProjectWindowController.showFiles(_:)), "1"))
        menu.addItem(item("Show Changes", #selector(ProjectWindowController.showChanges(_:)), "2"))
        menu.addItem(item("Show Pull Requests", #selector(ProjectWindowController.showReviews(_:)), "3"))
        menu.addItem(item("Show Issues", #selector(ProjectWindowController.showIssues(_:)), "4"))
        menu.addItem(item("Scripts", #selector(ProjectWindowController.toggleScriptList(_:)), "1", .option))
        menu.addItem(item("Git Log", #selector(ProjectWindowController.toggleGitLog(_:)), "2", .option))
        menu.addItem(item("Terminal", #selector(ProjectWindowController.toggleTerminal(_:)), "3", .option))
        menu.addItem(item("Show Code", #selector(ProjectWindowController.showCode(_:)), "7"))
        menu.addItem(item("Show Chat", #selector(ProjectWindowController.showSidePane(_:)), "8"))
        menu.addItem(.separator())
        menu.addItem(item("Next Tab", #selector(ProjectWindowController.nextTab(_:)), "}", [.command, .shift]))
        menu.addItem(item("Previous Tab", #selector(ProjectWindowController.previousTab(_:)), "{", [.command, .shift]))
        return menu
    }

    private static func gitMenu() -> NSMenu {
        let menu = NSMenu(title: "Git")
        menu.addItem(item("Branches\u{2026}", #selector(ProjectWindowController.switchBranch(_:)), arrow(NSF2FunctionKey), []))
        menu.addItem(hidden(item("Branches\u{2026}", #selector(ProjectWindowController.switchBranch(_:)), "b", [.control, .command])))
        menu.addItem(.separator())
        menu.addItem(item("Show File History", #selector(ProjectWindowController.showFileHistory(_:))))
        menu.addItem(item("Show History for Selection", #selector(ProjectWindowController.showSelectionHistory(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Commit\u{2026}", #selector(ProjectWindowController.openCommit(_:)), "k"))
        menu.addItem(item("Add to Git", #selector(ProjectWindowController.addSelectedFiles(_:))))
        menu.addItem(item("Revert File\u{2026}", #selector(ProjectWindowController.revertFile(_:)), "r"))
        menu.addItem(item("Revert Files\u{2026}", #selector(ProjectWindowController.revertFiles(_:)), "R", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Pull\u{2026}", #selector(ProjectWindowController.pull(_:)), "P", [.command, .shift]))
        menu.addItem(item("Fetch", #selector(ProjectWindowController.fetchRemotes(_:))))
        menu.addItem(item("Push\u{2026}", #selector(ProjectWindowController.pushBranch(_:)), "K", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("New Branch\u{2026}", #selector(ProjectWindowController.newBranch(_:)), "n", [.command, .option]))
        menu.addItem(item("Stash Changes\u{2026}", #selector(ProjectWindowController.stashChanges(_:))))
        menu.addItem(item("Stashes\u{2026}", #selector(ProjectWindowController.showStashes(_:))))
        menu.addItem(item("Undo Last Commit\u{2026}", #selector(ProjectWindowController.undoCommit(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Submodules\u{2026}", #selector(ProjectWindowController.showSubmodules(_:))))
        menu.addItem(item("Update Submodules", #selector(ProjectWindowController.updateSubmodules(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Continue Merge", #selector(ProjectWindowController.continueGitOperation(_:))))
        menu.addItem(item("Abort Merge\u{2026}", #selector(ProjectWindowController.abortGitOperation(_:))))
        return menu
    }

    private static func runMenu() -> NSMenu {
        let menu = NSMenu(title: "Run")
        menu.addItem(item("Run Script", #selector(ProjectWindowController.runScript(_:)), "r", [.command, .option]))
        menu.addItem(item("Stop Script", #selector(ProjectWindowController.stopScript(_:)), "R", [.command, .option, .shift]))
        menu.addItem(item("Scripts Used Before\u{2026}", #selector(ProjectWindowController.chooseScript(_:)), "r", [.control, .command]))
        menu.addItem(.separator())
        menu.addItem(item("Node.js Version\u{2026}", #selector(ProjectWindowController.chooseNode(_:))))
        menu.addItem(item("Ask to Install Packages After Switching Branches", #selector(ProjectWindowController.toggleInstallQuestion(_:))))
        return menu
    }

    private static func helpMenu() -> NSMenu {
        let menu = NSMenu(title: "Help")
        menu.addItem(item("Tutorial", #selector(AppDelegate.showTutorial(_:))))
        return menu
    }

    private static func windowMenu() -> NSMenu {
        let menu = NSMenu(title: "Window")
        menu.addItem(item("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m"))
        menu.addItem(item("Zoom", #selector(NSWindow.performZoom(_:))))
        menu.addItem(.separator())
        menu.addItem(item("Welcome to VibeDiff", #selector(AppDelegate.showWelcome(_:)), "!", [.command, .shift]))
        menu.addItem(.separator())
        menu.addItem(item("Bring All to Front", #selector(NSApplication.arrangeInFront(_:))))
        return menu
    }
}
