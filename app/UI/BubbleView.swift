import AppKit

// MARK: - Бабл HUD

final class BubbleView: NSView {
    private let corner: CGFloat = 18

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner)
        DesignTokens.Color.hudBackground.setFill()
        path.fill()
    }
}
