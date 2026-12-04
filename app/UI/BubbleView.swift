import AppKit

// MARK: - Бабл HUD

final class BubbleView: NSView {
    private let corner = DesignTokens.HUD.bubbleCornerRadius

    override func draw(_ dirtyRect: NSRect) {
        let path = NSBezierPath(roundedRect: bounds, xRadius: corner, yRadius: corner)
        DesignTokens.Color.hudBackground.setFill()
        path.fill()
    }
}
