import Foundation

/// The conversations open in the app's windows: two processes must never write the same one.
@MainActor public final class OpenConversations {
    public static let shared = OpenConversations()

    private struct Entry { weak var session: ChatSession? }
    /// Of a closed chat, whose process may still write its last lines.
    private struct Ending { let folder: String, groups: [pid_t] }
    private var entries: [Entry] = []
    private var endings: [Ending] = []
    private var lastLookup: Task<Void, Never>?

    public init() {}

    func add(_ session: ChatSession) {
        entries.removeAll { $0.session == nil }
        entries.append(Entry(session: session))
    }

    func closed(_ session: ChatSession, groups: [pid_t]) {
        entries.removeAll { $0.session == nil || $0.session === session }
        if session.hasConversation, !groups.isEmpty { endings.append(Ending(folder: session.folder.path, groups: groups)) }
    }

    /// Ids of the conversations that other chats have in `folder`; one whose id is not known yet counts too.
    func others(than session: ChatSession, in folder: URL) -> [String?] {
        entries.compactMap(\.session).filter { $0 !== session && $0.hasConversation && $0.folder.path == folder.path }.map(\.sessionID)
    }

    func hasOther(than session: ChatSession, _ id: String) -> Bool {
        entries.compactMap(\.session).contains { $0 !== session && $0.hasConversation && $0.sessionID?.lowercased() == id.lowercased() }
    }

    /// One lookup after the other, so that each knows what the one before took; and only once closed chats have ended.
    func lookUp(in folder: URL, _ body: @escaping @MainActor () async -> Void) async {
        let previous = lastLookup
        let lookup = Task { [weak self] in
            await previous?.value
            await self?.waitForEndings(in: folder.path)
            await body()
        }
        lastLookup = lookup
        await lookup.value
    }

    private func waitForEndings(in folder: String) async {
        // A closed chat's process is killed after 2.5 seconds.
        let deadline = ContinuousClock.now + .seconds(4)
        while ContinuousClock.now < deadline {
            endings.removeAll { $0.groups.allSatisfy { LiveProcesses.members(of: $0).isEmpty } }
            guard endings.contains(where: { $0.folder == folder }) else { return }
            try? await Task.sleep(for: .milliseconds(50))
        }
    }
}
