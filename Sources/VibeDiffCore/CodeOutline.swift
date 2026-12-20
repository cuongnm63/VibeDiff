import Foundation
internal import CTreeSitter

/// Lines that can be hidden behind the line above them. All lines from 0.
public struct CodeBlock: Equatable, Sendable {
    public let hidden: Range<Int>
    public let isFunction: Bool
    public var header: Int { hidden.lowerBound - 1 }
}

/// A function, class, type or constant that other code can use.
public struct CodeDefinition: Equatable, Sendable {
    public let name: String
    /// From 0.
    public let line: Int
    /// Of a class or of an object at the top of the file: used as `.name`, and there is no telling on what.
    public let isMember: Bool
    /// The bytes of the block around it, outside of which nothing can use it; nil for the whole project.
    let scope: Range<Int>?
    /// The variable that holds the object it is in.
    let owner: String?
    /// Of all of it; from 0.
    public let lastLine: Int
    /// Its name in the line, in UTF-16 units.
    public let range: Range<Int>
    /// A variable that holds no function, at the top of the file.
    public let isValue: Bool
    public fileprivate(set) var isExported: Bool
    /// Something that is not found by its name may use it, such as a framework or an `import` that gives it another one.
    public fileprivate(set) var mayBeUsed: Bool
}

public struct CodeOutline: Equatable, Sendable {
    /// By their header; at most one for each line, the one that reaches furthest.
    public private(set) var blocks: [CodeBlock] = []
    /// At most one for each line.
    public private(set) var definitions: [CodeDefinition] = []

    public static let empty = CodeOutline()

    private init() {}

    init(_ tree: SyntaxTree) {
        var ends: [Int: (last: Int, isFunction: Bool)] = [:]
        var exported: Set<String> = [], renamed: Set<String> = []
        tree.walk { visit in
            Self.exports(visit, &exported, &renamed)
            if let (node, isFunction) = Self.folding(visit), node.lastLine > node.firstLine {
                let last = node.lastLine, known = ends[node.firstLine]
                if known == nil || last > known!.last {
                    ends[node.firstLine] = (last, isFunction)
                } else if last == known!.last, isFunction {
                    ends[node.firstLine] = (last, true)
                }
            }
            if let definition = Self.definition(visit), definitions.last?.line != definition.line { definitions.append(definition) }
        }
        for index in definitions.indices where definitions[index].scope == nil && !definitions[index].isMember {
            let name = definitions[index].name
            if exported.contains(name) { definitions[index].isExported = true }
            if renamed.contains(name) || definitions[index].isExported && Self.frameworkNames.contains(name) { definitions[index].mayBeUsed = true }
        }
        for (header, end) in ends.sorted(by: { $0.key < $1.key }) {
            // `} else {` stays: it begins the next block.
            let upper = ends[end.last] == nil ? end.last + 1 : end.last
            if upper > header + 1 { blocks.append(CodeBlock(hidden: (header + 1)..<upper, isFunction: end.isFunction)) }
        }
    }

    /// Exports that Next.js, Remix and others look for by themselves.
    private static let frameworkNames: Set<String> = [
        "getServerSideProps", "getStaticProps", "getStaticPaths", "getInitialProps", "generateMetadata", "generateStaticParams", "generateViewport", "generateImageMetadata",
        "metadata", "viewport", "dynamic", "dynamicParams", "revalidate", "fetchCache", "runtime", "preferredRegion", "maxDuration", "config", "middleware", "proxy", "register",
        "reportWebVitals", "loader", "action", "clientLoader", "clientAction", "meta", "links", "headers", "handle", "ErrorBoundary", "HydrateFallback",
        "GET", "POST", "PUT", "PATCH", "DELETE", "HEAD", "OPTIONS",
    ]

    /// `export { a, b as c }`, `export default a`, `module.exports = { a }`. Whoever imports a renamed one uses another name.
    private static func exports(_ visit: TreeVisit, _ exported: inout Set<String>, _ renamed: inout Set<String>) {
        switch visit.kind {
        case .export_specifier:
            guard let name = visit.node.child("name").map(visit.text), visit.parent?.node.child("source") == nil else { return }
            exported.insert(name)
            if visit.node.child("alias") != nil { renamed.insert(name) }
        case .identifier where visit.parent?.kind == .export_statement:
            exported.insert(visit.text(visit.node))
            renamed.insert(visit.text(visit.node))
        case .assignment_expression:
            guard let left = visit.node.child("left").map(visit.text), left.hasPrefix("module.exports") || left.hasPrefix("exports."), let right = visit.node.child("right") else { return }
            if type(right) == "identifier" {
                exported.insert(visit.text(right))
                renamed.insert(visit.text(right))
            }
            for part in type(right) == "object" ? right.namedChildren : [] {
                if type(part) == "shorthand_property_identifier" { exported.insert(visit.text(part)) }
                if type(part) == "pair", let value = part.child("value"), type(value) == "identifier" {
                    exported.insert(visit.text(value))
                    if part.child("key").map(visit.text) != visit.text(value) { renamed.insert(visit.text(value)) }
                }
            }
        default: break
        }
    }

    /// The node that folds; nil when none does.
    private static func folding(_ visit: TreeVisit) -> (TSNode, isFunction: Bool)? {
        switch visit.kind {
        case .statement_block:
            return (visit.node, visit.parent?.kind.isFunction ?? false)
        case .class_body, .interface_body, .object_type, .enum_body, .object, .array, .switch_body, .jsx_element, .block:
            return (visit.node, false)
        // `=> (…)`: such a body has no kind of its own here.
        case .arrow_function:
            return visit.node.child("body").map { ($0, true) }
        default: return nil
        }
    }

    private static func definition(_ visit: TreeVisit) -> CodeDefinition? {
        var isMember = false, isValue = false
        var name = visit.node.child("name")
        switch visit.kind {
        case .function_declaration, .generator_function_declaration, .class_declaration, .abstract_class_declaration,
             .interface_declaration, .type_alias_declaration, .enum_declaration: break
        case .method_definition:
            guard visit.parent?.kind == .class_body || isInObject(visit), let name, visit.text(name) != "constructor" else { return nil }
            isMember = true
        // `const api = { load: () => … }`
        case .pair:
            guard isInObject(visit), visit.node.child("value").map(isFunction) == true, let key = visit.node.child("key"), type(key) == "property_identifier" else { return nil }
            name = key
            isMember = true
        case .public_field_definition, .field_definition:
            guard visit.node.child("value").map(isFunction) == true else { return nil }
            name = name ?? visit.node.child("property")
            isMember = true
        case .variable_declarator:
            guard let value = visit.node.child("value"), isFunction(value) || isAtTop(visit) else { return nil }
            isValue = !isFunction(value) && !wrapsFunction(value, visit)
        default: return nil
        }
        guard let name, ts_node_named_child_count(name) == 0 else { return nil }
        let block = isMember ? nil : visit.ancestors.last { $0.kind == .statement_block }?.node.bytes
        let owner = isInObject(visit) ? visit.ancestors.first { $0.kind == .variable_declarator }?.node.child("name").map(visit.text) : nil
        let start = name.bytes.lowerBound, column = Int(ts_node_start_point(name).column)
        let before = String(decoding: UnsafeBufferPointer(rebasing: visit.bytes[(start - column)..<start]), as: UTF8.self).utf16.count, text = visit.text(name)
        let export = visit.ancestors.last { $0.kind != .lexical_declaration && $0.kind != .variable_declaration }.flatMap { $0.kind == .export_statement ? $0.node : nil }
        // What a class inherits from may call it, and what is declared is for code that is elsewhere.
        let isOutside = isMember && visit.ancestors.last { $0.kind != .class_body }?.node.namedChildren.contains { type($0) == "class_heritage" } == true
            || visit.ancestors.contains { $0.kind == .ambient_declaration }
        return CodeDefinition(name: text, line: name.firstLine, isMember: isMember, scope: block, owner: owner, lastLine: visit.node.lastLine, range: before..<(before + text.utf16.count), isValue: isValue,
                              isExported: export != nil, mayBeUsed: isOutside || export.map { visit.text($0).hasPrefix("export default") } == true)
    }

    private static func type(_ node: TSNode) -> String { String(cString: ts_node_type(node)) }
    static func isFunction(_ node: TSNode) -> Bool { NodeKind(rawValue: type(node))?.isFunction ?? false }

    /// In an object that a variable at the top of the file holds, also in one inside of it.
    private static func isInObject(_ visit: TreeVisit) -> Bool {
        visit.parent?.kind == .object && visit.ancestors.contains { $0.kind == .variable_declarator }
            && visit.ancestors.allSatisfy { [.program, .export_statement, .lexical_declaration, .variable_declaration, .variable_declarator, .object, .pair].contains($0.kind) }
    }

    private static func isAtTop(_ visit: TreeVisit) -> Bool {
        visit.ancestors.allSatisfy { [.program, .export_statement, .lexical_declaration, .variable_declaration].contains($0.kind) }
    }

    /// `memo(() => …)`, `React.forwardRef(function …)`, but not `list.map(() => …)`.
    private static func wrapsFunction(_ node: TSNode, _ visit: TreeVisit) -> Bool {
        guard type(node) == "call_expression", let called = node.child("function").map(visit.text),
              called.hasPrefix("React.") || !called.contains(where: { ".([".contains($0) }), let first = node.child("arguments")?.namedChildren.first else { return false }
        return isFunction(first) || wrapsFunction(first, visit)
    }
}
