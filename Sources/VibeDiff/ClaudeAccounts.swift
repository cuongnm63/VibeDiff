import Foundation
import VibeDiffCore

extension SettingsDatabase: KeyValueStorage {
    /// `~/Library/Application Support/VibeDiff/VibeDiff.db`. The first time it takes over what earlier versions kept in `defaults`.
    static func shared(at url: URL = .applicationSupportDirectory.appending(path: "VibeDiff/VibeDiff.db"), importing defaults: UserDefaults = .standard) -> KeyValueStorage {
        guard let database = try? SettingsDatabase(at: url) else { return defaults }
        if database.isNew {
            for (key, value) in defaults.dictionaryRepresentation() where key.hasPrefix("VibeDiff.") { database.write(value, key) }
        }
        return database
    }
}

/// The accounts that were added, and which of them each project uses. Without one, a project uses what the shell has.
final class ClaudeAccounts {
    static let changed = Notification.Name("VibeDiff.ClaudeAccounts.changed")
    static let defaultName = "Default"
    static let mainName = "Main"
    private static let key = "VibeDiff.accounts"
    private static let removedKey = "VibeDiff.removedAccounts"
    private let storage: KeyValueStorage
    var home = NSHomeDirectory()

    init(storage: KeyValueStorage) { self.storage = storage }

    private(set) var all: [ClaudeAccount] {
        get {
            ((storage.read(Self.key) as? [[String: String]]) ?? []).compactMap { value in
                guard let id = value["id"], let name = value["name"], let folder = value["folder"] else { return nil }
                return ClaudeAccount(id: id, name: name, folder: folder)
            }
        }
        set {
            storage.write(newValue.map { ["id": $0.id, "name": $0.name, "folder": $0.folder] }, Self.key)
            NotificationCenter.default.post(name: Self.changed, object: storage)
        }
    }

    func chosen(for project: ProjectStore) -> ClaudeAccount? {
        guard let id = project.account else { return nil }
        return all.first { $0.id == id }
    }

    /// A name that can be given; `renamed` may keep its own.
    func accepts(_ name: String, for renamed: ClaudeAccount? = nil) -> Bool {
        let taken = [Self.defaultName] + all.filter { $0.id != renamed?.id }.map(\.name)
        return !name.isEmpty && !taken.contains { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }
    }

    /// Where an account of this name would be kept: never in the folder of another one.
    func folder(for name: String) -> String {
        let first = ClaudeAccount.folder(named: name, home: home), taken = Set(all.map(\.folder))
        var folder = first, count = 2
        while taken.contains(folder) {
            folder = "\(first)-\(count)"
            count += 1
        }
        return folder
    }

    func add(_ name: String) -> ClaudeAccount {
        let account = ClaudeAccount(id: UUID().uuidString, name: name, folder: folder(for: name))
        all.append(account)
        removed.remove(account.folder)
        return account
    }

    /// Folders of accounts that were removed here, which are not found again.
    private var removed: Set<String> {
        get { Set((storage.read(Self.removedKey) as? [String]) ?? []) }
        set { storage.write(newValue.sorted(), Self.removedKey) }
    }

    /// Takes over the config folders that Claude Code already uses in the terminal, such as `~/.claude-work`.
    func find() {
        let manager = FileManager.default, known = Set(all.map(\.folder)).union(removed)
        for name in ((try? manager.contentsOfDirectory(atPath: home)) ?? []).sorted() where name.hasPrefix(".claude-") || name == ".claude" {
            let folder = home + "/" + name
            // Claude Code writes it into every config folder at its first start.
            guard !known.contains(folder), manager.fileExists(atPath: folder + "/.claude.json") else { continue }
            // Named in `CLAUDE_CONFIG_DIR`, the usual folder has a login of its own too, apart from the one without that variable.
            if name == ".claude" {
                all.insert(ClaudeAccount(id: UUID().uuidString, name: accepts(Self.mainName) ? Self.mainName : name, folder: folder), at: 0)
                continue
            }
            let title = name.dropFirst(".claude-".count).split { "-_".contains($0) }.map { $0.prefix(1).uppercased() + $0.dropFirst() }.joined(separator: " ")
            all.append(ClaudeAccount(id: UUID().uuidString, name: accepts(title) ? title : name, folder: folder))
        }
    }

    /// `~/.claude` named in `CLAUDE_CONFIG_DIR`. With it, the default account is only the same folder without its login.
    var main: ClaudeAccount? { all.first { $0.folder == home + "/.claude" } }

    /// For a project without a choice: the account it has conversations with, else the main one, which also stands for the default one.
    func choose(for project: ProjectStore) {
        if project.account == ProjectStore.defaultAccount, let main { project.account = main.id }
        guard project.account == nil else { return }
        let url = URL(fileURLWithPath: project.path, isDirectory: true)
        guard let account = all.first(where: { $0.id != main?.id && TranscriptHistory.latest(configDirectory: URL(fileURLWithPath: $0.folder, isDirectory: true), cwd: url) != nil }) ?? main else { return }
        project.account = account.id
    }

    /// What a chat of `account` cannot use, because only another account has it.
    func skillsElsewhere(than account: ClaudeAccount?) -> [SlashCommand] {
        let usual = home + "/.claude", own = ClaudeAccount.skills(in: account?.folder ?? usual)
        var found: [String: String] = [:]
        for other in [ClaudeAccount(id: "", name: Self.defaultName, folder: usual)] + all where other.folder != account?.folder ?? usual {
            for skill in ClaudeAccount.skills(in: other.folder) where !own.contains(skill) && (found[skill] == nil || other.folder == usual) { found[skill] = other.name }
        }
        return found.sorted { $0.key < $1.key }.map { SlashCommand(name: $0.key, account: $0.value) }
    }

    func rename(_ account: ClaudeAccount, to name: String) {
        all = all.map { $0.id == account.id ? ClaudeAccount(id: $0.id, name: name, folder: $0.folder) : $0 }
    }

    /// Its folder, with the login and the conversations, stays.
    func remove(_ account: ClaudeAccount) {
        removed.insert(account.folder)
        all.removeAll { $0.id == account.id }
    }

    /// Calls `work` after every change to the list, also from another window.
    func observe(_ work: @escaping @MainActor @Sendable () -> Void) -> NSObjectProtocol {
        NotificationCenter.default.addObserver(forName: Self.changed, object: storage, queue: .main) { _ in MainActor.assumeIsolated(work) }
    }
}
