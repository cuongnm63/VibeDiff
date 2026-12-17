import AppKit

/// Replaces `NSPasteboard.general` in the test process, so that no test reads or changes the user's clipboard.
enum PrivatePasteboard {
    private static let pasteboard: NSPasteboard = {
        let own = NSPasteboard.withUniqueName()
        let getter = class_getClassMethod(NSPasteboard.self, NSSelectorFromString("generalPasteboard"))!
        let replacement: @convention(block) (AnyObject) -> NSPasteboard = { _ in own }
        method_setImplementation(getter, imp_implementationWithBlock(replacement))
        return own
    }()

    static func install() {
        let own = pasteboard
        precondition(NSPasteboard.general.name == own.name, "the user's clipboard is still in use")
    }
}
