import AppKit

/// Tells a view that the pointer comes and goes, wherever the view is.
nonisolated final class PointerArea: NSTrackingArea {
    /// Once for each view. A tooltip is a tracking area as well, so having some says nothing.
    @MainActor static func add(to view: NSView, _ options: NSTrackingArea.Options) {
        guard !view.trackingAreas.contains(where: { $0 is PointerArea }) else { return }
        view.addTrackingArea(PointerArea(rect: .zero, options: options.union(.inVisibleRect), owner: view))
    }
}
