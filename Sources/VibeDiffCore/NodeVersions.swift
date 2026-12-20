import Foundation

/// An installed Node.js of a version manager.
public struct NodeVersion: Equatable, Sendable {
    /// `v22.22.0`
    public let name: String
    /// Where `node` and `npm` are.
    public let folder: URL
    /// `nvm`
    public let source: String
    let numbers: [Int]

    init?(_ name: String, folder: URL, source: String) {
        let numbers = name.drop { $0 == "v" }.split(separator: ".").map { Int($0) }
        guard numbers.count == 3, !numbers.contains(nil) else { return nil }
        (self.name, self.folder, self.source, self.numbers) = ("v" + name.drop { $0 == "v" }, folder, source, numbers.compactMap(\.self))
    }

    /// Scripts run with this one, whatever the shell has.
    public func applied(to environment: [String: String]) -> [String: String] {
        var environment = environment
        environment["PATH"] = folder.path + ":" + (environment["PATH"] ?? "/usr/bin:/bin")
        if source == "nvm" { environment["NVM_BIN"] = folder.path }
        return environment
    }
}

/// What a project runs its scripts with.
public enum NodeChoice: Equatable, Sendable {
    /// What `.nvmrc` says, or `.node-version`.
    case file
    /// What a new terminal has.
    case shell
    case version(String)

    public init(_ text: String) {
        self = switch text {
        case "file": .file
        case "shell": .shell
        default: .version(text)
        }
    }

    public var text: String {
        switch self {
        case .file: "file"
        case .shell: "shell"
        case .version(let name): name
        }
    }
}

/// The choices of one project.
public struct NodeSettings: Equatable, Sendable {
    private var values: [String: String]

    public init(_ values: [String: String] = [:]) { self.values = values }

    /// For the settings; branches have a prefix, so none can be taken for one of the other two.
    public var stored: [String: String] { values }
    private static func key(_ branch: String) -> String { "branch:" + branch }

    /// That of the branch, that for all branches, the file, and then what was chosen last on another branch.
    public func choice(on branch: String?, hasFile: Bool) -> NodeChoice {
        if let own = branch.flatMap({ values[Self.key($0)] }) ?? values["all"] { return NodeChoice(own) }
        return hasFile ? .file : values["last"].map(NodeChoice.init) ?? .shell
    }

    public mutating func choose(_ choice: NodeChoice, on branch: String?) {
        values[branch.map(Self.key) ?? "all"] = choice.text
        values["last"] = choice.text
    }

    public mutating func chooseForAll(_ choice: NodeChoice) { values = ["all": choice.text, "last": choice.text] }
}

/// The Node.js that is used now, and why.
public enum NodeUse: Equatable, Sendable {
    case shell
    /// `file`: the one that asked for it.
    case version(NodeVersion, file: String?)
    case missing(String, file: String?)
}

/// What is installed and what the project asks for.
public struct NodeInstallations: Equatable, Sendable {
    /// The latest first.
    public let versions: [NodeVersion]
    private let aliases: URL

    public init(environment: [String: String]) {
        let home = URL(fileURLWithPath: environment["HOME"] ?? NSHomeDirectory())
        func folder(_ variable: String, _ path: String) -> URL { environment[variable].map { URL(fileURLWithPath: $0) } ?? home.appendingPathComponent(path) }
        let nvm = folder("NVM_DIR", ".nvm")
        aliases = nvm.appendingPathComponent("alias")
        let places: [(URL, inner: String, source: String)] = [
            (nvm.appendingPathComponent("versions/node"), "bin", "nvm"),
            (folder("FNM_DIR", ".local/share/fnm").appendingPathComponent("node-versions"), "installation/bin", "fnm"),
            (home.appendingPathComponent("Library/Application Support/fnm/node-versions"), "installation/bin", "fnm"),
            (folder("VOLTA_HOME", ".volta").appendingPathComponent("tools/image/node"), "bin", "Volta"),
            (folder("ASDF_DATA_DIR", ".asdf").appendingPathComponent("installs/nodejs"), "bin", "asdf"),
            (folder("MISE_DATA_DIR", ".local/share/mise").appendingPathComponent("installs/node"), "bin", "mise"),
        ]
        var found: [NodeVersion] = []
        for (place, inner, source) in places {
            for name in (try? FileManager.default.contentsOfDirectory(atPath: place.path)) ?? [] {
                guard let version = NodeVersion(name, folder: place.appendingPathComponent(name).appendingPathComponent(inner), source: source),
                      !found.contains(where: { $0.name == version.name }), LoginEnvironment.isExecutableFile(version.folder.path + "/node") else { continue }
                found.append(version)
            }
        }
        versions = found.sorted { $1.numbers.lexicographicallyPrecedes($0.numbers) }
    }

    /// The latest installed one that `text` allows: `22`, `v22.4`, `lts/jod`, `node`, or an alias of nvm.
    public func version(_ text: String) -> NodeVersion? { version(text, depth: 0) }

    private func version(_ text: String, depth: Int) -> NodeVersion? {
        let numbers = text.drop { $0 == "v" }.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        if !numbers.isEmpty, numbers.count <= 3, !numbers.contains(nil) {
            return versions.first { $0.numbers.starts(with: numbers.compactMap(\.self)) }
        }
        if ["node", "stable", "latest", "current"].contains(text) { return versions.first }
        // nvm writes `lts/*` with that name, and an alias can name another one. Never a way out of its folder.
        guard depth < 5, !text.split(separator: "/").contains(".."), text.wholeMatch(of: /[\w.*\/-]+/) != nil,
              let next = Self.firstLine(of: aliases.appendingPathComponent(text)), next != text else { return nil }
        return version(next, depth: depth + 1)
    }

    /// The first line that says something; comments begin with `#`.
    private static func firstLine(of file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file), let data = try? handle.read(upToCount: 4096) else { return nil }
        return String(decoding: data, as: UTF8.self).split(whereSeparator: \.isNewline).lazy
            .map { $0.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces) }.first { !$0.isEmpty }
    }

    /// What the nearest file asks for, from `folder` up to `root`, as nvm looks for it.
    public static func request(in folder: String, root: URL) -> (file: String, text: String)? {
        var folder = folder
        while true {
            for name in [".nvmrc", ".node-version"] {
                let path = folder.isEmpty ? name : folder + "/" + name
                if let text = firstLine(of: root.appendingPathComponent(path)) { return (path, text) }
            }
            if folder.isEmpty { return nil }
            folder = (folder as NSString).deletingLastPathComponent
        }
    }

    /// `folder`: of the package, relative to the repository.
    public func use(_ settings: NodeSettings, on branch: String?, in folder: String, root: URL) -> NodeUse {
        let request = Self.request(in: folder, root: root)
        switch settings.choice(on: branch, hasFile: request != nil) {
        case .shell: return .shell
        case .version(let name): return version(name).map { .version($0, file: nil) } ?? .missing(name, file: nil)
        case .file:
            guard let request else { return .shell }
            if request.text == "system" { return .shell }
            return version(request.text).map { .version($0, file: request.file) } ?? .missing(request.text, file: request.file)
        }
    }
}
