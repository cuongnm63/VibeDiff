import Foundation
internal import CTreeSitter

/// A compiled highlight query of one language, shared by every tree of that language.
final class HighlightQuery: @unchecked Sendable {
    let query: OpaquePointer
    /// The kind of each capture name; nil for names that are not colored.
    let kinds: [TokenKind?]
    // The C API does not evaluate predicates; these are the ones the queries use.
    private let predicates: [[Predicate]]

    private enum Predicate {
        case match(capture: UInt32, NSRegularExpression, negated: Bool)
        case equals(capture: UInt32, String, negated: Bool)
        case anyOf(capture: UInt32, Set<String>)
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var cache: [Language: HighlightQuery] = [:]

    static func shared(for language: Language) -> HighlightQuery? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[language] { return cached }
        guard let made = HighlightQuery(language) else { return nil }
        cache[language] = made
        return made
    }

    static func grammar(_ language: Language) -> OpaquePointer {
        switch language {
        case .javascript: tree_sitter_javascript()
        case .typescript: tree_sitter_typescript()
        case .tsx: tree_sitter_tsx()
        case .css: tree_sitter_css()
        case .scss: tree_sitter_scss()
        case .json: tree_sitter_json()
        }
    }

    // Later patterns win, so a language's own file comes after the one it builds on.
    private static func source(_ language: Language) -> String {
        let files: [[UInt8]] = switch language {
        case .javascript: [PackageResources.javascript_scm, PackageResources.jsx_scm]
        case .typescript: [PackageResources.javascript_scm, PackageResources.typescript_scm]
        case .tsx: [PackageResources.javascript_scm, PackageResources.typescript_scm, PackageResources.jsx_scm]
        case .css: [PackageResources.css_scm]
        case .scss: [PackageResources.css_scm, PackageResources.scss_scm]
        case .json: [PackageResources.json_scm]
        }
        return files.map { String(decoding: $0, as: UTF8.self) }.joined(separator: "\n")
    }

    private init?(_ language: Language) {
        let source = Self.source(language)
        var errorOffset: UInt32 = 0
        var errorType = TSQueryErrorNone
        guard let query = source.withCString({ ts_query_new(Self.grammar(language), $0, UInt32(strlen($0)), &errorOffset, &errorType) })
        else { return nil }
        self.query = query
        kinds = (0..<ts_query_capture_count(query)).map { Self.kind(ofCapture: Self.captureName($0, in: query)) }
        predicates = (0..<ts_query_pattern_count(query)).map { Self.predicates(of: $0, in: query) }
    }

    deinit { ts_query_delete(query) }

    private static func captureName(_ id: UInt32, in query: OpaquePointer) -> String {
        var length: UInt32 = 0
        return string(ts_query_capture_name_for_id(query, id, &length), length)
    }

    private static func string(_ pointer: UnsafePointer<CChar>?, _ length: UInt32) -> String {
        guard let pointer else { return "" }
        return String(decoding: UnsafeBufferPointer(start: UnsafeRawPointer(pointer).assumingMemoryBound(to: UInt8.self), count: Int(length)), as: UTF8.self)
    }

    private static func kind(ofCapture name: String) -> TokenKind? {
        let head = name.split(separator: ".", maxSplits: 1).first.map(String.init) ?? name
        switch head {
        case "comment": return .comment
        case "string", "escape": return .string
        case "number": return .number
        case "constant": return name == "constant" ? .constant : .keyword
        case "keyword": return .keyword
        case "operator": return .operator
        case "punctuation": return .punctuation
        case "function": return .function
        case "constructor", "type": return .type
        case "property": return .property
        case "tag": return .tag
        case "attribute": return .attribute
        case "variable", "embedded": return .variable
        default: return nil
        }
    }

    private static func predicates(of pattern: UInt32, in query: OpaquePointer) -> [Predicate] {
        var count: UInt32 = 0
        guard let steps = ts_query_predicates_for_pattern(query, pattern, &count) else { return [] }
        func text(_ step: TSQueryPredicateStep) -> String {
            var length: UInt32 = 0
            return string(ts_query_string_value_for_id(query, step.value_id, &length), length)
        }
        var result: [Predicate] = []
        var index = 0
        while index < Int(count) {
            var end = index
            while end < Int(count), steps[end].type != TSQueryPredicateStepTypeDone { end += 1 }
            let step = Array(UnsafeBufferPointer(start: steps + index, count: end - index))
            index = end + 1
            guard step.count >= 3, step[0].type == TSQueryPredicateStepTypeString,
                  step[1].type == TSQueryPredicateStepTypeCapture else { continue }
            let capture = step[1].value_id
            let arguments = step[2...].filter { $0.type == TSQueryPredicateStepTypeString }.map(text)
            switch text(step[0]) {
            case "match?", "not-match?":
                if let pattern = arguments.first, let expression = try? NSRegularExpression(pattern: pattern) {
                    result.append(.match(capture: capture, expression, negated: text(step[0]) == "not-match?"))
                }
            case "eq?", "not-eq?":
                if step[2].type == TSQueryPredicateStepTypeString {
                    result.append(.equals(capture: capture, arguments[0], negated: text(step[0]) == "not-eq?"))
                }
            case "any-of?": result.append(.anyOf(capture: capture, Set(arguments)))
            default: break
            }
        }
        return result
    }

    func accepts(pattern: Int, captures: UnsafeBufferPointer<TSQueryCapture>, in bytes: UnsafeBufferPointer<UInt8>) -> Bool {
        let list = predicates[pattern]
        if list.isEmpty { return true }
        func nodeText(_ capture: UInt32) -> [String] {
            captures.filter { $0.index == capture }.map {
                let start = Int(ts_node_start_byte($0.node))
                let end = min(bytes.count, Int(ts_node_end_byte($0.node)))
                return String(decoding: UnsafeBufferPointer(rebasing: bytes[min(start, end)..<end]), as: UTF8.self)
            }
        }
        for predicate in list {
            switch predicate {
            case .match(let capture, let expression, let negated):
                for value in nodeText(capture) where (expression.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil) == negated { return false }
            case .equals(let capture, let expected, let negated):
                for value in nodeText(capture) where (value == expected) == negated { return false }
            case .anyOf(let capture, let allowed):
                for value in nodeText(capture) where !allowed.contains(value) { return false }
            }
        }
        return true
    }
}
