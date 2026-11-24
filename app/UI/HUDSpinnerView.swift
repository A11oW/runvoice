import AppKit

/// Контрастный индикатор для чёрного HUD. Таймер работает только пока виден процесс.
final class HUDSpinnerView: NSView {
    private var timer: Timer?
    private(set) var phase = 0
    var isAnimating: Bool { timer != nil }

    func startAnimation(_ sender: Any?) {
        guard timer == nil else { return }
        phase = 0
        needsDisplay = true
        let timer = Timer(timeInterval: 0.075, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.phase = (self.phase + 1) % DesignTokens.HUD.spinnerSegments
            self.needsDisplay = true
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func stopAnimation(_ sender: Any?) {
        timer?.invalidate()
        timer = nil
    }

    override func draw(_ dirtyRect: NSRect) {
        let radius = max(0, min(bounds.width, bounds.height) / 2 - DesignTokens.HUD.spinnerRadiusInset)
        for index in 0..<DesignTokens.HUD.spinnerSegments {
            let age = (index - phase + DesignTokens.HUD.spinnerSegments) % DesignTokens.HUD.spinnerSegments
            NSColor(white: 1, alpha: DesignTokens.Color.spinnerMinAlpha + DesignTokens.Color.spinnerAlphaRange * CGFloat(DesignTokens.HUD.spinnerSegments - age) / CGFloat(DesignTokens.HUD.spinnerSegments)).setStroke()
            let angle = CGFloat.pi / 2 - CGFloat(index) * 2 * .pi / CGFloat(DesignTokens.HUD.spinnerSegments)
            let path = NSBezierPath()
            path.lineWidth = DesignTokens.HUD.spinnerLineWidth
            path.lineCapStyle = .round
            path.move(to: NSPoint(x: bounds.midX + cos(angle) * radius * DesignTokens.HUD.spinnerRadiusRatio,
                                  y: bounds.midY + sin(angle) * radius * DesignTokens.HUD.spinnerRadiusRatio))
            path.line(to: NSPoint(x: bounds.midX + cos(angle) * radius,
                                  y: bounds.midY + sin(angle) * radius))
            path.stroke()
        }
    }

    deinit { timer?.invalidate() }
}
