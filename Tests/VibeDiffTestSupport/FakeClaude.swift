import Foundation
import VibeDiffCore

/// A stand-in `claude`: a `/bin/sh` script that prints the next step's output for each line it reads on stdin.
public struct FakeClaude {
    public struct Step {
        public var output: [String]
        public var errors: [String]
        /// Seconds between output lines.
        public var pause: Double
        /// Ends the fake with this code right after the step's output, without waiting for end of input.
        public var exitCode: Int32?

        public init(output: [String] = [], errors: [String] = [], pause: Double = 0, exitCode: Int32? = nil) {
            self.output = output
            self.errors = errors
            self.pause = pause
            self.exitCode = exitCode
        }
    }

    public struct UnreadableLine: Error, CustomStringConvertible {
        public let line: String
        public var description: String { "Not JSON on stdin: \(line.prefix(200))" }
    }

    private let start: Step
    private let steps: [Step]
    private let atEnd: Step
    private let initialize: Step
    private let exitCode: Int32

    public init(replaying fixture: Fixture) throws {
        enum Target { case start, step(Int), initialize, end }
        var start = Step(), steps: [Step] = [], end = Step(), initialize: Step?
        var exitCode: Int32 = 0
        var target = Target.start
        func add(_ text: String, error: Bool) {
            func append(_ step: inout Step) {
                if error { step.errors.append(text) } else { step.output.append(text) }
            }
            switch target {
            case .start: append(&start)
            case .step(let index): append(&steps[index])
            case .initialize: append(&initialize!)
            case .end: append(&end)
            }
        }
        for line in fixture.lines {
            switch line.direction {
            case "in":
                if line.json?["request"]?["subtype"]?.stringValue == "initialize" {
                    initialize = initialize ?? Step()
                    target = .initialize
                } else {
                    steps.append(Step())
                    target = .step(steps.count - 1)
                }
            case "out", "err":
                add(String(decoding: line.data ?? Data(), as: UTF8.self), error: line.direction == "err")
            case "note":
                switch line.json?["note"]?.stringValue {
                case "close": target = .end
                case "exit":
                    if case .number(let code)? = line.json?["code"] { exitCode = Int32(code) }
                default: break
                }
            default: break
            }
        }
        self.init(start: start, steps: steps, atEnd: end, initialize: initialize, exitCode: exitCode)
    }

    /// `initialize`: the answer to `initialize`; nil answers with the recorded one.
    public init(start: Step = .init(), steps: [Step], atEnd: Step = .init(), initialize: Step? = nil, exitCode: Int32 = 0) {
        self.start = start
        self.steps = steps
        self.atEnd = atEnd
        // The recorded answer to `initialize` (03 #3) when the scenario has none of its own.
        let recorded = (try? Fixture("03_initialize_control_request"))?.lines[2].data ?? Data()
        self.initialize = initialize ?? Step(output: [String(decoding: recorded, as: UTF8.self)])
        self.exitCode = exitCode
    }

    public func install(in folder: URL) throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try write(start, as: "start", in: folder)
        for (index, step) in steps.enumerated() {
            try write(step, as: String(index + 1), in: folder)
        }
        try write(atEnd, as: "end", in: folder)
        try write(initialize, as: "initialize", in: folder)
        let script = folder.appendingPathComponent("claude")
        try Self.script(exitCode: exitCode).write(to: script, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: script.path)
        return script
    }

    public func received(in folder: URL) throws -> [JSONValue] {
        let file = folder.appendingPathComponent("stdin.jsonl")
        guard let text = try? String(contentsOf: file, encoding: .utf8) else { return [] }
        return try text.split(separator: "\n").map { line in
            guard let value = try? JSONDecoder().decode(JSONValue.self, from: Data(line.utf8)) else {
                throw UnreadableLine(line: String(line))
            }
            return value
        }
    }

    public func arguments(in folder: URL) throws -> [String] {
        let text = try String(contentsOf: folder.appendingPathComponent("argv"), encoding: .utf8)
        return text.split(separator: "\n", omittingEmptySubsequences: false).dropLast().map(String.init)
    }

    public func sawEndOfInput(in folder: URL) -> Bool {
        FileManager.default.fileExists(atPath: folder.appendingPathComponent("eof").path)
    }

    private func write(_ step: Step, as name: String, in folder: URL) throws {
        func lines(_ items: [String]) -> Data { Data(items.map { $0 + "\n" }.joined().utf8) }
        if !step.output.isEmpty { try lines(step.output).write(to: folder.appendingPathComponent(name + ".out")) }
        if !step.errors.isEmpty { try lines(step.errors).write(to: folder.appendingPathComponent(name + ".err")) }
        if step.pause > 0 { try Data("\(step.pause)\n".utf8).write(to: folder.appendingPathComponent(name + ".pause")) }
        if let code = step.exitCode { try Data("\(code)\n".utf8).write(to: folder.appendingPathComponent(name + ".exit")) }
    }

    // `fds` lists the descriptors the script was started with.
    private static func script(exitCode: Int32) -> String {
        #"""
        #!/bin/sh
        here=$(cd "$(dirname "$0")" && pwd)
        ls /dev/fd > "$here/fds" 2>/dev/null
        : > "$here/argv"
        for argument in "$@"; do printf '%s\n' "$argument" >> "$here/argv"; done

        emit() {
            file="$here/$1"
            [ -f "$file.err" ] && cat "$file.err" >&2
            [ -f "$file.out" ] || return 0
            pause=0
            [ -f "$file.pause" ] && pause=$(cat "$file.pause")
            if [ -n "$2" ]; then
                sed "s/\"request_id\": *\"req_[0-9]*\"/\"request_id\":\"$2\"/g" "$file.out"
            else
                cat "$file.out"
            fi | if [ "$pause" = 0 ]; then cat; else
                first=1
                while IFS= read -r output; do
                    [ $first = 1 ] || sleep "$pause"
                    first=0
                    printf '%s\n' "$output"
                done
            fi
        }

        run_step() {
            emit "$1" "$2"
            [ -f "$here/$1.exit" ] && exit "$(cat "$here/$1.exit")"
            return 0
        }

        run_step start ""
        step=0
        while IFS= read -r line || [ -n "$line" ]; do
            printf '%s\n' "$line" >> "$here/stdin.jsonl"
            id=$(printf '%s\n' "$line" | sed -n 's/.*"request_id": *"\([A-Za-z0-9_-]*\)".*/\1/p')
            case $line in
                *'"subtype":"initialize"'*) run_step initialize "$id"; continue ;;
            esac
            step=$((step + 1))
            run_step "$step" "$id"
        done
        : > "$here/eof"
        emit end ""
        exit \#(exitCode)
        """#
    }
}
