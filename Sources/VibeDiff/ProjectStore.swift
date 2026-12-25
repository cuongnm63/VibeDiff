import Foundation
import VibeDiffCore

/// The tabs of files. One that was only passed by is not among them, nor a version of the past.
struct OpenFiles: Equatable {
    var paths: [String] = []
    var shown: String?
}

/// Linear in one project: most have nothing to do with it.
struct LinearSettings: Equatable {
    var isShown = false
    /// Those whose issues are listed; none means all.
    var projects: [LinearProject] = []
    /// What Send to Claude begins with; nil is the usual one, empty is none.
    var command: String?

    var ids: Set<String> { Set(projects.map(\.id)) }
    /// nil for all.
    var names: String? { projects.isEmpty ? nil : projects.map(\.name).formatted(.list(type: .and).locale(Locale(identifier: "en_US"))) }
}

/// What is remembered for one project.
struct ProjectStore {
    static let historyLimit = 30
    let storage: KeyValueStorage
    /// See `RecentProjects.path`.
    let path: String

    /// Latest first.
    var scriptHistory: [ScriptID] {
        get { ((storage.read(key("scripts")) as? [[String]]) ?? []).compactMap(Self.script) }
        nonmutating set { storage.write(newValue.prefix(Self.historyLimit).map(Self.value), key("scripts")) }
    }

    var chosenScript: ScriptID? {
        get { (storage.read(key("script")) as? [String]).flatMap(Self.script) }
        nonmutating set { storage.write(newValue.map(Self.value), key("script")) }
    }

    /// Of its window, so that each comes back where it was.
    var windowFrame: NSRect? {
        get { (storage.read(key("windowFrame")) as? String).map(NSRectFromString).flatMap { $0.width > 0 && $0.height > 0 ? $0 : nil } }
        nonmutating set { storage.write(newValue.map(NSStringFromRect), key("windowFrame")) }
    }

    var node: NodeSettings {
        get { NodeSettings((storage.read(key("node")) as? [String: String]) ?? [:]) }
        nonmutating set { storage.write(newValue.stored, key("node")) }
    }

    var linear: LinearSettings {
        get {
            LinearSettings(isShown: storage.read(key("linear")) as? Bool ?? false,
                           projects: ((storage.read(key("linearProjects")) as? [[String]]) ?? []).filter { $0.count == 2 }.map { LinearProject(id: $0[0], name: $0[1]) },
                           command: storage.read(key("linearCommand")) as? String)
        }
        nonmutating set {
            storage.write(newValue.isShown ? true : nil, key("linear"))
            storage.write(newValue.projects.isEmpty ? nil : newValue.projects.map { [$0.id, $0.name] }, key("linearProjects"))
            storage.write(newValue.command, key("linearCommand"))
        }
    }

    var openFiles: OpenFiles {
        get { OpenFiles(paths: (storage.read(key("openFiles")) as? [String]) ?? [], shown: storage.read(key("openFile")) as? String) }
        nonmutating set {
            storage.write(newValue.paths, key("openFiles"))
            storage.write(newValue.shown, key("openFile"))
        }
    }

    var openFolders: Set<String> {
        get { Set((storage.read(key("openFolders")) as? [String]) ?? []) }
        nonmutating set { storage.write(newValue.sorted(), key("openFolders")) }
    }

    /// The top folder in Files.
    var isRootClosed: Bool {
        get { storage.read(key("rootClosed")) as? Bool ?? false }
        nonmutating set { storage.write(newValue ? true : nil, key("rootClosed")) }
    }

    /// For the icon, until the remotes were read.
    var reviewService: ReviewService {
        get { (storage.read(key("reviewService")) as? String).flatMap(ReviewService.init) ?? .gitHub }
        nonmutating set { storage.write(newValue == .gitHub ? nil : newValue.rawValue, key("reviewService")) }
    }

    /// The default account was chosen, which is more than that none was.
    static let defaultAccount = ""

    /// The `id` of a `ClaudeAccount`.
    var account: String? {
        get { storage.read(key("account")) as? String }
        nonmutating set { storage.write(newValue, key("account")) }
    }

    private func key(_ name: String) -> String { "VibeDiff.\(name).\(path)" }

    private static func script(_ value: [String]) -> ScriptID? {
        value.count == 2 ? ScriptID(folder: value[0], name: value[1]) : value.count == 1 ? ScriptID(file: value[0]) : nil
    }

    private static func value(_ script: ScriptID) -> [String] { script.isFile ? [script.name] : [script.folder, script.name] }
}
