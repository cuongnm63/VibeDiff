import Foundation
internal import CTreeSitter

/// A place that uses a definition.
public struct CodeUsage: Equatable, Sendable {
    public let path: String
    /// From 1.
    public let line: Int
    public let text: String
    /// The function it is in; nil at the top of a file.
    public let caller: String?
}

public struct CodeUsages: Equatable, Sendable {
    /// At most `shownLimit`.
    public internal(set) var shown: [CodeUsage] = []
    public internal(set) var count = 0
    /// Some files were left out because there are too many.
    public internal(set) var isCut = false
    /// Nothing was counted, but something may use it under another name.
    public internal(set) var mayBeUsed = false
    public var isUnused: Bool { count == 0 && !isCut && !mayBeUsed }

    static let shownLimit = 300
    public init() {}
}

/// What one file says about some names.
struct NameScan {
    struct Use {
        let name: String
        let isMember: Bool
        /// `cart` in `cart.total()`, when the file imports all of a module under that name.
        let namespace: String?
        let byte: Int
        let line: Int
        let caller: String?
        /// Handed on as a whole, so that others can call what is in it.
        let isPassed: Bool
    }

    private(set) var uses: [Use] = []
    /// The modules that a name is imported from.
    private(set) var imports: [String: [String]] = [:]
    private(set) var namespaces: [String: String] = [:]
    /// Names that the file defines itself, at its top.
    private(set) var defined: Set<String> = []
    /// Passed on, maybe under another name: `export { total as sum } from './cart'`.
    private(set) var passedOn: Set<String> = []
    private var aliases: [String: String] = [:]

    init(_ tree: SyntaxTree, names: Set<String>) {
        tree.walk { visit in
            switch visit.kind {
            case .namespace_import:
                if let alias = visit.node.namedChildren.first, let module = Self.module(visit) { namespaces[visit.text(alias)] = module }
            case .import_specifier:
                guard let name = visit.node.child("name").map(visit.text), names.contains(name), let module = Self.module(visit) else { return }
                imports[name, default: []].append(module)
                if let alias = visit.node.child("alias") { aliases[visit.text(alias)] = name }
            case .export_specifier:
                if let name = visit.node.child("name").map(visit.text), names.contains(name) { passedOn.insert(name) }
            case .identifier, .type_identifier, .shorthand_property_identifier, .shorthand_property_identifier_pattern, .property_identifier, .private_property_identifier:
                let text = visit.text(visit.node)
                if let name = aliases[text] ?? (names.contains(text) ? text : nil) { take(name, visit) }
            default: break
            }
        }
    }

    private static func module(_ visit: TreeVisit) -> String? {
        visit.ancestors.last { $0.kind == .import_statement }?.node.child("source").map { String(visit.text($0).dropFirst().dropLast()) }
    }

    private mutating func take(_ name: String, _ visit: TreeVisit) {
        guard let parent = visit.parent else { return }
        var isMember = false
        var namespace: String?
        switch visit.kind {
        case .property_identifier, .private_property_identifier:
            isMember = true
            if parent.kind == .member_expression {
                namespace = parent.node.child("object").map(visit.text).flatMap { namespaces[$0] }
            } else if parent.kind != .pair_pattern {
                return
            }
        case .shorthand_property_identifier_pattern:
            if let module = Self.required(visit) { imports[name, default: []].append(module); return }
            isMember = true
        default:
            switch parent.kind {
            case .import_clause:
                if let module = Self.module(visit) { imports[name, default: []].append(module) }
                return
            case .import_specifier, .namespace_import, .export_specifier, .export_statement, .jsx_closing_element, .formal_parameters,
                 .object_pattern, .array_pattern, .rest_pattern, .pair_pattern: return
            case .required_parameter, .optional_parameter: if visit.isField("pattern") { return }
            case .arrow_function, .catch_clause: if visit.isField("parameter") { return }
            case .assignment_pattern, .object_assignment_pattern: if visit.isField("left") { return }
            case let kind where kind.isNamedDeclaration && visit.isField("name"):
                if !visit.ancestors.contains(where: { $0.kind == .statement_block }) { defined.insert(name) }
                return
            default: if Self.isModuleExport(visit) { return }
            }
        }
        uses.append(Use(name: name, isMember: isMember, namespace: namespace, byte: visit.node.bytes.lowerBound, line: visit.node.firstLine, caller: Self.caller(visit), isPassed: !isMember && Self.isPassed(visit)))
    }

    /// Not for `api.load()`, nor for `const all = { api }`, where its functions still have their names.
    private static func isPassed(_ visit: TreeVisit) -> Bool {
        switch visit.parent?.kind {
        case .member_expression: !visit.isField("object")
        case .pair, .object: visit.ancestors.contains { [.call_expression, .new_expression, .jsx_expression].contains($0.kind) }
        default: true
        }
    }

    /// The module in `const { total } = require('./cart')`, also with `await import`.
    private static func required(_ visit: TreeVisit) -> String? {
        guard let value = visit.ancestors.last(where: { $0.kind == .variable_declarator })?.node.child("value").map(visit.text),
              let match = value.firstMatch(of: /^(?:require|await\s+import)\s*\(\s*['"`]([^'"`]+)['"`]\s*\)/) else { return nil }
        return String(match.1)
    }

    private static func isModuleExport(_ visit: TreeVisit) -> Bool {
        guard let assignment = visit.ancestors.suffix(2).last(where: { $0.kind == .assignment_expression }),
              let left = assignment.node.child("left").map(visit.text) else { return false }
        return left.hasPrefix("module.exports") || left.hasPrefix("exports.")
    }

    private static func caller(_ visit: TreeVisit) -> String? {
        for (index, ancestor) in visit.ancestors.enumerated().reversed() {
            switch ancestor.kind {
            case .function_declaration, .generator_function_declaration, .method_definition, .class_declaration, .abstract_class_declaration,
                 .interface_declaration, .type_alias_declaration:
                if let name = ancestor.node.child("name") { return visit.text(name) }
            case .arrow_function, .function_expression, .generator_function:
                guard index > 0 else { return nil }
                let holder = visit.ancestors[index - 1]
                if [.variable_declarator, .public_field_definition, .field_definition, .pair].contains(holder.kind),
                   let name = holder.node.child("name") ?? holder.node.child("property") ?? holder.node.child("key") { return visit.text(name) }
            default: break
            }
        }
        return nil
    }
}

/// Whether `import … from '<module>'` in one file means another file, as far as paths tell.
struct ModulePaths {
    let root: URL

    private static func stem(_ path: String) -> String {
        var stem = path
        for end in [".d.ts", ".tsx", ".ts", ".jsx", ".js", ".mjs", ".cjs", ".mts", ".cts"] where stem.hasSuffix(end) {
            stem.removeLast(end.count)
            break
        }
        return stem
    }

    private static func stems(_ path: String) -> [String] {
        let stem = stem(path)
        return stem == "index" ? [stem, ""] : stem.hasSuffix("/index") ? [stem, String(stem.dropLast(6))] : [stem]
    }

    /// `others` are the other files that define the same name. A module that is none of the known files may pass the name on, so it counts.
    func points(_ module: String, from file: String, to target: String, others: [String]) -> Bool {
        let matches: (String) -> Bool
        if module.hasPrefix(".") {
            var parts = file.split(separator: "/").dropLast().map(String.init)
            for part in module.split(separator: "/") where part != "." {
                if part == ".." { _ = parts.popLast() } else { parts.append(String(part)) }
            }
            let wanted = Self.stem(parts.joined(separator: "/"))
            matches = { Self.stems($0).contains(wanted) }
        } else {
            if module.hasPrefix("node:") || isInstalled(module) { return false }
            // An alias such as `@/utils/format`: what follows it is the end of the path.
            let parts = module.split(separator: "/")
            let end = Self.stem((parts.count > 1 ? parts.dropFirst() : parts[...]).joined(separator: "/"))
            matches = { Self.stems($0).contains { $0 == end || $0.hasSuffix("/" + end) } }
        }
        return matches(target) || !others.contains(where: matches)
    }

    /// A package from outside; one of the project's own is a link in `node_modules`.
    private func isInstalled(_ module: String) -> Bool {
        let parts = module.split(separator: "/")
        let name = parts.prefix(module.hasPrefix("@") ? 2 : 1).joined(separator: "/")
        guard !name.isEmpty, !name.contains("..") else { return false }
        let folder = root.appendingPathComponent("node_modules/" + name)
        return FileManager.default.fileExists(atPath: folder.path) && folder.resolvingSymlinksInPath().path.contains("/node_modules/")
    }
}

extension GitClient {
    /// More files than this are not read: a name this common says little.
    static let usageFileLimit = 2000
    private static let usageNameLimit = 300

    /// Tools read what such a file exports.
    private static func isForOthers(_ path: String) -> Bool {
        let name = (path as NSString).lastPathComponent
        return name.hasSuffix(".d.ts") || name.contains(".config.") || name.contains(".stories.") || name.hasPrefix(".")
    }

    /// Who uses each of `definitions`, which are of the file at `path`. Found by name and, between files, by what they
    /// import; members of classes by name alone.
    @concurrent public func usages(of definitions: [CodeDefinition], in tree: SyntaxTree, path: String) async throws -> [CodeUsages] {
        let definitions = definitions.prefix(Self.usageNameLimit)
        var found = [CodeUsages](repeating: CodeUsages(), count: definitions.count)
        let owners = Set(definitions.compactMap(\.owner)), own = NameScan(tree, names: owners.union(definitions.map(\.name)))
        var passed = Set(own.uses.filter(\.isPassed).map(\.name))
        func add(_ use: NameScan.Use, to index: Int, in file: String, _ text: TextLines) {
            found[index].count += 1
            guard found[index].shown.count < CodeUsages.shownLimit else { return }
            let line = use.line < text.count ? text[use.line].drop { $0.isWhitespace }.prefix(160) : ""
            found[index].shown.append(CodeUsage(path: file, line: use.line + 1, text: String(line), caller: use.caller))
        }
        let isOutside = Self.isForOthers(path)
        for (index, definition) in definitions.enumerated() {
            found[index].mayBeUsed = definition.mayBeUsed || isOutside
            for use in own.uses where use.name == definition.name && use.isMember == definition.isMember && definition.scope?.contains(use.byte) != false {
                add(use, to: index, in: path, tree.text)
            }
        }

        let outside = definitions.indices.filter { definitions[$0].scope == nil && !definitions[$0].name.hasPrefix("#") }
        // Whoever gets the object may call any of its functions.
        func noteOwners() { for (index, definition) in definitions.enumerated() where definition.owner.map(passed.contains) == true { found[index].mayBeUsed = true } }
        guard !outside.isEmpty else {
            noteOwners()
            return found
        }
        let names = owners.union(outside.map { definitions[$0].name })
        var files = try await scriptFiles(containing: names.sorted()).filter { $0 != path }
        if files.count > Self.usageFileLimit {
            files.removeSubrange(Self.usageFileLimit...)
            for index in outside { found[index].isCut = true }
        }

        /// Uses of names that a file imports wait until it is known which other files define them.
        struct Candidate { let file: String, index: Int, modules: [String], use: NameScan.Use, text: String }
        var candidates: [Candidate] = []
        var definers: [String: [String]] = [:]
        var importers: [(file: String, index: Int, modules: [String])] = []
        for file in files {
            try Task.checkCancellation()
            guard let language = Language(path: file), case .text(let text)? = try? FileContent.load(layout.root.appendingPathComponent(file)),
                  let other = SyntaxTree(text, language: language) else { continue }
            let scan = NameScan(other, names: names)
            passed.formUnion(scan.uses.filter(\.isPassed).map(\.name))
            for index in outside where !definitions[index].isMember {
                if scan.passedOn.contains(definitions[index].name) { found[index].mayBeUsed = true }
                if let modules = scan.imports[definitions[index].name] { importers.append((file, index, modules)) }
            }
            for name in scan.defined { definers[name, default: []].append(file) }
            for use in scan.uses {
                for index in outside where definitions[index].name == use.name {
                    if definitions[index].isMember {
                        if use.isMember, use.namespace == nil { add(use, to: index, in: file, text) }
                    } else if let modules = use.isMember ? use.namespace.map({ [$0] }) : scan.imports[use.name] {
                        let line = use.line < text.count ? String(text[use.line].drop { $0.isWhitespace }.prefix(160)) : ""
                        candidates.append(Candidate(file: file, index: index, modules: modules, use: use, text: line))
                    } else if use.isMember {
                        // `cart.total()` with a `cart` from `require` or `import()`.
                        found[index].mayBeUsed = true
                    }
                }
            }
        }
        noteOwners()
        let paths = ModulePaths(root: layout.root)
        var known: [String: Bool] = [:]
        func points(_ modules: [String], _ name: String, in file: String) -> Bool {
            modules.contains { module in
                let key = [file, module, name].joined(separator: "\0")
                if let answer = known[key] { return answer }
                let answer = paths.points(module, from: file, to: path, others: definers[name] ?? [])
                known[key] = answer
                return answer
            }
        }
        // An import that is not used says that the name is needed, as in WebStorm.
        for (file, index, modules) in importers where !found[index].mayBeUsed && points(modules, definitions[index].name, in: file) { found[index].mayBeUsed = true }
        for candidate in candidates {
            guard points(candidate.modules, candidate.use.name, in: candidate.file) else { continue }
            found[candidate.index].count += 1
            if found[candidate.index].shown.count < CodeUsages.shownLimit {
                found[candidate.index].shown.append(CodeUsage(path: candidate.file, line: candidate.use.line + 1, text: candidate.text, caller: candidate.use.caller))
            }
        }
        return found
    }
}
