import Foundation
internal import CTreeSitter

/// Lines that can be hidden behind the line above them. All lines from 0.
public struct CodeBlock: Equatable, Sendable {
    public let hidden: Range<Int>
    public let isFunction: Bool
    public var header: Int { hidden.lowerBound - 1 }
}

/// A function, class or type that other code can use.
public struct CodeDefinition: Equatable, Sendable {
    public let name: String
    /// From 0.
    public let line: Int
    /// Of a class: used as `.name`, and there is no telling on what.
    public let isMember: Bool
    /// The bytes of the block around it, outside of which nothing can use it; nil for the whole project.
    let scope: Range<Int>?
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
        tree.walk { visit in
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
        for (header, end) in ends.sorted(by: { $0.key < $1.key }) {
            // `} else {` stays: it begins the next block.
            let upper = ends[end.last] == nil ? end.last + 1 : end.last
            if upper > header + 1 { blocks.append(CodeBlock(hidden: (header + 1)..<upper, isFunction: end.isFunction)) }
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
        var isMember = false
        var name = visit.node.child("name")
        switch visit.kind {
        case .function_declaration, .generator_function_declaration, .class_declaration, .abstract_class_declaration,
             .interface_declaration, .type_alias_declaration, .enum_declaration: break
        case .method_definition:
            guard visit.parent?.kind == .class_body, let name, visit.text(name) != "constructor" else { return nil }
            isMember = true
        case .public_field_definition, .field_definition:
            guard visit.node.child("value").map(isFunction) == true else { return nil }
            name = name ?? visit.node.child("property")
            isMember = true
        case .variable_declarator:
            guard let value = visit.node.child("value"), isFunction(value) || isAtTop(visit) && wrapsFunction(value, visit) else { return nil }
        default: return nil
        }
        guard let name, ts_node_named_child_count(name) == 0 else { return nil }
        let block = isMember ? nil : visit.ancestors.last { $0.kind == .statement_block }?.node.bytes
        return CodeDefinition(name: visit.text(name), line: name.firstLine, isMember: isMember, scope: block)
    }

    private static func type(_ node: TSNode) -> String { String(cString: ts_node_type(node)) }
    static func isFunction(_ node: TSNode) -> Bool { NodeKind(rawValue: type(node))?.isFunction ?? false }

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
