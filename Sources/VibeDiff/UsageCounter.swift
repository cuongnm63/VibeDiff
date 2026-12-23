import Foundation
import VibeDiffCore

/// Looks for who uses the functions of the file on screen, again after files changed.
final class UsageCounter {
    typealias Find = ([CodeDefinition], SyntaxTree, String) async throws -> [CodeUsages]

    var find: Find?
    var onChange: () -> Void = {}
    private(set) var definitions: [CodeDefinition] = []
    /// nil for what was not searched for yet.
    private(set) var usages: [CodeUsages?] = []
    private var subject: (tree: SyntaxTree, path: String)?
    private var task: Task<Void, Never>?
    private var isSearching = false
    /// By file and name, what was found last: with the numbers there from the start, no line moves when they come.
    private var kept: [String: [String: CodeUsages?]] = [:]
    private var needsAnother = false
    private var lastDuration = Duration.zero
    /// After a change on disk, for a search that took so long.
    var delay: (_ lastSearch: Duration) -> Duration = { min(max(.seconds(1), $0 * 10), .seconds(20)) }

    /// Another file or another version of it. Until the new counts are there, functions keep the ones their names had.
    func show(_ tree: SyntaxTree?, path: String, isTyping: Bool = false) {
        guard let tree, find != nil else { return clear() }
        if subject?.tree === tree, subject?.path == path { return }
        let definitions = tree.outline.definitions
        keep()
        let known = kept[path] ?? [:]
        self.definitions = definitions
        usages = definitions.map { known[$0.name] ?? nil }
        subject = (tree, path)
        onChange()
        task?.cancel()
        task = nil
        needsAnother = false
        if !definitions.isEmpty { search(after: isTyping ? delay(lastDuration) : .zero) }
    }

    private func keep() {
        if let subject { kept[subject.path] = Dictionary(zip(definitions.map(\.name), usages)) { first, _ in first } }
    }

    func forget(_ path: String) { kept[path] = nil }

    /// A search reads every file that has one of the names, so while files keep changing it takes a tenth of the time.
    func filesChanged() {
        guard !definitions.isEmpty else { return }
        if task == nil { search(after: delay(lastDuration)) } else if isSearching { needsAnother = true }
    }

    func clear() {
        task?.cancel()
        task = nil
        needsAnother = false
        keep()
        subject = nil
        let hadSome = !definitions.isEmpty
        definitions = []
        usages = []
        if hadSome { onChange() }
    }

    private func search(after delay: Duration) {
        guard let (tree, path) = subject, let find else { return }
        let definitions = definitions
        isSearching = false
        task = Task { [weak self] in
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            self?.isSearching = true
            let start = ContinuousClock.now
            let found: [CodeUsages?]? = try? await find(definitions, tree, path)
            guard !Task.isCancelled, let self else { return }
            lastDuration = ContinuousClock.now - start
            isSearching = false
            task = nil
            if let found, found != usages {
                usages = found
                onChange()
            }
            if needsAnother {
                needsAnother = false
                filesChanged()
            }
        }
    }

    /// By line, where the names are that nothing uses.
    var unused: [Int: Range<Int>] {
        Dictionary(zip(definitions, usages).compactMap { $1?.isUnused == true ? ($0.line, $0.range) : nil }) { first, _ in first }
    }

    /// By line, for what is used, without constants that stay in the file. A `~` where only the name was compared.
    var hints: [Int: String] {
        Dictionary(zip(definitions, usages).compactMap { definition, usages in
            guard let usages, usages.count > 0, !definition.isValue || definition.isExported else { return nil }
            return (definition.line, "\(definition.isMember ? "~" : "")\(usages.count)\(usages.isCut ? "+" : "") \(usages.count == 1 ? "usage" : "usages")")
        }) { first, _ in first }
    }

    func usages(atLine line: Int) -> (CodeDefinition, CodeUsages)? {
        for case let (definition, usages?) in zip(definitions, usages) where definition.line == line && usages.count > 0 { return (definition, usages) }
        return nil
    }
}
