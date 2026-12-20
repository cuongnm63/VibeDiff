import Foundation

/// A place that a `CodeLink` leads to.
public struct CodePlace: Equatable, Sendable {
    public let path: String
    /// From 1; nil for the file as a whole.
    public let line: Int?
    public let text: String
}

public enum CodeTarget: Equatable, Sendable {
    /// More than one when only the name says what it could be; none for an environment variable that no file sets.
    case places([CodePlace])
    /// It comes from a package that is not part of the project.
    case package(String)
    case nothing
}

/// Follows names from file to file.
private struct LinkFollower {
    let client: GitClient
    var modules: ModuleResolver
    var trees: [String: SyntaxTree] = [:]
    /// Files can pass a name on in a circle.
    var visited: Set<String> = []

    init(_ client: GitClient, tree: SyntaxTree, path: String) {
        self.client = client
        modules = ModuleResolver(root: client.layout.root)
        trees[path] = tree
    }

    mutating func tree(_ path: String) -> SyntaxTree? {
        if let known = trees[path] { return known }
        guard let language = Language(path: path), [.javascript, .typescript, .tsx].contains(language), let text = text(path) else { return nil }
        trees[path] = SyntaxTree(text, language: language)
        return trees[path]
    }

    private func text(_ path: String) -> TextLines? {
        guard case .text(let text)? = try? FileContent.load(client.layout.root.appendingPathComponent(path)) else { return nil }
        return text
    }

    enum Found {
        case place(path: String, line: Int, byte: Int)
        /// `isWhole`: that is what was asked for, not just the best there is.
        case file(String, isWhole: Bool)
        case package(String)
    }

    mutating func file(_ module: String, from path: String) async throws -> ModuleResolver.Target? {
        if let found = modules.resolve(module, from: path) { return found }
        return try await client.file(endingLike: module, from: path).map { .file($0) }
    }

    mutating func follow(_ binding: CodeBinding, in path: String) async throws -> Found? {
        try Task.checkCancellation()
        switch binding {
        case .local(let line, let byte): return .place(path: path, line: line, byte: byte)
        case .module(let module):
            switch try await file(module, from: path) {
            case .file(let file): return .file(file, isWhole: true)
            case .package(let name): return .package(name)
            case nil: return nil
            }
        case .imported(let module, let name):
            switch try await file(module, from: path) {
            case .file(let file): return try await export(name, of: file)
            case .package(let name): return .package(name)
            case nil: return nil
            }
        }
    }

    private mutating func export(_ name: String, of path: String) async throws -> Found? {
        guard visited.insert(path + "\0" + name).inserted else { return nil }
        guard let tree = tree(path) else { return .file(path, isWhole: name == "default") }
        let (binding, others) = tree.export(name)
        if let binding { return try await follow(binding, in: path) ?? .file(path, isWhole: false) }
        var package: Found?
        for other in others {
            switch try await follow(.imported(module: other, name: name), in: path) {
            case .package(let name)?: package = package ?? .package(name)
            case .file(_, isWhole: false)?, nil: continue
            case let found?: return found
            }
        }
        return package ?? .file(path, isWhole: false)
    }

    mutating func member(_ name: String, of owner: CodeBinding, via names: [String], in path: String) async throws -> Found? {
        var found = try await follow(owner, in: path), isModule = if case .module = owner { true } else { false }
        for name in names + [name] {
            found = try await member(name, of: found, isModule: isModule)
            isModule = false
        }
        return found
    }

    /// `isModule`: the owner is all that a file exports.
    private mutating func member(_ name: String, of owner: Found?, isModule: Bool) async throws -> Found? {
        switch owner {
        case .package(let package)?: return .package(package)
        case .place(let file, _, let byte)?:
            guard let binding = tree(file)?.member(name, ofNameAt: byte) else { return nil }
            return try await follow(binding, in: file)
        case .file(let file, _)?:
            if tree(file) != nil {
                guard isModule else { return nil }
                let found = try await export(name, of: file)
                if case .file(_, isWhole: false)? = found { return nil }
                return found
            }
            // A class of a style sheet.
            guard [.css, .scss].contains(Language(path: file)), let text = text(file),
                  let pattern = try? Regex("\\." + NSRegularExpression.escapedPattern(for: name) + "(?![\\w-])") else { return nil }
            return (0..<text.count).first { text[$0].contains(pattern) }.map { .place(path: file, line: $0, byte: 0) }
        case nil: return nil
        }
    }

    func place(_ path: String, line: Int) -> CodePlace {
        let text = trees[path]?.text
        return CodePlace(path: path, line: line + 1, text: text.map { line < $0.count ? String($0[line].drop { $0.isWhitespace }.prefix(160)) : "" } ?? "")
    }
}

extension GitClient {
    /// Where a name is defined, or the file that an import means. `tree` is the file at `path`, which the link is in.
    @concurrent public func target(of link: CodeLink, in tree: SyntaxTree, path: String) async throws -> CodeTarget {
        var follower = LinkFollower(self, tree: tree, path: path)
        let found: LinkFollower.Found?
        switch link.reference {
        case .binding(let binding): found = try await follower.follow(binding, in: path)
        case .environment(let name): return .places(EnvironmentFiles.places(of: name, from: path, in: layout.root))
        case .member(let name, let owner, let via):
            let known = if let owner { try await follower.member(name, of: owner, via: via, in: path) } else { nil as LinkFollower.Found? }
            guard let known else { return try await members(named: name) }
            found = known
        }
        return switch found {
        case .place(let path, let line, _): .places([follower.place(path, line: line)])
        case .file(let path, _): .places([CodePlace(path: path, line: nil, text: "")])
        case .package(let name): .package(name)
        case nil: .nothing
        }
    }

    /// Methods of any class or object: what a value is an instance of is not known here.
    private func members(named name: String) async throws -> CodeTarget {
        var places: [CodePlace] = []
        guard !name.hasPrefix("#") else { return .nothing }
        for file in try await scriptFiles(containing: [name]).prefix(Self.usageFileLimit) {
            try Task.checkCancellation()
            guard let language = Language(path: file), case .text(let text)? = try? FileContent.load(layout.root.appendingPathComponent(file)),
                  let tree = SyntaxTree(text, language: language) else { continue }
            let lines = Set(tree.outline.definitions.filter { $0.isMember && $0.name == name }.map(\.line) + tree.functionProperties(named: name)).sorted()
            for line in lines { places.append(CodePlace(path: file, line: line + 1, text: String(text[line].drop { $0.isWhitespace }.prefix(160)))) }
        }
        return places.isEmpty ? .nothing : .places(places)
    }

    /// For an alias that only a bundler's settings explain, such as `@/utils/format`: what follows it is the end of a path.
    /// Of several files it is the one nearest to `path`.
    func file(endingLike module: String, from path: String) async throws -> String? {
        let parts = module.split(separator: "/").map(String.init)
        guard parts.count > 1, !module.hasPrefix("."), !module.hasPrefix("node:"), !parts.contains("..") else { return nil }
        var endings = [parts.joined(separator: "/")]
        // Without such a sign the first part is the name of a package.
        if let sign = parts[0].first, "@~#$".contains(sign) {
            if parts[0].count > 1 { endings.append(String(endings[0].dropFirst())) }
            endings.append(parts.dropFirst().joined(separator: "/"))
        }
        let patterns = endings.flatMap { ending -> [String] in
            let escaped = ending.replacing(/[\\*?\[\]]/) { "\\" + $0.output }
            return [":(top,glob)**/\(escaped)", ":(top,glob)**/\(escaped).*", ":(top,glob)**/\(escaped)/index.*"]
        }
        let output = try await run(["ls-files", "-z", "--cached", "--others", "--exclude-standard", "--deduplicate", "--"] + patterns)
        let files = Self.splitFields(output).filter { FileManager.default.fileExists(atPath: layout.root.appendingPathComponent($0).path) }
        func stem(_ file: String) -> String {
            for ending in ModuleResolver.endings where file.hasSuffix(ending) { return String(file.dropLast(ending.count)) }
            return file
        }
        func distance(_ file: String) -> Int {
            let (a, b) = (file.split(separator: "/"), path.split(separator: "/"))
            return a.count + b.count - 2 * zip(a, b).prefix { $0 == $1 }.count
        }
        for ending in endings {
            let found = files.filter { file in
                [file, stem(file)].contains { $0 == ending || $0.hasSuffix("/" + ending) || $0 == ending + "/index" || $0.hasSuffix("/" + ending + "/index") }
            }
            if let nearest = found.min(by: { (distance($0), $0) < (distance($1), $1) }) { return nearest }
        }
        return nil
    }
}
