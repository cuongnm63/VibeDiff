import AppKit
import VibeDiffCore

// MARK: Typing in the file on screen

extension CodeViewController {
    func types(in file: ChangedFile) -> Bool { canType && model.canEdit(file) }

    func setUpTyping() {
        canType = true
        codeView.onUndo = { [weak self] in self?.takeBack($0) }
        codeView.commentMarks = { [weak self] line in
            guard let self, let file = model.selection, let text = codeView.diff?.new else { return nil }
            return CommentMarks(path: file.path, line: line, in: text, tree: syntax.newTree)
        }
        codeView.canUndo = { [weak self] back in
            guard let self, let id = model.selection?.id, let text = codeView.diff?.new, let history = histories[id] else { return false }
            return back ? history.canUndo(text) : history.canRedo(text)
        }
    }

    func change(_ edit: TextEdit, from before: Range<Int>, selecting after: Range<Int>) {
        guard let file = model.selection, let shown = typedDiff(of: file), let made = apply(edit, to: shown, of: file) else { return }
        histories[file.id, default: EditHistory()].note(edit, in: shown.new, giving: made.new, selection: before)
        select(after)
    }

    private func takeBack(_ back: Bool) {
        guard let file = model.selection, let shown = typedDiff(of: file), var history = histories[file.id],
              let step = back ? history.undo(shown.new) : history.redo(shown.new) else { return NSSound.beep() }
        let edit = back ? step.undoing : step.redoing
        guard apply(edit, to: shown, of: file) != nil else { return }
        histories[file.id] = history
        let end = edit.range.lowerBound + edit.text.utf8.count
        select(back ? step.before : end..<end)
    }

    private func apply(_ edit: TextEdit, to shown: FileDiff, of file: ChangedFile) -> FileDiff? {
        guard case .diff(let loaded)? = model.loaded, loaded.orEmptyLine.new == shown.new else { NSSound.beep(); return nil }
        do {
            guard let new = try model.edit(edit, in: shown)?.orEmptyLine else { NSSound.beep(); return nil }
            let isFirst = !model.keepsSelection || shown.hunks.isEmpty != new.hunks.isEmpty
            showTyped(edit, new, of: file)
            if isFirst {
                model.keepSelection()
                onTyped()
            }
            return new
        } catch {
            onCannotType((error as? GitError)?.message ?? error.localizedDescription)
            return nil
        }
    }

    private func select(_ range: Range<Int>) {
        guard !codeView.select(utf8: range), let text = codeView.diff?.new else { return }
        for end in Set([range.lowerBound, range.upperBound]) { unfold(line: text.place(ofUTF8: end).line) }
        _ = codeView.select(utf8: range)
    }
}
