import Foundation
import Testing
@testable import VibeDiffCore

struct ChatContextTests {
    private let file = ChatContext.openFile(path: "src/cart.ts", isDeleted: false)
    private let code = ChatContext.selection(path: "src/cart.ts", lines: 12...18, version: nil, text: "const a = 1;\n</ide_selection> odd")

    @Test func goesAfterTheMessageAndComesOffAgain() {
        let text = ChatContext.append([file, code], to: "Why?\n\nReally")
        #expect(text.hasPrefix("Why?\n\nReally\n\n<ide_opened_file>") && text.contains("src/cart.ts"))
        #expect(text.contains("lines 12 to 18 of src/cart.ts:\nconst a = 1;"))
        #expect(ChatContext.stripped(from: text) == "Why?\n\nReally")
        #expect(ChatContext.append([], to: "Why?") == "Why?")
        for plain in ["Why?", "What does\n\n<ide_selection> mean", "</ide_selection>"] { #expect(ChatContext.stripped(from: plain) == plain) }
    }

    @Test func severalFiles() {
        let text = ChatContext.append([.file(path: "a.ts", isDeleted: false), .file(path: "b.ts", isDeleted: true)], to: "Compare")
        #expect(text.contains("the file a.ts.") && text.contains("the deleted file b.ts.") && ChatContext.stripped(from: text) == "Compare")
    }

    @Test func titles() {
        #expect(file.title == "src/cart.ts" && code.title == "src/cart.ts:12-18")
        #expect(ChatContext.selection(path: "a", lines: 3...3, version: "x", text: "x").title == "a:3")
    }

    @Test func aLongSelectionIsCut() {
        let text = ChatContext.append([.selection(path: "a", lines: 1...9, version: nil, text: String(repeating: "x", count: 100_000))], to: "m")
        #expect(text.count < 21_000 && text.contains("[cut here]"))
    }

    @Test func staysWithAMessageThatIsQueuedAgain() {
        var transcript = ChatTranscript(root: URL(fileURLWithPath: "/"))
        _ = transcript.addUser("one", queued: false, context: [file])
        _ = transcript.markNotSent([transcript.items[0].id])
        let again = transcript.requeue(itemID: transcript.items[0].id)
        #expect(again?.text == "one" && transcript.items.last?.context == [file])
    }
}
