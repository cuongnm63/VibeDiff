import Foundation
internal import CTreeSitter

/// A name or a path in the code that leads somewhere.
public struct CodeLink: Equatable, Sendable {
    /// From 0.
    public let line: Int
    /// In UTF-16 units of the line.
    public let range: Range<Int>
    public let name: String
    let reference: CodeReference
    /// It is the place where the name is defined.
    public let isDefinition: Bool
}

enum CodeReference: Equatable, Sendable {
    case binding(CodeBinding)
    /// `name` in `owner.name`, with the names in between, as `chat` in `api.chat.name`; without an owner there is no telling on what.
    case member(String, of: CodeBinding?, via: [String])
    /// `process.env.NAME`
    case environment(String)
}

/// What a name stands for in one file.
enum CodeBinding: Equatable, Sendable {
    /// Defined in this file. `byte` is where its name, or the node that has none, begins.
    case local(line: Int, byte: Int)
    case imported(module: String, name: String)
    case module(String)
}

private extension TSNode {
    var type: String { String(cString: ts_node_type(self)) }
    var parent: TSNode? {
        let parent = ts_node_parent(self)
        return ts_node_is_null(parent) ? nil : parent
    }

    /// Through a cursor: asking for one child after the other takes quadratic time.
    var children: [TSNode] {
        var cursor = ts_tree_cursor_new(self), found: [TSNode] = []
        defer { ts_tree_cursor_delete(&cursor) }
        guard ts_tree_cursor_goto_first_child(&cursor) else { return [] }
        repeat {
            let node = ts_tree_cursor_current_node(&cursor)
            if ts_node_is_named(node) { found.append(node) }
        } while ts_tree_cursor_goto_next_sibling(&cursor)
        return found
    }

    func child(ofType type: String) -> TSNode? { children.first { $0.type == type } }
    func isSame(_ other: TSNode?) -> Bool { other.map { ts_node_eq(self, $0) } ?? false }
    var local: CodeBinding { .local(line: firstLine, byte: bytes.lowerBound) }
}

/// Finds what names stand for, in a tree that is there while it is used.
private struct CodeScopes {
    let root: TSNode
    let bytes: UnsafeBufferPointer<UInt8>

    func text(_ node: TSNode) -> String {
        let range = node.bytes
        return String(decoding: UnsafeBufferPointer(rebasing: bytes[min(range.lowerBound, bytes.count)..<min(range.upperBound, bytes.count)]), as: UTF8.self)
    }

    func string(_ node: TSNode?) -> String? { node.map { String(text($0).dropFirst().dropLast()) } }

    func node(at byte: Int) -> TSNode? {
        let node = ts_node_named_descendant_for_byte_range(root, UInt32(byte), UInt32(byte + 1))
        return ts_node_is_null(node) ? nil : node
    }

    // MARK: The name at a place

    func reference(at byte: Int) -> (node: TSNode, name: String, reference: CodeReference)? {
        guard let found = node(at: byte) else { return nil }
        let leaf = found.type == "string_fragment" ? found.parent ?? found : found
        guard let parent = leaf.parent else { return nil }
        let name = text(leaf)
        if let variable = environmentVariable(leaf, parent) { return (leaf, variable, .environment(variable)) }
        func make(_ binding: CodeBinding?) -> (TSNode, String, CodeReference)? { binding.map { (leaf, name, .binding($0)) } }
        switch leaf.type {
        case "string", "template_string":
            guard let module = string(leaf), !module.isEmpty, !module.contains("${"), isModule(leaf, parent) else { return nil }
            return (leaf, module, .binding(.module(module)))
        case "identifier", "type_identifier", "shorthand_property_identifier", "shorthand_property_identifier_pattern":
            switch parent.type {
            case "import_specifier", "export_specifier":
                let outer = parent.child("name").map(text) ?? name
                if let module = statement(parent).flatMap({ string($0.child("source")) }) { return make(.imported(module: module, name: outer)) }
                return make(binding(outer, from: parent))
            case "namespace_export": return make(statement(parent).flatMap { string($0.child("source")) }.map(CodeBinding.module))
            case "nested_type_identifier" where leaf.isSame(parent.child("name")): return member(leaf, name, of: parent.child("module"))
            case "nested_identifier" where leaf.isSame(parent.child("property")): return member(leaf, name, of: parent.child("object"))
            // `<div>`
            case "jsx_opening_element", "jsx_closing_element", "jsx_self_closing_element": if name.first?.isLowercase == true { return nil }
            default: break
            }
            return make(binding(name, from: leaf))
        case "property_identifier", "private_property_identifier":
            if parent.type == "member_expression" { return member(leaf, name, of: parent.child("object")) }
            let isName = leaf.isSame(parent.child("name") ?? parent.child("property") ?? parent.child("key"))
            let isFunction = parent.type == "pair" && parent.child("value").map(CodeOutline.isFunction) == true
            return isName && (isFunction || ["method_definition", "public_field_definition", "field_definition"].contains(parent.type)) ? make(leaf.local) : nil
        default: return nil
        }
    }

    /// `process.env.NAME`, `process.env['NAME']`, `const { NAME } = process.env`, and the same with `import.meta.env`.
    private func environmentVariable(_ leaf: TSNode, _ parent: TSNode) -> String? {
        func isEnvironment(_ node: TSNode?) -> Bool { node.map { ["process.env", "import.meta.env"].contains(text($0)) } ?? false }
        switch (leaf.type, parent.type) {
        case ("property_identifier", "member_expression") where leaf.isSame(parent.child("property")): return isEnvironment(parent.child("object")) ? text(leaf) : nil
        case ("string", "subscript_expression"): return isEnvironment(parent.child("object")) ? string(leaf) : nil
        case ("shorthand_property_identifier_pattern", _), ("property_identifier", "pair_pattern"):
            var node = parent
            while ["pair_pattern", "object_assignment_pattern", "object_pattern"].contains(node.type), let next = node.parent { node = next }
            return node.type == "variable_declarator" && isEnvironment(node.child("value")) ? text(leaf) : nil
        default: return nil
        }
    }

    private func member(_ leaf: TSNode, _ name: String, of owner: TSNode?) -> (TSNode, String, CodeReference)? {
        guard let owner else { return nil }
        switch owner.type {
        case "identifier", "type_identifier":
            // Neither defined nor imported: `console.log`.
            guard let binding = binding(text(owner), from: owner) else { return nil }
            return (leaf, name, .member(name, of: binding, via: []))
        case "this":
            var node = leaf
            while let parent = node.parent {
                node = parent
                if ["class_declaration", "abstract_class_declaration", "class"].contains(node.type) { return (leaf, name, .member(name, of: (node.child("name") ?? node).local, via: [])) }
            }
            return (leaf, name, .member(name, of: nil, via: []))
        case "member_expression":
            // `api.chat.send`: what `api.chat` is comes first.
            guard let property = owner.child("property"), let (_, _, inner) = member(property, text(property), of: owner.child("object")) else { return nil }
            guard case .member(let between, let start?, let via) = inner else { return (leaf, name, .member(name, of: nil, via: [])) }
            return (leaf, name, .member(name, of: start, via: via + [between]))
        default: return (leaf, name, .member(name, of: nil, via: []))
        }
    }

    private func statement(_ node: TSNode) -> TSNode? {
        var node: TSNode? = node
        while let current = node, !["import_statement", "export_statement"].contains(current.type) { node = current.parent }
        return node
    }

    private func isModule(_ string: TSNode, _ parent: TSNode) -> Bool {
        if ["import_statement", "export_statement", "import_require_clause"].contains(parent.type) { return string.isSame(parent.child("source")) }
        guard parent.type == "arguments", let call = parent.parent, let called = call.child("function").map(text) else { return false }
        return ["require", "import", "require.resolve", "jest.mock", "jest.requireActual", "vi.mock", "vi.importActual"].contains(called)
    }

    // MARK: From a name to where it comes from

    /// The innermost one that can be seen from `node`.
    func binding(_ name: String, from node: TSNode) -> CodeBinding? {
        var current: TSNode? = node
        while let scope = current {
            if let found = binding(name, in: scope) { return found }
            current = scope.parent
        }
        return nil
    }

    private func binding(_ name: String, in scope: TSNode) -> CodeBinding? {
        if let parameters = scope.child("type_parameters"), let found = parameters.children.compactMap({ $0.child("name") }).first(where: { text($0) == name }) { return found.local }
        switch scope.type {
        case "program", "statement_block", "switch_case", "switch_default", "class_static_block":
            for statement in scope.children { if let found = declared(name, by: statement) { return found } }
        case "for_statement": return scope.child("initializer").flatMap { declared(name, by: $0) }
        case "for_in_statement": return scope.child("left").flatMap { bound(name, in: $0) }?.node.local
        case "catch_clause": return scope.child("parameter").flatMap { bound(name, in: $0) }?.node.local
        case "function_declaration", "generator_function_declaration", "function_expression", "generator_function", "arrow_function", "method_definition", "class":
            if let parameter = scope.child("parameter"), text(parameter) == name { return parameter.local }
            for parameter in scope.child("parameters")?.children ?? [] { if let found = bound(name, in: parameter) { return found.node.local } }
            if ["function_expression", "class"].contains(scope.type), let own = scope.child("name"), text(own) == name { return own.local }
        default: break
        }
        return nil
    }

    private func declared(_ name: String, by statement: TSNode) -> CodeBinding? {
        switch statement.type {
        case "export_statement": return statement.child("declaration").flatMap { declared(name, by: $0) }
        case "ambient_declaration", "expression_statement":
            return statement.children.lazy.compactMap { ["assignment_expression", "call_expression"].contains($0.type) ? nil : declared(name, by: $0) }.first
        case "lexical_declaration", "variable_declaration":
            for declarator in statement.children {
                guard let pattern = declarator.child("name"), let (node, key) = bound(name, in: pattern) else { continue }
                guard let module = declarator.child("value").flatMap(required) else { return node.local }
                return pattern.type == "identifier" ? .module(module) : key.map { .imported(module: module, name: $0) } ?? node.local
            }
            return nil
        case "import_statement": return imported(name, by: statement)
        default:
            guard let own = statement.child("name"), text(own) == name else { return nil }
            return own.local
        }
    }

    private func imported(_ name: String, by statement: TSNode) -> CodeBinding? {
        if let clause = statement.child(ofType: "import_require_clause"), let own = clause.child(ofType: "identifier"), text(own) == name {
            return string(clause.child("source")).map(CodeBinding.module)
        }
        guard let module = string(statement.child("source")), let clause = statement.child(ofType: "import_clause") else { return nil }
        for part in clause.children {
            switch part.type {
            case "identifier" where text(part) == name: return .imported(module: module, name: "default")
            case "namespace_import" where part.children.first.map(text) == name: return .module(module)
            case "named_imports":
                for specifier in part.children where (specifier.child("alias") ?? specifier.child("name")).map(text) == name {
                    return specifier.child("name").map { .imported(module: module, name: text($0)) }
                }
            default: break
            }
        }
        return nil
    }

    /// `require('./cart')`, also `await import('./cart')`.
    private func required(_ value: TSNode) -> String? {
        let call = value.type == "await_expression" ? value.children.first ?? value : value
        guard call.type == "call_expression", ["require", "import"].contains(call.child("function").map(text)),
              let argument = call.child("arguments")?.children.first, argument.type == "string" else { return nil }
        return string(argument)
    }

    /// The name in a pattern such as `{ a, b: [c = 1] }`; `key` is what it is called in the object it is taken from.
    private func bound(_ name: String, in pattern: TSNode, key: String? = nil) -> (node: TSNode, key: String?)? {
        switch pattern.type {
        case "identifier": return text(pattern) == name ? (pattern, key) : nil
        case "shorthand_property_identifier_pattern": return text(pattern) == name ? (pattern, name) : nil
        case "required_parameter", "optional_parameter": return pattern.child("pattern").flatMap { bound(name, in: $0) }
        case "assignment_pattern", "object_assignment_pattern": return pattern.child("left").flatMap { bound(name, in: $0, key: key) }
        case "pair_pattern": return pattern.child("value").flatMap { bound(name, in: $0, key: pattern.child("key").map(text)) }
        case "object_pattern", "array_pattern", "rest_pattern": return pattern.children.lazy.compactMap { bound(name, in: $0) }.first
        default: return nil
        }
    }

    // MARK: What a file gives to others

    /// What `import { name }` gets; otherwise the modules that the file passes on as a whole.
    func export(_ name: String) -> (binding: CodeBinding?, others: [String]) {
        var others: [String] = []
        for statement in root.children {
            if statement.type == "export_statement" {
                let module = string(statement.child("source"))
                if let clause = statement.child(ofType: "export_clause") {
                    for specifier in clause.children where (specifier.child("alias") ?? specifier.child("name")).map(text) == name {
                        guard let inner = specifier.child("name").map(text) else { continue }
                        if let module { return (.imported(module: module, name: inner), []) }
                        return (binding(inner, in: root) ?? specifier.local, [])
                    }
                } else if let module {
                    guard let namespace = statement.child(ofType: "namespace_export") else { others.append(module); continue }
                    if namespace.children.first.map(text) == name { return (.module(module), []) }
                } else if name == "default", !(0..<ts_node_child_count(statement)).allSatisfy({ ts_node_child(statement, $0).type != "default" }) {
                    return (exported(statement.child("value") ?? statement.child("declaration")) ?? statement.local, [])
                }
            } else if statement.type == "expression_statement", let assignment = statement.children.first, assignment.type == "assignment_expression",
                      let left = assignment.child("left").map(text), let right = assignment.child("right") {
                if left == "exports.\(name)" || left == "module.exports.\(name)" { return (exported(right) ?? statement.local, []) }
                if left == "module.exports", name == "default" { return (exported(right) ?? statement.local, []) }
            }
        }
        return (name == "default" ? nil : binding(name, in: root), others)
    }

    /// What stands behind an exported value: `Button` in `memo(forwardRef(Button))`.
    private func exported(_ value: TSNode?) -> CodeBinding? {
        guard let value else { return nil }
        switch value.type {
        case "identifier": return binding(text(value), in: root)
        case "call_expression": return value.child("arguments")?.children.lazy.compactMap { exported($0) }.first
        case "as_expression", "satisfies_expression", "parenthesized_expression": return value.children.first.flatMap(exported)
        default: return value.child("name")?.local
        }
    }

    // MARK: Members

    /// `name` of the class, enum, object or type whose name begins at `byte`.
    func member(_ name: String, ofNameAt byte: Int) -> CodeBinding? {
        guard let found = node(at: byte) else { return nil }
        let holder = ["identifier", "type_identifier", "property_identifier"].contains(found.type) ? found.parent ?? found : found
        let owner = ["identifier", "type_identifier"].contains(found.type) ? text(found) : nil
        if let body = body(holder) {
            for part in body.children {
                let key = part.child("name") ?? part.child("property") ?? part.child("key") ?? part
                if ["property_identifier", "private_property_identifier", "shorthand_property_identifier", "string"].contains(key.type), [text(key), string(key)].contains(name) {
                    if key.type == "shorthand_property_identifier" || part.child("value")?.type == "identifier",
                       let target = binding(key.type == "shorthand_property_identifier" ? name : text(part.child("value")!), from: body) { return target }
                    return key.local
                }
                if part.type == "export_statement" || part.child("name")?.type.hasSuffix("identifier") == true, let found = declared(name, by: part) { return found }
            }
        }
        // `Menu.Item = Item`
        guard let owner else { return nil }
        for statement in root.children where statement.type == "expression_statement" {
            guard let assignment = statement.children.first, assignment.type == "assignment_expression", assignment.child("left").map(text) == "\(owner).\(name)" else { continue }
            return assignment.child("right").flatMap(exported) ?? statement.local
        }
        return nil
    }

    /// Lines where an object has a function of this name: `send: () => …`.
    func functionProperties(named name: String) -> [Int] {
        let key = Array(name.utf8)
        guard !key.isEmpty, bytes.count >= key.count else { return [] }
        var lines: [Int] = [], start = 0
        while let found = bytes[start...].firstIndex(of: key[0]), found + key.count <= bytes.count {
            start = found + 1
            guard bytes[found..<(found + key.count)].elementsEqual(key), let node = node(at: found), node.type == "property_identifier", node.bytes.lowerBound == found, text(node) == name,
                  let pair = node.parent, pair.type == "pair", node.isSame(pair.child("key")), pair.child("value").map(CodeOutline.isFunction) == true else { continue }
            lines.append(node.firstLine)
        }
        return lines
    }

    private func body(_ holder: TSNode) -> TSNode? {
        if let body = holder.child("body"), body.type != "statement_block" || holder.type == "internal_module" || holder.type == "module" { return body }
        var value = holder.child("value")
        while let inner = value, inner.type != "object" {
            switch inner.type {
            case "as_expression", "satisfies_expression", "parenthesized_expression": value = inner.children.first
            // `Object.freeze({ … })`
            case "call_expression": value = inner.child("arguments")?.children.first
            default: return inner.type == "object_type" ? inner : nil
            }
        }
        return value
    }
}

extension SyntaxTree {
    private func withScopes<Result>(_ body: (CodeScopes) -> Result) -> Result {
        withCopy { tree in text.withBytes { body(CodeScopes(root: ts_tree_root_node(tree), bytes: $0)) } }
    }

    /// What is written at a place, when it leads somewhere.
    public func link(line: Int, utf16Offset: Int) -> CodeLink? {
        guard [.javascript, .typescript, .tsx].contains(language), line >= 0, line < text.count, utf16Offset >= 0 else { return nil }
        let content = text[line], start = text.byteOffset(ofLine: line)
        guard utf16Offset < content.utf16.count else { return nil }
        let index = content.utf16.index(content.startIndex, offsetBy: utf16Offset)
        let byte = start + content.utf8.distance(from: content.startIndex, to: index)
        return withScopes { scopes in
            guard let (node, name, reference) = scopes.reference(at: byte), node.firstLine == line, node.lastLine == line else { return nil }
            func offset(_ byte: Int) -> Int { content.utf16.distance(from: content.startIndex, to: content.utf8.index(content.startIndex, offsetBy: byte - start)) }
            return CodeLink(line: line, range: offset(node.bytes.lowerBound)..<offset(node.bytes.upperBound), name: name, reference: reference,
                            isDefinition: reference == .binding(.local(line: line, byte: node.bytes.lowerBound)))
        }
    }

    func export(_ name: String) -> (binding: CodeBinding?, others: [String]) { withScopes { $0.export(name) } }
    func functionProperties(named name: String) -> [Int] { withScopes { $0.functionProperties(named: name) } }
    func member(_ name: String, ofNameAt byte: Int) -> CodeBinding? { withScopes { $0.member(name, ofNameAt: byte) } }
}
