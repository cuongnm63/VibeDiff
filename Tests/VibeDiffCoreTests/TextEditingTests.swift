import Foundation
import Testing
@testable import VibeDiffCore

struct TextEditingTests {
    private func edited(_ text: String, _ old: String, _ new: String) -> TextEdit {
        let range = text.range(of: old)!
        let start = text.utf8.distance(from: text.startIndex, to: range.lowerBound)
        return TextEdit(range: start..<(start + old.utf8.count), text: new)
    }

    @Test func placesCountInTheUnitsOfTheirSide() {
        let lines = TextLines("a\nti\u{1EBF}ng 🍵 x\n")
        let offset = lines.utf8Offset(line: 1, utf16Offset: 8)
        #expect(lines.string(inUTF8: lines.utf8Offset(line: 1, utf16Offset: 0)..<offset) == "ti\u{1EBF}ng 🍵")
        #expect(lines.place(ofUTF8: offset) == (1, 8))
        #expect(lines.utf8Offset(ofUTF16: lines.utf16Offset(ofUTF8: offset)) == offset)
        #expect(lines.utf8Offset(line: 0, utf16Offset: .max) == 1 && lines.utf8Offset(line: 9, utf16Offset: 0) == lines.text.utf8.count)
        #expect(TextLines("").place(ofUTF8: 0) == (0, 0))
    }

    @Test func knowsLineEndsAndIndentation() {
        #expect(TextLines("a\r\nb\r\n").newline == "\r\n" && TextLines("a\nb").newline == "\n" && TextLines("").newline == "\n")
        #expect(TextLines("a {\n    b\n        c\n}").indentation == "    " && TextLines("a\n\tb").indentation == "\t" && TextLines("/**\n * a\n */").indentation == "  ")
    }

    @Test(arguments: [("three", "3"), ("three\n", ""), ("two", "one more\ntwo"), ("two\nthree\nfour", "x"), ("five\n", "five\nsix\n"), ("one\ntwo\nthree\nfour\nfive\n", "")])
    func changesStayRight(_ old: String, _ new: String) {
        let base = TextLines("one\ntwo\nthree\nfour\nfive\n")
        let first = FileDiff(old: base, new: base, hunks: []).applying(edited(base.text, old, new))
        #expect(first.isConsistent && first.new.text == base.text.replacingOccurrences(of: old, with: new))
        // On top of another change, and back.
        let changed = FileDiff(old: base, new: base, hunks: []).applying(edited(base.text, "one", "1\n1b"))
        #expect(changed.isConsistent && changed.hunks == [Hunk(old: 0..<1, new: 0..<2)])
        #expect(changed.applying(edited(changed.new.text, "five", "5")).hunks == [Hunk(old: 0..<1, new: 0..<2), Hunk(old: 4..<5, new: 5..<6)])
        #expect(changed.applying(edited(changed.new.text, "1\n1b", "one")).hunks.isEmpty)
    }

    @Test func anEmptyFileHasALineToTypeIn() {
        let empty = FileDiff(old: TextLines(""), new: TextLines(""), hunks: []).orEmptyLine
        #expect(empty.new.count == 1 && empty.applying(TextEdit(range: 0..<0, text: "a")).new.text == "a\n")
    }

    @Test func undoTakesBackWhatIsOneStep() throws {
        var history = EditHistory(), text = TextLines("ab\n")
        let start = ContinuousClock.now
        func type(_ edit: TextEdit, after seconds: Double) {
            let new = text.applying(edit)
            history.note(edit, in: text, giving: new, selection: edit.range, at: start + .seconds(seconds))
            text = new
        }
        type(TextEdit(range: 2..<2, text: "c"), after: 0)
        type(TextEdit(range: 3..<3, text: "e"), after: 0.1)
        // As an input method adds an accent.
        type(TextEdit(range: 3..<4, text: "\u{EA}"), after: 0.2)
        type(TextEdit(range: 5..<5, text: "x"), after: 5)
        #expect(text.text == "abc\u{EA}x\n")
        let last = history.undo(text)
        text = text.applying(try #require(last).undoing)
        #expect(text.text == "abc\u{EA}\n")
        let first = history.undo(text)
        text = text.applying(try #require(first).undoing)
        #expect(text.text == "ab\n" && !history.canUndo(text) && history.canRedo(text))
        let again = history.redo(text)
        text = text.applying(try #require(again).redoing)
        #expect(text.text == "abc\u{EA}\n")
        #expect(!history.canUndo(TextLines("other\n")) && !history.canRedo(TextLines("other\n")))
    }

    @Test(arguments: [("0", "\"tea\""), ("let", "const"), ("}\n", "}\n// end\n"), ("(a)", "(a, b /* c"), ("\n  let", "\n  /* let")])
    func aTreeThatFollowsIsLikeANewOne(_ old: String, _ new: String) throws {
        let before = TextLines("export function total(a) {\n  let sum = 0\n  return sum\n}\n"), edit = edited(before.text, old, new)
        let after = before.applying(edit)
        let tree = try #require(SyntaxTree(before, language: .typescript))
        let followed = try #require(SyntaxTree(after, after: edit, in: tree))
        let fresh = try #require(SyntaxTree(after, language: .typescript))
        #expect(followed.spans(in: 0..<after.count) == fresh.spans(in: 0..<after.count))
    }
}

@Suite(.serialized) @MainActor struct TypingTests {
    private func opened(_ repo: TemporaryRepo, _ path: String) async throws -> ProjectModel {
        let model = ProjectModel(folder: repo.root, scratchDirectory: repo.container) { client, file, base in try await client.load(file, since: base) }
        model.start()
        #expect(await eventually { model.hasList })
        model.open(path: path)
        #expect(await eventually { model.loaded != nil })
        return model
    }

    private func disk(_ repo: TemporaryRepo, _ path: String) -> Data? { try? Data(contentsOf: repo.url(path)) }

    @Test func whatIsTypedIsSavedByItself() async throws {
        let repo = try TemporaryRepo()
        try Data("\u{FEFF}one\r\ntwo\r\n".utf8).write(to: repo.url("a.txt"))
        try repo.commitAll()
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: repo.url("a.txt").path)
        let model = try await opened(repo, "a.txt")
        defer { model.stop() }
        let new = try #require(try model.edit(TextEdit(range: 3..<3, text: "!")))
        #expect(new.new.text == "one!\r\ntwo\r\n" && new.hunks.count == 1 && model.isEdited)
        #expect(await eventually { disk(repo, "a.txt") == Data("\u{FEFF}one!\r\ntwo\r\n".utf8) })
        #expect(try FileManager.default.attributesOfItem(atPath: repo.url("a.txt").path)[.posixPermissions] as? Int == 0o755)
        #expect(await eventually { model.files.map(\.path) == ["a.txt"] })
    }

    @Test func aChangeBySomeoneElseIsNotReplaced() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        try repo.commitAll()
        let model = try await opened(repo, "a.ts")
        defer { model.stop() }
        var unsaved: UnsavedText?
        model.onUnsaved = { unsaved = $0 }
        model.saveDelay = .seconds(60)
        try #require(try model.edit(TextEdit(range: 0..<0, text: "my ")) != nil)
        try repo.write("a.ts", "theirs\n")
        model.saveText()
        #expect(disk(repo, "a.ts") == Data("theirs\n".utf8) && unsaved?.text == "my one\n")
        #expect(await eventually { if case .diff(let diff)? = model.loaded { diff.new.text == "theirs\n" } else { false } })
        try unsaved?.write()
        #expect(disk(repo, "a.ts") == Data("my one\n".utf8))
    }

    @Test func anotherFileSavesFirstAndOtherEncodingsAreRefused() async throws {
        let repo = try TemporaryRepo()
        try repo.write("a.ts", "one\n")
        try Data([0x63, 0xE9, 0x0A]).write(to: repo.url("b.txt"))
        try repo.commitAll()
        let model = try await opened(repo, "a.ts")
        defer { model.stop() }
        model.saveDelay = .seconds(60)
        #expect(try model.edit(TextEdit(range: 0..<3, text: "two")) != nil)
        model.open(path: "b.txt")
        #expect(disk(repo, "a.ts") == Data("two\n".utf8))
        #expect(await eventually { model.loaded != nil })
        #expect(throws: GitError.self) { try model.edit(TextEdit(range: 0..<0, text: "x")) }
        #expect(disk(repo, "b.txt") == Data([0x63, 0xE9, 0x0A]))
    }
}
