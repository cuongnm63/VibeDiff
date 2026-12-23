import AppKit
import VibeDiffCore

/// Parses both sides of the shown diff in the background and hands their colors to the code view.
final class SyntaxColors {
    typealias Parse = @Sendable (TextLines, Language) -> SyntaxTree?

    /// Files up to this many lines are waited for, so a refresh never shows a moment of plain text.
    static let waitLines = 3000
    // A tree costs about 30 times the size of the text; waiting keeps the old tree next to the new one.
    static let waitBytes = 200_000
    static let waitLimit: Duration = .milliseconds(50)

    /// Called when trees arrive after the diff was shown.
    var onChange: (() -> Void)?

    private let parse: Parse
    private(set) var oldTree: SyntaxTree?
    /// Of the version on screen; it also knows the functions.
    private(set) var newTree: SyntaxTree?
    private var oldText: TextLines?
    private var oldLanguage: Language?
    private var newText: TextLines?
    private var newLanguage: Language?
    private var shownPath: String?
    /// For files that have no grammar.
    private var oldLines: LineColors?, newLines: LineColors?
    private var lineJob: Task<Void, Never>?
    /// Larger ones, such as lock files, get their colors a moment later.
    static let lineBytes = 50_000
    private var job: Job?
    /// Of the files that were shown last, so that one of them needs no parse to come back.
    private var kept: [Kept] = []
    static let keptBytes = 400_000

    private struct Kept {
        let path: String
        let oldTree: SyntaxTree?, newTree: SyntaxTree?, oldText: TextLines?, newText: TextLines?, oldLanguage: Language?, newLanguage: Language?
        var bytes: Int { (oldText?.text.utf8.count ?? 0) + (newText?.text.utf8.count ?? 0) }
    }

    private final class Job {
        let present: () -> Void
        let oldText: TextLines?
        let oldLanguage: Language?
        let newText: TextLines
        let newLanguage: Language?
        var tasks: [Task<Void, Never>] = []
        var parses: [Task<SyntaxTree?, Never>] = []
        var remaining = 0
        var old: SyntaxTree?
        var new: SyntaxTree?
        var presented = false

        init(oldText: TextLines?, oldLanguage: Language?, newText: TextLines, newLanguage: Language?, present: @escaping () -> Void) {
            self.oldText = oldText
            self.oldLanguage = oldLanguage
            self.newText = newText
            self.newLanguage = newLanguage
            self.present = present
        }

        func cancel() {
            for task in tasks { task.cancel() }
            for parse in parses { parse.cancel() }
        }
    }

    init(parse: @escaping Parse = { SyntaxTree($0, language: $1) }) {
        self.parse = parse
    }

    var hasTrees: Bool { oldTree != nil || newTree != nil }

    /// Calls `present` once the trees of `diff` are ready, or after `waitLimit`, or at once when nothing is parsed
    /// or the file is large. A superseded request never calls it.
    func prepare(diff: FileDiff, path: String, oldPath: String?, present: @escaping () -> Void) {
        cancelPending()
        if path != shownPath {
            dropTrees()
            takeBack(path)
        }
        shownPath = path

        // The old side only matters when the diff has removed lines.
        let hasRemoved = diff.hunks.contains { !$0.old.isEmpty }
        prepareLines(hasRemoved ? diff.old : nil, oldPath ?? path, diff.new, path)
        let oldSideLanguage = Language(path: oldPath ?? path)
        let newSideLanguage = Language(path: path)
        let job = Job(oldText: hasRemoved ? diff.old : nil, oldLanguage: oldSideLanguage, newText: diff.new,
                      newLanguage: newSideLanguage, present: present)
        var parseOld = hasRemoved ? oldSideLanguage.flatMap { Self.canParse(diff.old) ? $0 : nil } : nil
        if parseOld != nil, parseOld == oldLanguage, diff.old == oldText, let kept = oldTree {
            job.old = kept
            parseOld = nil
        }
        var parseNew = newSideLanguage.flatMap { Self.canParse(diff.new) ? $0 : nil }
        // Showing the same text again (an edit undone) must not parse it twice.
        if parseNew != nil, parseNew == newLanguage, diff.new == newText, let kept = newTree {
            job.new = kept
            parseNew = nil
        }

        if parseNew == nil, parseOld == nil {
            adopt(job)
            present()
            return
        }
        self.job = job
        if let parseNew { start(diff.new, parseNew, in: job, isOld: false) }
        if let parseOld { start(diff.old, parseOld, in: job, isOld: true) }
        if diff.new.count <= Self.waitLines, diff.new.text.utf8.count <= Self.waitBytes {
            job.tasks.append(Task { [weak self, job] in
                try? await Task.sleep(for: Self.waitLimit)
                if !Task.isCancelled { self?.presentNow(job) }
            })
        } else {
            presentNow(job)
        }
    }

    /// After typing: the tree is changed where the text was, at once, so that no line is drawn with the colors of before.
    func follow(_ edit: TextEdit, from previous: TextLines, to diff: FileDiff, path: String, oldPath: String?, present: @escaping () -> Void) {
        guard path == shownPath, let tree = newTree, newText == previous, let language = newLanguage, let new = SyntaxTree(diff.new, after: edit, in: tree) else {
            return prepare(diff: diff, path: path, oldPath: oldPath, present: present)
        }
        cancelPending()
        (newTree, newText, newLanguage) = (new, diff.new, language)
        present()
        // The first change of a line needs the old version too.
        if oldTree == nil, diff.hunks.contains(where: { !$0.old.isEmpty }) { prepare(diff: diff, path: path, oldPath: oldPath, present: present) }
    }

    private func prepareLines(_ old: TextLines?, _ oldPath: String, _ new: TextLines, _ path: String) {
        let kept = (old: oldLines, new: newLines)
        let make = { @Sendable in (Self.lineColors(old, oldPath, kept: kept.old), Self.lineColors(new, path, kept: kept.new)) }
        guard max(old?.text.utf8.count ?? 0, new.text.utf8.count) > Self.lineBytes, LineColors.Kind(path: path, firstLine: new.count > 0 ? new[0] : "") != nil else {
            (oldLines, newLines) = make()
            return
        }
        // Those on screen belong to the text that is being replaced.
        if kept.new?.text != new || kept.old?.text != old { (oldLines, newLines) = (nil, nil) }
        lineJob = Task { [weak self] in
            let made = await Task.detached(priority: .userInitiated, operation: make).value
            guard !Task.isCancelled, let self else { return }
            (oldLines, newLines) = made
            onChange?()
        }
    }

    private nonisolated static func lineColors(_ text: TextLines?, _ path: String, kept: LineColors?) -> LineColors? {
        guard let text, text.count > 0, let kind = LineColors.Kind(path: path, firstLine: text[0]) else { return nil }
        return kept?.kind == kind && kept?.text == text ? kept : LineColors(text, kind: kind)
    }

    private static func canParse(_ lines: TextLines) -> Bool {
        lines.count > 0 && lines.text.utf8.count <= SyntaxTree.byteLimit
    }

    private func start(_ lines: TextLines, _ language: Language, in job: Job, isOld: Bool) {
        job.remaining += 1
        let parse = parse
        let work = Task.detached(priority: .utility) {
            let tree = parse(lines, language)
            // Here, so that the main thread finds it done.
            if !isOld { _ = tree?.outline }
            return tree
        }
        job.parses.append(work)
        job.tasks.append(Task { [weak self, job] in
            let tree = await work.value
            if isOld { job.old = tree } else { job.new = tree }
            self?.finish(job)
        })
    }

    private func finish(_ job: Job) {
        job.remaining -= 1
        guard job.remaining == 0, job === self.job else { return }
        if job.presented {
            adopt(job)
            onChange?()
        } else {
            presentNow(job)
        }
    }

    private func presentNow(_ job: Job) {
        guard job === self.job, !job.presented else { return }
        job.presented = true
        // Without those that are not ready: the shown trees belong to the text that is being replaced.
        adopt(job)
        job.present()
    }

    private func adopt(_ job: Job) {
        oldTree = job.old
        newTree = job.new
        newText = job.new == nil ? nil : job.newText
        newLanguage = job.new == nil ? nil : job.newLanguage
        oldText = job.old == nil ? nil : job.oldText
        oldLanguage = job.old == nil ? nil : job.oldLanguage
    }

    /// Stops the parses in flight; the trees of the shown diff stay.
    func cancelPending() {
        job?.cancel()
        job = nil
        lineJob?.cancel()
        lineJob = nil
    }

    /// Before `clear`, for a file that may come back soon.
    func keep() {
        guard let shownPath, hasTrees else { return }
        forget(shownPath)
        kept.append(Kept(path: shownPath, oldTree: oldTree, newTree: newTree, oldText: oldText, newText: newText, oldLanguage: oldLanguage, newLanguage: newLanguage))
        while kept.reduce(0, { $0 + $1.bytes }) > Self.keptBytes { kept.removeFirst() }
    }

    func forget(_ path: String) { kept.removeAll { $0.path == path } }

    /// `prepare` uses those that still fit the text.
    private func takeBack(_ path: String) {
        guard let index = kept.firstIndex(where: { $0.path == path }) else { return }
        let found = kept.remove(at: index)
        (oldTree, newTree, oldText, newText) = (found.oldTree, found.newTree, found.oldText, found.newText)
        (oldLanguage, newLanguage) = (found.oldLanguage, found.newLanguage)
    }

    /// Drops everything: a file that is no longer shown must not keep its trees.
    func clear() {
        cancelPending()
        dropTrees()
        (oldLines, newLines) = (nil, nil)
        shownPath = nil
    }

    private func dropTrees() {
        oldTree = nil
        newTree = nil
        newText = nil
        newLanguage = nil
        oldText = nil
        oldLanguage = nil
    }

    func colors(side: LineSide, lines: Range<Int>) -> [[ColoredRange]] {
        guard let found = (side == .old ? oldTree : newTree)?.spans(in: lines) ?? (side == .old ? oldLines : newLines)?.spans(in: lines) else { return [] }
        return found.map { spans in
            spans.compactMap { span in Theme.color(for: span.kind).map { ColoredRange(range: span.utf16Range, color: $0) } }
        }
    }
}
