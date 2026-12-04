import AppKit

final class UpdateBadgeView: NSView {
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func draw(_ dirtyRect: NSRect) {
        NSColor.systemOrange.setFill()
        NSBezierPath(ovalIn: bounds.insetBy(dx: DesignTokens.StatusItem.badgeRingInset, dy: DesignTokens.StatusItem.badgeRingInset)).fill()
    }
}
