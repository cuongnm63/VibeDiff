import Foundation

/// Colors line by line for what has no grammar here: shell scripts, YAML and `.env` files. It knows as much of the languages as their colors need.
public struct LineColors: Sendable {
    public enum Kind: Sendable {
        case environment, shell, yaml

        /// `firstLine` can name the shell of a file without an extension.
        public init?(path: String, firstLine: Substring = "") {
            guard Language(path: path) == nil else { return nil }
            let name = (path as NSString).lastPathComponent.lowercased()
            if ["yml", "yaml"].contains((name as NSString).pathExtension) { self = .yaml; return }
            if ShellScript.isOne(path) || [".bashrc", ".bash_profile", ".bash_aliases", ".profile", ".zshrc", ".zprofile", ".zshenv"].contains(name) { self = .shell; return }
            if name.contains(".env") { self = .environment; return }
            guard firstLine.contains(/^#!.*\b(?:sh|bash|zsh|ksh|dash)\b/) else { return nil }
            self = .shell
        }

        /// After a code fence's opening backticks.
        public init?(markdownHint: String) {
            switch markdownHint.split(whereSeparator: \.isWhitespace).first?.lowercased() {
            case "sh", "bash", "zsh", "shell", "console", "shellsession", "terminal": self = .shell
            case "yaml", "yml": self = .yaml
            case "env", "dotenv": self = .environment
            default: return nil
            }
        }
    }

    /// What is still open where a line begins.
    private struct State: Sendable, Equatable {
        enum Mode: Sendable, Equatable {
            case plain, singleQuoted, doubleQuoted
            /// Up to a line with only `end`.
            case heredoc(end: [UInt16], dropsTabs: Bool, isLiteral: Bool)
            /// A YAML text whose lines stand further right than `parent`.
            case block(parent: Int)
        }
        var mode = Mode.plain
        /// Open brackets of YAML.
        var depth = 0
        /// The line before ended with a backslash.
        var isContinued = false
    }

    public let text: TextLines
    public let kind: Kind
    /// By line.
    private let states: [State]

    /// nil for a file over the limit of the syntax trees.
    public init?(_ text: TextLines, kind: Kind) {
        guard text.text.utf8.count <= SyntaxTree.byteLimit else { return nil }
        self.text = text
        self.kind = kind
        guard kind != .environment else { states = []; return }
        var state = State(), states: [State] = []
        states.reserveCapacity(text.count)
        for line in 0..<text.count {
            states.append(state)
            _ = Self.scan(text[line], kind, &state)
        }
        self.states = states
    }

    /// One array per line, as `SyntaxTree.spans`.
    public func spans(in lines: Range<Int>) -> [[TokenSpan]] {
        lines.map { line in
            guard line >= 0, line < text.count else { return [] }
            var state = states.isEmpty ? State() : states[line]
            return Self.scan(text[line], kind, &state)
        }
    }

    private static func scan(_ line: Substring, _ kind: Kind, _ state: inout State) -> [TokenSpan] {
        let units = Array(line.utf16)
        guard units.count <= SyntaxTree.maxLineLength else { return [] }
        switch kind {
        case .environment: return EnvironmentFiles.spans(in: line)
        case .shell: return shell(units, &state)
        case .yaml: return yaml(units, &state)
        }
    }

    // MARK: Parts of a line

    private struct Line {
        let units: [UInt16]
        var index = 0
        var spans: [TokenSpan] = []

        init(_ units: [UInt16]) { self.units = units }

        var isAtEnd: Bool { index >= units.count }
        var rest: ArraySlice<UInt16> { units[min(index, units.count)...] }
        /// What is not ASCII means nothing here. Whole characters would be ten times slower.
        func at(_ index: Int) -> Unicode.Scalar? { index >= 0 && index < units.count ? units[index] < 0x80 ? Unicode.Scalar(UInt8(units[index])) : "\u{FFFD}" : nil }
        func text(_ start: Int, _ end: Int) -> String { String(decoding: units[start..<end], as: UTF16.self) }
        func isBlank(_ index: Int) -> Bool { index < 0 || index >= units.count || units[index] == 0x20 || units[index] == 0x09 || units[index] == 0x0D }

        mutating func add(_ start: Int, _ end: Int, _ kind: TokenKind) {
            guard start < end else { return }
            if let last = spans.last, last.kind == kind, last.utf16Range.upperBound == start {
                spans[spans.count - 1] = TokenSpan(utf16Range: last.utf16Range.lowerBound..<end, kind: kind)
            } else {
                spans.append(TokenSpan(utf16Range: start..<end, kind: kind))
            }
        }

        /// Where the value of `name=`, `name+=` or `name[1]=` begins.
        func value(after name: Int, before end: Int) -> Int? {
            var index = name
            if at(index) == "[" {
                while index < end, at(index) != "]" { index += 1 }
                index += 1
            }
            if at(index) == "+" { index += 1 }
            return index < end && at(index) == "=" ? index + 1 : nil
        }

        mutating func comment() {
            add(index, units.count, .comment)
            index = units.count
        }

        /// The end of `$name`, `$1`, `$?` or `${…}` at `start`; nil for `$(` and a lone `$`.
        func variable(at start: Int) -> Int? {
            guard at(start) == "$", let next = at(start + 1) else { return nil }
            if next == "{" {
                var depth = 0
                for index in (start + 1)..<units.count {
                    if at(index) == "{" { depth += 1 }
                    if at(index) == "}" { depth -= 1 }
                    if depth == 0 { return index + 1 }
                }
                return units.count
            }
            if next.isDigit || "@*#?$!-".unicodeScalars.contains(next) { return start + 2 }
            var end = start + 1
            while at(end)?.isInName == true { end += 1 }
            return end > start + 1 ? end : nil
        }

        /// Colors up to the closing quote; false if the line ends first. `start`: that of the color, with the opening quote.
        mutating func string(from start: Int, until quote: Unicode.Scalar?, escapes: Bool, hasVariables: Bool) -> Bool {
            var from = start
            while !isAtEnd {
                let unit = at(index)
                if escapes, unit == "\\" { index = min(index + 2, units.count); continue }
                if let quote, unit == quote {
                    index += 1
                    add(from, index, .string)
                    return true
                }
                if hasVariables, let end = variable(at: index) {
                    add(from, index, .string)
                    add(index, end, .property)
                    (index, from) = (end, end)
                    continue
                }
                index += 1
            }
            add(from, units.count, .string)
            return false
        }
    }

    // MARK: Shell

    private static let keywords: Set<String> = ["if", "then", "elif", "else", "fi", "for", "while", "until", "do", "done", "case", "esac", "in", "select", "function", "time", "!",
                                                "return", "exit", "break", "continue", "shift", "source", "set", "unset", "eval", "exec", "trap", "alias"]
    private static let declaring: Set<String> = ["export", "local", "declare", "readonly", "typeset"]
    /// A command follows.
    private static let leading: Set<String> = ["if", "then", "elif", "else", "while", "until", "do", "time", "!", "exec"]

    private static func shell(_ units: [UInt16], _ state: inout State) -> [TokenSpan] {
        var line = Line(units)
        if case .heredoc(let end, let dropsTabs, let isLiteral) = state.mode {
            if Array(dropsTabs ? units.drop { $0 == 0x09 } : units[...]) == end {
                state.mode = .plain
                line.add(0, units.count, .string)
            } else {
                _ = line.string(from: 0, until: nil, escapes: !isLiteral, hasVariables: !isLiteral)
            }
            return line.spans
        }
        var expectsCommand = !state.isContinued, afterAssignment = false, declares = false, takesIn = false, parentheses = 0
        var heredoc: State.Mode?
        state.isContinued = false
        /// False when the string goes on below.
        func quoted(_ quote: Unicode.Scalar, from start: Int) -> Bool {
            let isDouble = quote == "\""
            guard line.string(from: start, until: quote, escapes: isDouble, hasVariables: isDouble) else {
                state.mode = isDouble ? .doubleQuoted : .singleQuoted
                return false
            }
            state.mode = .plain
            return true
        }
        if state.mode != .plain {
            expectsCommand = false
            guard quoted(state.mode == .doubleQuoted ? "\"" : "'", from: 0) else { return line.spans }
        }
        while let unit = line.at(line.index) {
            let start = line.index
            switch unit {
            case " ", "\t", "\r":
                line.index += 1
                if afterAssignment { (expectsCommand, afterAssignment) = (true, false) }
            case "#" where start == 0 || line.isBlank(start - 1) || line.at(start - 1)!.endsWord:
                line.comment()
            case "\\":
                state.isContinued = start == units.count - 1
                line.index += 2
                if !state.isContinued { expectsCommand = false }
            case "\"", "'":
                line.index += 1
                guard quoted(unit, from: start) else { return line.spans }
                expectsCommand = false
            case "$":
                if let end = line.variable(at: start) {
                    line.add(start, end, .property)
                    line.index = end
                    expectsCommand = false
                } else {
                    line.index += 1
                }
            case "(":
                let isArray = line.at(start - 1) == "=", isSum = line.at(start + 1) == "("
                line.index += isSum ? 2 : 1
                parentheses += isSum ? 2 : 1
                (expectsCommand, afterAssignment) = (!isArray && !isSum, false)
            case ")":
                line.index += 1
                // One that was not opened ends a pattern of `case`.
                expectsCommand = parentheses == 0
                parentheses = max(0, parentheses - 1)
            case ";", "|", "&", "`":
                line.index += 1
                if unit == "&", line.at(start - 1) == ">" || line.at(start + 1) == ">" { break }
                (expectsCommand, afterAssignment, declares) = (true, false, false)
            case "<", ">":
                line.index += 1
                guard unit == "<", line.at(start + 1) == "<" else { break }
                line.index += 1
                if line.at(start + 2) == "<" { line.index += 1; break }
                if let found = heredocStart(&line) { heredoc = found }
            default:
                var end = start
                while let next = line.at(end), !next.endsWord { end += 1 }
                let word = line.text(start, end)
                line.index = end
                var nameEnd = start
                while nameEnd < end, line.at(nameEnd)!.isInName { nameEnd += 1 }
                let isName = nameEnd > start && !unit.isDigit
                if end > start, (start..<end).allSatisfy({ line.at($0)!.isDigit }), !expectsCommand {
                    line.add(start, end, .number)
                } else if word == "{" {
                    expectsCommand = true
                } else if expectsCommand || declares, isName, let valueStart = line.value(after: nameEnd, before: end) {
                    line.add(start, nameEnd, .property)
                    line.index = valueStart
                    (afterAssignment, expectsCommand) = (!declares, false)
                } else if declares {
                    if isName, nameEnd == end { line.add(start, end, .property) }
                } else if expectsCommand {
                    expectsCommand = false
                    if parentheses == 0, line.units[start...].prefix(while: { ![0x20, 0x28, 0x3B, 0x22, 0x27].contains($0) }).contains(0x29) { break }
                    if declaring.contains(word) {
                        line.add(start, end, .keyword)
                        declares = true
                    } else if keywords.contains(word) {
                        line.add(start, end, .keyword)
                        expectsCommand = leading.contains(word)
                        takesIn = ["for", "case", "select"].contains(word)
                    } else if isName || unit.isDigit || "./~@%+-".unicodeScalars.contains(unit) {
                        line.add(start, end, .function)
                    }
                } else if takesIn, word == "in" {
                    line.add(start, end, .keyword)
                    takesIn = false
                }
            }
        }
        if let heredoc { state.mode = heredoc }
        return line.spans
    }

    /// After `<<`.
    private static func heredocStart(_ line: inout Line) -> State.Mode? {
        var index = line.index
        let dropsTabs = line.at(index) == "-"
        if dropsTabs { index += 1 }
        while index < line.units.count, line.isBlank(index) { index += 1 }
        let quote = line.at(index).flatMap { $0 == "'" || $0 == "\"" ? $0 : nil }
        if quote != nil { index += 1 }
        let start = index
        while let next = line.at(index), quote.map({ next != $0 }) ?? next.isInName { index += 1 }
        // `1 << 2` is a sum.
        guard start < index, quote != nil || line.at(start)?.isDigit == false else { return nil }
        let end = Array(line.units[start..<index])
        if quote != nil, !(index >= line.units.count) { index += 1 }
        line.add(quote == nil ? start : start - 1, index, .string)
        line.index = index
        return .heredoc(end: end, dropsTabs: dropsTabs, isLiteral: quote != nil)
    }

    // MARK: YAML

    private static func yaml(_ units: [UInt16], _ state: inout State) -> [TokenSpan] {
        var line = Line(units)
        let indent = units.prefix { $0 == 0x20 || $0 == 0x09 }.count
        guard indent < units.count else { return [] }
        if case .block(let parent) = state.mode {
            if indent > parent {
                line.add(indent, units.count, .string)
                return line.spans
            }
            state.mode = .plain
        }
        func quoted(_ quote: Unicode.Scalar, from start: Int) -> Bool {
            guard line.string(from: start, until: quote, escapes: quote == "\"", hasVariables: false) else {
                state.mode = quote == "\"" ? .doubleQuoted : .singleQuoted
                return false
            }
            state.mode = .plain
            return true
        }
        func endsKey(_ index: Int) -> Bool { line.at(index) == ":" && (line.isBlank(index + 1) || state.depth > 0 && line.at(index + 1)!.isFlow) }
        line.index = indent
        if state.mode != .plain {
            guard quoted(state.mode == .doubleQuoted ? "\"" : "'", from: indent) else { return line.spans }
        } else if indent == 0, ["---", "..."].contains(line.text(0, min(3, units.count))), line.isBlank(3) {
            line.add(0, 3, .keyword)
            line.index = 3
        } else if line.at(0) == "%" {
            line.comment()
        }
        // Where the key or the dash stands that a text below belongs to.
        var parent = -1, hasScalar = false
        while let unit = line.at(line.index) {
            let start = line.index
            switch unit {
            case " ", "\t", "\r", ":", ",":
                line.index += 1
            case "#" where line.isBlank(start - 1):
                line.comment()
            case "-" where !hasScalar && state.depth == 0 && line.isBlank(start + 1), "?" where !hasScalar && line.isBlank(start + 1):
                parent = start
                line.index += 1
            case "[", "{":
                state.depth += 1
                line.index += 1
            case "]", "}":
                state.depth = max(0, state.depth - 1)
                line.index += 1
            case "\"", "'":
                let before = line.spans.count
                line.index += 1
                hasScalar = true
                guard quoted(unit, from: start) else { return line.spans }
                if endsKey(line.index) {
                    line.spans.removeSubrange(before...)
                    line.add(start, line.index, .property)
                    if state.depth == 0 { parent = start }
                }
            case "&", "*", "!":
                while let next = line.at(line.index), !line.isBlank(line.index), state.depth == 0 || !next.isFlow { line.index += 1 }
                line.add(start, line.index, .type)
            case "|" where state.depth == 0, ">" where state.depth == 0:
                line.index += 1
                while let next = line.at(line.index), next.isDigit || next == "+" || next == "-" { line.index += 1 }
                state.mode = .block(parent: parent)
            default:
                var end = start
                while let next = line.at(end), !endsKey(end), !(next == "#" && line.isBlank(end - 1)), state.depth == 0 || !next.isFlow { end += 1 }
                let isKey = endsKey(end)
                line.index = end
                while end > start, line.isBlank(end - 1) { end -= 1 }
                hasScalar = true
                if isKey, state.depth == 0 { parent = start }
                line.add(start, end, isKey ? .property : valueKind(line.text(start, end)))
            }
        }
        return line.spans
    }

    private static func valueKind(_ value: String) -> TokenKind {
        if ["true", "false", "null", "yes", "no", "on", "off", "~"].contains(value.lowercased()) { return .keyword }
        return value.first.map { $0.isNumber || "+-.".contains($0) } == true && Double(value.replacingOccurrences(of: "_", with: "")) != nil ? .number : .string
    }
}

private extension Unicode.Scalar {
    var isDigit: Bool { value >= 0x30 && value <= 0x39 }
    var isInName: Bool { isDigit || value >= 0x41 && value <= 0x5A || value >= 0x61 && value <= 0x7A || value == 0x5F }
    /// Of a word of the shell.
    var endsWord: Bool {
        switch self {
        case " ", "\t", "\r", ";", "|", "&", "(", ")", "<", ">", "`", "\"", "'", "$", "\\": true
        default: false
        }
    }
    /// The marks of a YAML list or map in one line.
    var isFlow: Bool { self == "," || self == "[" || self == "]" || self == "{" || self == "}" }
}
