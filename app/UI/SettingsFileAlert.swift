import AppKit

enum SettingsFileAlert {
    private static var didShowUnreadable = false
    private static var didShowMigrationFailure = false
    private static var didShowUnreadableHistory = false

    static func showHistoryFailureIfNeeded(on window: NSWindow?) {
        guard let window, window.attachedSheet == nil else { return }
        let history = HistoryStore.shared
        if history.isUnreadable {
            guard !didShowUnreadableHistory else { return }
            didShowUnreadableHistory = true
            let path = (Paths.history.path as NSString).abbreviatingWithTildeInPath
            show(title: "Не удалось прочитать файл истории",
                 message: "Исходный файл сохранён. История не меняется. Восстановите файл и перезапустите Runvoice.",
                 path: path, on: window)
        } else if history.takeWriteFailure() {
            show(title: "Не удалось сохранить историю", message: "Записи на диске не изменились.", on: window)
        }
    }

    @discardableResult
    static func showLoadFailureIfNeeded(on window: NSWindow?) -> Bool {
        if showUnreadableIfNeeded(on: window) { return true }
        guard let window, window.attachedSheet == nil, !didShowMigrationFailure,
              let error = SettingsStore.lastMigrationFailure else { return false }
        didShowMigrationFailure = true
        showSaveFailure(error, on: window)
        return true
    }

    private static func showUnreadableIfNeeded(on window: NSWindow?) -> Bool {
        guard let window, window.attachedSheet == nil, !didShowUnreadable,
              SettingsStore.isUnreadable else { return false }
        didShowUnreadable = true
        let path = (SettingsStore.url.path as NSString).abbreviatingWithTildeInPath
        show(title: "Не удалось прочитать файл настроек",
             message: "Исходный файл сохранён. Восстановите файл и перезапустите Runvoice.",
             path: path, on: window)
        return true
    }

    static func showSaveFailure(_ error: Error, on window: NSWindow?) {
        guard let window, window.attachedSheet == nil, !showUnreadableIfNeeded(on: window) else { return }
        if error as? SettingsStore.Failure == .inconsistent {
            show(title: "Настройки сохранены не полностью",
                 message: "Не удалось восстановить прежние данные. Затронутый AI-профиль недоступен, пока данные не будут восстановлены.",
                 on: window)
            return
        }
        if error as? SettingsStore.Failure == .migration {
            show(title: "Не удалось обновить старые настройки",
                 message: "Прежние настройки сохранены. Перезапустите Runvoice, чтобы повторить обновление.",
                 on: window)
            return
        }
        let reason = error as? SettingsStore.Failure == .keychain
            ? "Не удалось обновить ключ в Связке ключей."
            : "Не удалось записать файл настроек."
        show(title: "Не удалось сохранить настройки",
             message: "\(reason) Прежние настройки действуют. Изменения остались в окне — попробуйте сохранить ещё раз.",
             on: window)
    }

    private static func show(title: String, message: String, path: String? = nil, on window: NSWindow) {
        let width: CGFloat = 320, inset: CGFloat = 16, iconSize: CGFloat = 22, iconGap: CGFloat = 8
        let contentWidth = width - 2 * inset
        let text = NSTextField(wrappingLabelWithString: title)
        text.font = .boldSystemFont(ofSize: 13)
        text.widthAnchor.constraint(equalToConstant: contentWidth - iconSize - iconGap).isActive = true

        let isDark = window.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        let triangle = NSColor(srgbRed: 1, green: (isDark ? 160 : 130) / 255.0, blue: 0, alpha: 1)
        let mark = NSColor(srgbRed: 24 / 255.0, green: 24 / 255.0, blue: 26 / 255.0, alpha: 1)
        let icon = NSImageView()
        icon.image = NSImage(systemSymbolName: "exclamationmark.triangle.fill", accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: iconSize, weight: .regular))?
            .withSymbolConfiguration(.init(paletteColors: [mark, triangle]))
        icon.widthAnchor.constraint(equalToConstant: iconSize).isActive = true
        icon.heightAnchor.constraint(equalToConstant: iconSize).isActive = true
        let titleLine = NSStackView(views: [text])
        titleLine.orientation = .vertical
        titleLine.edgeInsets = NSEdgeInsets(top: 2, left: 0, bottom: 0, right: 0)
        let heading = NSStackView(views: [icon, titleLine])
        heading.alignment = .top
        heading.spacing = iconGap

        let body = NSTextField(wrappingLabelWithString: message)
        body.textColor = .secondaryLabelColor
        body.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
        let stack = NSStackView(views: [heading, body])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 5
        if let path {
            let file = NSTextField(wrappingLabelWithString: path)
            file.font = .monospacedSystemFont(ofSize: 11, weight: .regular)
            file.textColor = .secondaryLabelColor
            file.lineBreakMode = .byCharWrapping
            file.isSelectable = true
            file.widthAnchor.constraint(equalToConstant: contentWidth).isActive = true
            stack.addArrangedSubview(file)
        }

        let sheet = Sheet(contentRect: NSRect(x: 0, y: 0, width: width, height: 80),
                          styleMask: [.titled, .fullSizeContentView], backing: .buffered, defer: false)
        sheet.titleVisibility = .hidden
        sheet.titlebarAppearsTransparent = true
        sheet.isReleasedWhenClosed = false
        let button = NSButton(title: "ОК", target: sheet, action: #selector(Sheet.dismiss(_:)))
        button.bezelStyle = .rounded
        button.keyEquivalent = "\r"
        let content = NSView()
        for view in [stack, button] {
            view.translatesAutoresizingMaskIntoConstraints = false
            content.addSubview(view)
        }
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: content.leadingAnchor, constant: inset),
            stack.topAnchor.constraint(equalTo: content.topAnchor, constant: inset),
            button.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: 14),
            button.trailingAnchor.constraint(equalTo: content.trailingAnchor, constant: -inset),
            button.bottomAnchor.constraint(equalTo: content.bottomAnchor, constant: -inset),
        ])
        sheet.contentView = content
        sheet.setContentSize(NSSize(width: width, height: content.fittingSize.height))
        sheet.defaultButtonCell = button.cell as? NSButtonCell
        sheet.initialFirstResponder = button
        window.beginSheet(sheet)
    }

    private final class Sheet: NSPanel {
        @objc func dismiss(_ sender: Any?) { sheetParent?.endSheet(self) }
        override func cancelOperation(_ sender: Any?) { dismiss(sender) }
    }
}
