import Foundation
internal import CTreeSitter

/// The grammars' names of the nodes that blocks, definitions and usages are found by.
enum NodeKind: String {
    case function_declaration, generator_function_declaration, function_expression, generator_function, arrow_function, method_definition
    case class_declaration, abstract_class_declaration, `class`, interface_declaration, type_alias_declaration, enum_declaration, function_signature
    case public_field_definition, field_definition, variable_declarator, pair, pair_pattern, call_expression, member_expression
    case statement_block, class_body, interface_body, object_type, enum_body, object, array, switch_body, jsx_element, block
    case program, export_statement, lexical_declaration, variable_declaration
    case import_statement, import_specifier, import_clause, namespace_import, export_specifier, jsx_closing_element
    case identifier, property_identifier, private_property_identifier, type_identifier, shorthand_property_identifier, shorthand_property_identifier_pattern
    case formal_parameters, required_parameter, optional_parameter, type_parameter, catch_clause, object_pattern, array_pattern, rest_pattern
    case assignment_pattern, object_assignment_pattern, assignment_expression, ambient_declaration, new_expression, jsx_expression

    var isFunction: Bool {
        switch self {
        case .function_declaration, .generator_function_declaration, .function_expression, .generator_function, .arrow_function, .method_definition: true
        default: false
        }
    }

    /// Has a field `name` that gives it its name.
    var isNamedDeclaration: Bool {
        switch self {
        case .function_declaration, .generator_function_declaration, .function_expression, .generator_function, .class_declaration, .abstract_class_declaration,
             .class, .interface_declaration, .type_alias_declaration, .enum_declaration, .function_signature, .variable_declarator, .type_parameter: true
        default: false
        }
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var tables: [Language: [NodeKind?]] = [:]

    /// By symbol. Keywords are left out: some have the same name as a node, such as `class`.
    static func table(for language: Language) -> [NodeKind?] {
        lock.lock()
        defer { lock.unlock() }
        if let known = tables[language] { return known }
        let grammar = HighlightQuery.grammar(language)
        let made = (0..<ts_language_symbol_count(grammar)).map { index -> NodeKind? in
            let symbol = TSSymbol(index)
            guard ts_language_symbol_type(grammar, symbol) == TSSymbolTypeRegular, let name = ts_language_symbol_name(grammar, symbol) else { return nil }
            return NodeKind(rawValue: String(cString: name))
        }
        tables[language] = made
        return made
    }
}

/// A node and what is around it, while `SyntaxTree.walk` is at it.
struct TreeVisit {
    let node: TSNode
    let kind: NodeKind
    /// From the top; the nodes without a `NodeKind` are left out.
    let ancestors: [(node: TSNode, kind: NodeKind)]
    let bytes: UnsafeBufferPointer<UInt8>

    var parent: (node: TSNode, kind: NodeKind)? { ancestors.last }

    func text(_ node: TSNode) -> String {
        let range = node.bytes
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[min(range.lowerBound, bytes.count)..<min(range.upperBound, bytes.count)]), as: UTF8.self)
    }

    /// Whether the node is the one in that field of its parent.
    func isField(_ name: String) -> Bool { parent?.node.child(name).map { ts_node_eq($0, node) } ?? false }
}

extension TSNode {
    var bytes: Range<Int> { Int(ts_node_start_byte(self))..<Int(ts_node_end_byte(self)) }
    var firstLine: Int { Int(ts_node_start_point(self).row) }
    var lastLine: Int { Int(ts_node_end_point(self).row) }

    func child(_ field: String) -> TSNode? {
        let child = ts_node_child_by_field_name(self, field, UInt32(field.utf8.count))
        return ts_node_is_null(child) ? nil : child
    }

    var namedChildren: [TSNode] { (0..<ts_node_named_child_count(self)).map { ts_node_named_child(self, $0) } }
}

extension SyntaxTree {
    /// Goes through the nodes that have a `NodeKind`, parents first, on a copy of the tree: drawing is not held up.
    func walk(_ visit: (TreeVisit) -> Void) {
        let table = NodeKind.table(for: language)
        withCopy { tree in
            text.withBytes { bytes in
                var cursor = ts_tree_cursor_new(ts_tree_root_node(tree))
                defer { ts_tree_cursor_delete(&cursor) }
                var ancestors: [(node: TSNode, kind: NodeKind)] = []
                // Whether the node at each depth was added to `ancestors`.
                var added: [Bool] = []
                while true {
                    let node = ts_tree_cursor_current_node(&cursor)
                    let symbol = Int(ts_node_symbol(node))
                    let kind = symbol < table.count ? table[symbol] : nil
                    if let kind { visit(TreeVisit(node: node, kind: kind, ancestors: ancestors, bytes: bytes)) }
                    if ts_tree_cursor_goto_first_child(&cursor) {
                        if let kind { ancestors.append((node, kind)) }
                        added.append(kind != nil)
                        continue
                    }
                    while !ts_tree_cursor_goto_next_sibling(&cursor) {
                        guard ts_tree_cursor_goto_parent(&cursor), let last = added.popLast() else { return }
                        if last { ancestors.removeLast() }
                    }
                }
            }
        }
    }
}
