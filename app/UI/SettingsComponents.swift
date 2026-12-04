import AppKit

// MARK: - Оформление окна настроек
//
// Набор небольших компонентов для экранов настроек: карточки, строки,
// секции, боковой список и нижняя панель. Все цвета семантические,
// чтобы светлая и тёмная темы получались автоматически.

// MARK: - Текст

enum SettingsText {
    static func pageTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = DesignTokens.Typography.pageTitle
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func pageSubtitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = DesignTokens.Typography.pageSubtitle
        field.textColor = .secondaryLabelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func sectionTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = DesignTokens.Typography.sectionTitle
        field.textColor = .labelColor
        return field
    }

    static func rowTitle(_ text: String) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = DesignTokens.Typography.rowTitle
        field.textColor = .labelColor
        field.lineBreakMode = .byTruncatingTail
        return field
    }

    static func rowSubtitle(_ text: String, width: CGFloat = DesignTokens.Settings.subtitleWidth) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = DesignTokens.Typography.rowSubtitle
        field.textColor = .secondaryLabelColor
        field.maximumNumberOfLines = 0
        field.preferredMaxLayoutWidth = width
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    static func footnote(_ text: String, width: CGFloat = DesignTokens.Settings.footnoteWidth, warning: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = DesignTokens.Typography.footnote
        field.textColor = warning ? .systemOrange : .secondaryLabelColor
        field.maximumNumberOfLines = 0
        field.preferredMaxLayoutWidth = width
        return field
    }


    static func linkButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false
        button.contentTintColor = .controlAccentColor
        button.font = DesignTokens.Typography.controlText
        return button
    }

    static func destructiveButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = linkButton(title, target: target, action: action)
        button.contentTintColor = .systemRed
        return button
    }

    static func secondaryButton(_ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .regular
        return button
    }
}

// MARK: - Карточка

final class SettingsCard: NSStackView {
    private(set) var rowViews: [NSView] = []

    init() {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = 0
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.Settings.cardCornerRadius
        layer?.cornerCurve = .continuous
        layer?.masksToBounds = true
        layer?.borderWidth = DesignTokens.Settings.cardBorderWidth
        applyColors()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
    }

    func addRow(_ row: NSView, separated: Bool = true) {
        if separated, !rowViews.isEmpty {
            let separator = SettingsSeparatorView()
            addArrangedFullWidth(separator)
        }
        addArrangedFullWidth(row)
        rowViews.append(row)
    }

    func removeAllRows() {
        for view in arrangedSubviews {
            removeArrangedSubview(view)
            view.removeFromSuperview()
        }
        rowViews.removeAll()
    }

    private func applyColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = DesignTokens.Settings.cardBackground.cgColor
            layer?.borderColor = DesignTokens.Settings.cardBorder.cgColor
        }
    }
}

final class SettingsSeparatorView: NSView {
    private let color: NSColor

    init(height: CGFloat = DesignTokens.Settings.hairline, color: NSColor = DesignTokens.Settings.rowSeparator) {
        self.color = color
        super.init(frame: .zero)
        wantsLayer = true
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: height).isActive = true
        applyColor()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColor()
    }

    private func applyColor() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = color.cgColor
        }
    }
}

/// Иконка-действие без рамки кнопки с подсветкой при наведении.
final class SettingsIconButton: NSButton {
    private var hovered = false {
        didSet {
            contentTintColor = hovered ? DesignTokens.Settings.iconActive : DesignTokens.Settings.iconRest
            needsDisplay = true
        }
    }
    private var tracking: NSTrackingArea?
    private var scrollObserver: NSObjectProtocol?

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        observeScroll()
        syncHover()
    }

    override func mouseEntered(with event: NSEvent) { if isEnabled { hovered = true } }
    override func mouseExited(with event: NSEvent) { hovered = false }

    private func observeScroll() {
        if let scrollObserver { NotificationCenter.default.removeObserver(scrollObserver) }
        scrollObserver = nil
        guard let clip = enclosingScrollView?.contentView else { return }
        clip.postsBoundsChangedNotifications = true
        scrollObserver = NotificationCenter.default.addObserver(
            forName: NSView.boundsDidChangeNotification, object: clip, queue: .main
        ) { [weak self] _ in
            self?.syncHover()
        }
    }

    private func syncHover() {
        guard let window, isEnabled else {
            hovered = false
            return
        }
        hovered = bounds.contains(convert(window.convertPoint(fromScreen: NSEvent.mouseLocation), from: nil))
    }

    override func draw(_ dirtyRect: NSRect) {
        if hovered, isEnabled {
            DesignTokens.Settings.iconHover.setFill()
            NSBezierPath(roundedRect: bounds, xRadius: DesignTokens.Settings.hoverRadius, yRadius: DesignTokens.Settings.hoverRadius).fill()
        }
        super.draw(dirtyRect)
    }
}

/// Строка карточки: заголовок, пояснение и контрол справа.
final class SettingsRow: NSView {
    private let stack = NSStackView()

    init(title: String,
         subtitle: String? = nil,
         subtitleView: NSView? = nil,
         leading: NSView? = nil,
         trailing: [NSView] = [],
         subtitleWidth: CGFloat = DesignTokens.Settings.subtitleWidth,
         verticalInset: CGFloat = DesignTokens.Settings.rowVerticalInset) {
        super.init(frame: .zero)
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DesignTokens.Settings.rowControlGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            stack.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignTokens.Settings.rowHorizontalInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.Settings.rowHorizontalInset)
        ])

        if let leading {
            leading.setContentHuggingPriority(.required, for: .horizontal)
            stack.addArrangedSubview(leading)
        }

        let textStack = NSStackView()
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = DesignTokens.Settings.rowTextGap
        textStack.setContentHuggingPriority(.defaultLow, for: .horizontal)
        textStack.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let titleField = SettingsText.rowTitle(title)
        textStack.addArrangedSubview(titleField)
        if let subtitle {
            let subtitleField = SettingsText.rowSubtitle(subtitle, width: subtitleWidth)
            subtitleField.translatesAutoresizingMaskIntoConstraints = false
            subtitleField.widthAnchor.constraint(equalToConstant: subtitleWidth).isActive = true
            textStack.addArrangedSubview(subtitleField)
        }
        if let subtitleView {
            subtitleView.translatesAutoresizingMaskIntoConstraints = false
            subtitleView.widthAnchor.constraint(equalToConstant: subtitleWidth).isActive = true
            if let field = subtitleView as? NSTextField {
                field.preferredMaxLayoutWidth = subtitleWidth
            }
            textStack.addArrangedSubview(subtitleView)
        }
        stack.addArrangedSubview(textStack)

        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        stack.addArrangedSubview(spacer)

        if !trailing.isEmpty {
            let trailingStack = NSStackView(views: trailing)
            trailingStack.orientation = .horizontal
            trailingStack.alignment = .centerY
            trailingStack.spacing = DesignTokens.Settings.controlSpacing
            trailingStack.setContentHuggingPriority(.required, for: .horizontal)
            trailingStack.setContentCompressionResistancePriority(.required, for: .horizontal)
            stack.addArrangedSubview(trailingStack)
        }

        // Контролы без собственной подписи связываются с заголовком строки.
        for control in trailing {
            guard control is NSSwitch || control is NSPopUpButton
                    || control is NSSlider || control is NSTextField
                    || control is NSStepper else { continue }
            control.setAccessibilityTitleUIElement(titleField)
        }
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Строка с произвольным содержимым (например, полем промпта или загрузкой).
final class SettingsContentRow: NSView {
    init(_ content: NSView,
         verticalInset: CGFloat = DesignTokens.Settings.contentRowInset,
         horizontalInset: CGFloat = DesignTokens.Settings.rowHorizontalInset) {
        super.init(frame: .zero)
        content.translatesAutoresizingMaskIntoConstraints = false
        addSubview(content)
        NSLayoutConstraint.activate([
            content.topAnchor.constraint(equalTo: topAnchor, constant: verticalInset),
            content.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -verticalInset),
            content.leadingAnchor.constraint(equalTo: leadingAnchor, constant: horizontalInset),
            content.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -horizontalInset)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Секция: заголовок, необязательное пояснение и карточка.
final class SettingsSection: NSStackView {
    init(title: String, note: String? = nil, card: NSView) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = DesignTokens.Settings.sectionTitleSpacing

        addArrangedFullWidth(SettingsText.sectionTitle(title))
        if let note {
            let noteField = SettingsText.footnote(note)
            noteField.textColor = .secondaryLabelColor
            addArrangedFullWidth(noteField)
        }
        addArrangedFullWidth(card)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
}

/// Раскрывающийся блок для второстепенных настроек.
final class SettingsDisclosure: NSStackView {
    private let toggle = NSButton(title: "", target: nil, action: nil)
    private let content = NSStackView()
    private let chevron = NSImageView()
    private var expanded = false

    init(title: String, content views: [NSView]) {
        super.init(frame: .zero)
        orientation = .vertical
        alignment = .leading
        spacing = DesignTokens.Settings.disclosureGap

        chevron.image = NSImage(systemSymbolName: "chevron.right", accessibilityDescription: nil)
        chevron.contentTintColor = .secondaryLabelColor
        chevron.translatesAutoresizingMaskIntoConstraints = false
        chevron.widthAnchor.constraint(equalToConstant: DesignTokens.Settings.chevronWidth).isActive = true

        toggle.title = title
        toggle.isBordered = false
        toggle.font = DesignTokens.Typography.rowTitle
        toggle.alignment = .left
        toggle.target = self
        toggle.action = #selector(toggleExpanded)

        let header = NSStackView(views: [chevron, toggle])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = DesignTokens.Settings.disclosureHeaderGap
        addArrangedFullWidth(header)

        content.orientation = .vertical
        content.alignment = .leading
        content.spacing = DesignTokens.Settings.disclosureContentGap
        views.forEach { content.addArrangedFullWidth($0) }
        content.isHidden = true
        addArrangedFullWidth(content)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    @objc private func toggleExpanded() {
        expanded.toggle()
        content.isHidden = !expanded
        chevron.image = NSImage(systemSymbolName: expanded ? "chevron.down" : "chevron.right",
                                accessibilityDescription: nil)
    }
}

// MARK: - Боковой список

final class SettingsSidebarItem: NSButton {
    let pageID: String
    var onMove: ((Int) -> Void)?
    private var hovered = false
    private var trackingAreaRef: NSTrackingArea?

    var isSelectedPage = false {
        didSet { applyBackground() }
    }

    init(pageID: String, title: String, symbol: String, color: NSColor) {
        self.pageID = pageID
        super.init(frame: .zero)
        self.title = title
        isBordered = false
        setButtonType(.momentaryChange)
        alignment = .left
        font = DesignTokens.Typography.rowTitle
        self.image = SettingsSidebarItem.icon(symbol: symbol, color: color)
        imagePosition = .imageLeading
        imageHugsTitle = true
        imageScaling = .scaleProportionallyDown
        contentTintColor = .labelColor
        translatesAutoresizingMaskIntoConstraints = false
        heightAnchor.constraint(equalToConstant: DesignTokens.Settings.sidebarItemHeight).isActive = true
        focusRingType = .exterior
        wantsLayer = true
        layer?.cornerRadius = DesignTokens.Settings.sidebarItemRadius
        layer?.cornerCurve = .continuous
        setAccessibilityLabel(title)
        setAccessibilityRole(.radioButton)
        applyBackground()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private static func icon(symbol: String, color: NSColor) -> NSImage? {
        let leading = DesignTokens.Settings.sidebarIconLeading
        let iconSize = DesignTokens.Settings.sidebarIconSize
        // NSButton добавляет 2 pt между изображением и подписью.
        let trailing = DesignTokens.Settings.sidebarIconTrailing
        let size = NSSize(width: leading + iconSize + trailing, height: iconSize)
        let image = NSImage(size: size, flipped: false) { rect in
            color.setFill()
            let square = NSRect(x: rect.minX + leading, y: rect.minY,
                                width: iconSize, height: iconSize)
            NSBezierPath(roundedRect: square, xRadius: DesignTokens.Settings.iconRadius, yRadius: DesignTokens.Settings.iconRadius).fill()
            if let glyph = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(NSImage.SymbolConfiguration(paletteColors: [.white])) {
                glyph.isTemplate = false
                glyph.draw(in: NSRect(x: square.minX + DesignTokens.Settings.glyphInset, y: square.minY + DesignTokens.Settings.glyphInset, width: DesignTokens.Settings.glyphSize, height: DesignTokens.Settings.glyphSize))
            }
            return true
        }
        image.isTemplate = false
        return image
    }

    override var acceptsFirstResponder: Bool { true }

    override func keyDown(with event: NSEvent) {
        switch event.keyCode {
        case 125: onMove?(1)
        case 126: onMove?(-1)
        default: super.keyDown(with: event)
        }
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let trackingAreaRef { removeTrackingArea(trackingAreaRef) }
        let area = NSTrackingArea(rect: bounds,
                                  options: [.mouseEnteredAndExited, .activeInKeyWindow],
                                  owner: self,
                                  userInfo: nil)
        addTrackingArea(area)
        trackingAreaRef = area
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyBackground()
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        applyBackground()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        applyBackground()
    }

    private func applyBackground() {
        layer?.backgroundColor = isSelectedPage
            ? DesignTokens.Settings.sidebarSelection.cgColor
            : (hovered ? DesignTokens.Settings.sidebarHover.cgColor : NSColor.clear.cgColor)
        setAccessibilitySelected(isSelectedPage)
    }
}

final class SettingsSidebar: NSView {
    private struct Group {
        let title: String
        let label: NSTextField
        let items: [SettingsSidebarItem]
    }

    private let search = NSSearchField()
    private let stack = NSStackView()
    private let emptyLabel = SettingsText.footnote("Ничего не найдено")
    private var groups: [Group] = []
    private var items: [SettingsSidebarItem] = []
    private(set) var selectedID: String?

    var onSelect: ((String) -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        build()
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    private func build() {
        let effect = NSVisualEffectView()
        effect.material = .sidebar
        effect.blendingMode = .behindWindow
        effect.state = .followsWindowActiveState
        effect.translatesAutoresizingMaskIntoConstraints = false
        addSubview(effect)
        NSLayoutConstraint.activate([
            effect.topAnchor.constraint(equalTo: topAnchor),
            effect.leadingAnchor.constraint(equalTo: leadingAnchor),
            effect.trailingAnchor.constraint(equalTo: trailingAnchor),
            effect.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])

        search.placeholderString = "Поиск"
        search.controlSize = .large
        search.font = DesignTokens.Typography.controlText
        search.sendsSearchStringImmediately = true
        search.target = self
        search.action = #selector(searchChanged)
        search.translatesAutoresizingMaskIntoConstraints = false
        addSubview(search)

        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = DesignTokens.Settings.sidebarListGap
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)

        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.isHidden = true
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        addSubview(emptyLabel)

        NSLayoutConstraint.activate([
            search.topAnchor.constraint(equalTo: topAnchor, constant: DesignTokens.Settings.sidebarSearchTop),
            search.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignTokens.Settings.sidebarSideInset),
            search.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.Settings.sidebarSideInset),
            search.heightAnchor.constraint(equalToConstant: DesignTokens.Settings.sidebarSearchHeight),

            stack.topAnchor.constraint(equalTo: search.bottomAnchor, constant: DesignTokens.Settings.sidebarListTop),
            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignTokens.Settings.sidebarSideInset),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.Settings.sidebarSideInset),

            emptyLabel.topAnchor.constraint(equalTo: stack.bottomAnchor, constant: DesignTokens.Settings.sidebarEmptyTop),
            emptyLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignTokens.Settings.sidebarEmptySide),
            emptyLabel.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.Settings.sidebarEmptySide)
        ])

        addGroup(title: "ОБЩИЕ", items: [
            ("general", "Основные", "gearshape.fill", NSColor.systemGray),
            ("hotkeys", "Хоткеи", "keyboard", NSColor.systemGray)
        ])
        addGroup(title: "РАСПОЗНАВАНИЕ", items: [
            ("models", "Распознавание", "waveform", NSColor.systemBlue),
            ("dictionary", "Словарь", "book.closed.fill", NSColor.systemTeal)
        ])
        addGroup(title: "AI", items: [
            ("providers", "Провайдеры", "sparkles", NSColor.systemPurple),
            ("ai", "Постобработка", "text.badge.checkmark", NSColor.systemPurple)
        ])
        addGroup(title: "ДАННЫЕ", items: [
            ("history", "История", "clock.fill", NSColor.systemOrange),
            ("api", "API", "network", NSColor.systemBlue)
        ])
    }

    private func addGroup(title: String, items definitions: [(String, String, String, NSColor)]) {
        let label = NSTextField(labelWithString: title)
        label.font = DesignTokens.Typography.sidebarGroup
        label.textColor = .secondaryLabelColor
        stack.addArrangedSubview(label)

        let groupItems = definitions.map { definition -> SettingsSidebarItem in
            let item = SettingsSidebarItem(pageID: definition.0,
                                           title: definition.1,
                                           symbol: definition.2,
                                           color: definition.3)
            item.target = self
            item.action = #selector(itemPressed(_:))
            item.onMove = { [weak self, weak item] delta in
                guard let self, let item else { return }
                self.moveSelection(from: item, delta: delta)
            }
            stack.addArrangedFullWidth(item)
            items.append(item)
            return item
        }
        // Отступ между группами.
        let spacer = NSView()
        spacer.translatesAutoresizingMaskIntoConstraints = false
        spacer.heightAnchor.constraint(equalToConstant: DesignTokens.Settings.sidebarSpacer).isActive = true
        stack.addArrangedSubview(spacer)
        groups.append(Group(title: title, label: label, items: groupItems))
    }

    @objc private func itemPressed(_ sender: SettingsSidebarItem) {
        onSelect?(sender.pageID)
    }

    private func moveSelection(from item: SettingsSidebarItem, delta: Int) {
        let visible = items.filter { !$0.isHidden }
        guard !visible.isEmpty else { return }
        let current = visible.firstIndex { $0 === item } ?? 0
        let next = min(max(current + delta, 0), visible.count - 1)
        let target = visible[next]
        target.performClick(nil)
        window?.makeFirstResponder(target)
    }

    func select(_ id: String) {
        selectedID = id
        items.forEach { $0.isSelectedPage = $0.pageID == id }
    }

    @objc private func searchChanged() {
        applyFilter(search.stringValue)
    }

    func applyFilter(_ text: String) {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var visibleCount = 0
        for group in groups {
            var groupVisible = false
            for item in group.items {
                let matches = query.isEmpty || item.title.lowercased().contains(query)
                item.isHidden = !matches
                if matches { groupVisible = true; visibleCount += 1 }
            }
            group.label.isHidden = !groupVisible
        }
        emptyLabel.isHidden = visibleCount > 0
    }
}

// MARK: - Нижняя панель

final class SettingsFooter: NSView {
    let resetButton: NSButton
    let cancelButton: NSButton
    let saveButton: NSButton
    let dirtyLabel: NSTextField
    private let separator = NSView()

    override init(frame: NSRect) {
        resetButton = SettingsText.secondaryButton("Сбросить раздел…", target: nil, action: nil)
        resetButton.isBordered = false
        resetButton.contentTintColor = .secondaryLabelColor
        cancelButton = NSButton(title: "Отмена", target: nil, action: nil)
        cancelButton.bezelStyle = .rounded
        cancelButton.keyEquivalent = "\u{1b}"
        saveButton = NSButton(title: "Сохранить", target: nil, action: nil)
        saveButton.bezelStyle = .rounded
        saveButton.keyEquivalent = "\r"
        dirtyLabel = NSTextField(labelWithString: "Есть изменения")
        super.init(frame: frame)

        wantsLayer = true
        applyColors()

        separator.wantsLayer = true
        separator.layer?.backgroundColor = DesignTokens.Settings.rowSeparator.cgColor
        separator.translatesAutoresizingMaskIntoConstraints = false
        addSubview(separator)

        dirtyLabel.font = DesignTokens.Typography.footnote
        dirtyLabel.textColor = .secondaryLabelColor
        dirtyLabel.isHidden = true

        let stack = NSStackView(views: [resetButton, dirtyLabel, NSView(), cancelButton, saveButton])
        stack.orientation = .horizontal
        stack.alignment = .centerY
        stack.spacing = DesignTokens.Settings.footerGap
        stack.setCustomSpacing(DesignTokens.Settings.footerResetGap, after: resetButton)
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        (stack.arrangedSubviews[2]).setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)

        NSLayoutConstraint.activate([
            separator.topAnchor.constraint(equalTo: topAnchor),
            separator.leadingAnchor.constraint(equalTo: leadingAnchor),
            separator.trailingAnchor.constraint(equalTo: trailingAnchor),
            separator.heightAnchor.constraint(equalToConstant: DesignTokens.Settings.hairline),

            stack.leadingAnchor.constraint(equalTo: leadingAnchor, constant: DesignTokens.Settings.footerSide),
            stack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -DesignTokens.Settings.footerSide),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        applyColors()
        separator.layer?.backgroundColor = DesignTokens.Settings.rowSeparator.cgColor
    }

    private func applyColors() {
        layer?.backgroundColor = DesignTokens.Settings.footerBackground.cgColor
    }
}


extension NSStackView {
    /// Добавляет элемент и растягивает его на всю ширину стека.
    func addArrangedFullWidth(_ view: NSView) {
        addArrangedSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        view.widthAnchor.constraint(equalTo: widthAnchor).isActive = true
    }
}

// MARK: - Табличные данные

private final class SettingsTableHeaderView: NSTableHeaderView {
    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        DesignTokens.Settings.cardBackground.setFill()
        dirtyRect.fill()
        guard let tableView else { return }

        for (index, column) in tableView.tableColumns.enumerated() {
            let rect = headerRect(ofColumn: index)
            if rect.intersects(dirtyRect) {
                let title = column.headerCell.attributedStringValue
                let height = ceil(title.size().height)
                let inset = DesignTokens.Settings.rowHorizontalInset
                let titleRect = NSRect(x: rect.minX + inset, y: floor(rect.midY - height / 2),
                                       width: rect.width - 2 * inset, height: height)
                title.draw(with: titleRect, options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine])
                if index < tableView.numberOfColumns - 1 {
                    DesignTokens.Settings.rowSeparator.setFill()
                    NSRect(x: rect.maxX - DesignTokens.Settings.dividerWidth, y: rect.minY + DesignTokens.Settings.dividerInset, width: DesignTokens.Settings.dividerWidth, height: rect.height - DesignTokens.Settings.dividerTrim).fill()
                }
            }
        }
        DesignTokens.Settings.cardBorder.setFill()
        NSRect(x: bounds.minX, y: bounds.maxY - DesignTokens.Settings.ruleThickness, width: bounds.width, height: DesignTokens.Settings.ruleThickness).fill()
    }
}

final class SettingsDataTable: NSView, NSTableViewDataSource, NSTableViewDelegate {
    struct Column {
        let id: String
        let title: String
        var width: CGFloat = DesignTokens.Settings.defaultColumnWidth
        var fixed = false
        var headerAlignment: NSTextAlignment = .left
    }

    enum CellLayout { case fill, leading, trailing }

    let table = NSTableView()
    private let count = NSTextField(labelWithString: "")
    private let emptyLabel = NSTextField(labelWithString: "")
    private let scroll = NSScrollView()
    private var rows: [[NSView]] = []

    init(_ title: String, columns: [Column], rowHeight: CGFloat = DesignTokens.Settings.tableRowHeight, height: CGFloat = DesignTokens.Settings.tableDefaultHeight,
         header: NSView? = nil, actions: [NSButton] = [], empty: String = "Нет записей") {
        super.init(frame: .zero)
        table.setAccessibilityLabel(title)
        table.style = .plain
        table.backgroundColor = .controlBackgroundColor
        table.usesAlternatingRowBackgroundColors = true
        table.gridStyleMask = []
        table.allowsColumnReordering = false
        table.rowHeight = rowHeight
        table.intercellSpacing = .zero
        table.columnAutoresizingStyle = .uniformColumnAutoresizingStyle
        table.headerView = SettingsTableHeaderView(frame: NSRect(x: 0, y: 0, width: 0, height: DesignTokens.Settings.tablePanelHeight))
        for value in columns {
            let column = NSTableColumn(identifier: NSUserInterfaceItemIdentifier(value.id))
            column.title = value.title
            column.headerCell.alignment = value.headerAlignment
            column.width = value.width
            column.minWidth = value.fixed ? value.width : 90
            column.maxWidth = value.fixed ? value.width : 1000
            column.resizingMask = value.fixed ? [] : [.autoresizingMask, .userResizingMask]
            table.addTableColumn(column)
        }

        scroll.documentView = table
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.borderType = .noBorder
        scroll.heightAnchor.constraint(equalToConstant: height).isActive = true

        emptyLabel.stringValue = empty
        emptyLabel.textColor = .secondaryLabelColor
        emptyLabel.alignment = .center
        emptyLabel.translatesAutoresizingMaskIntoConstraints = false
        scroll.addSubview(emptyLabel)
        NSLayoutConstraint.activate([
            emptyLabel.centerXAnchor.constraint(equalTo: scroll.centerXAnchor),
            emptyLabel.centerYAnchor.constraint(equalTo: scroll.centerYAnchor),
            emptyLabel.leadingAnchor.constraint(greaterThanOrEqualTo: scroll.leadingAnchor, constant: DesignTokens.Settings.tableEmptyInset),
            emptyLabel.trailingAnchor.constraint(lessThanOrEqualTo: scroll.trailingAnchor, constant: -DesignTokens.Settings.tableEmptyInset)
        ])

        count.font = DesignTokens.Typography.footnote
        count.textColor = .secondaryLabelColor
        let spacer = NSView()
        spacer.setContentHuggingPriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        spacer.setContentCompressionResistancePriority(NSLayoutConstraint.Priority(1), for: .horizontal)
        let footer = NSStackView(views: actions + [spacer, count])
        footer.alignment = .centerY
        footer.spacing = DesignTokens.Settings.tableFooterGap
        let card = SettingsCard()
        if let header { card.addRow(SettingsContentRow(header, verticalInset: DesignTokens.Settings.headerRowInset)) }
        card.addRow(scroll)
        let footerRow = SettingsContentRow(footer, verticalInset: DesignTokens.Settings.footerRowInset)
        footerRow.heightAnchor.constraint(greaterThanOrEqualToConstant: DesignTokens.Settings.tablePanelHeight - DesignTokens.Settings.ruleThickness).isActive = true
        card.addRow(SettingsSeparatorView(height: DesignTokens.Settings.ruleThickness, color: DesignTokens.Settings.cardBorder), separated: false)
        card.addRow(footerRow, separated: false)
        addSubview(card)
        card.translatesAutoresizingMaskIntoConstraints = false
        NSLayoutConstraint.activate([
            card.leadingAnchor.constraint(equalTo: leadingAnchor),
            card.trailingAnchor.constraint(equalTo: trailingAnchor),
            card.topAnchor.constraint(equalTo: topAnchor),
            card.bottomAnchor.constraint(equalTo: bottomAnchor)
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func layout() {
        super.layout()
        table.sizeToFit()
    }

    func showCount(_ total: Int, selected: Int = 0, visible: Int? = nil, empty: String? = nil) {
        count.stringValue = (selected > 0 ? "Выбрано: \(selected). " : "") + "Всего: \(total)"
        emptyLabel.isHidden = (visible ?? total) > 0
        if let empty { emptyLabel.stringValue = empty }
    }

    func showRows(_ rows: [[NSView]]) {
        self.rows = rows
        table.dataSource = self
        table.delegate = self
        table.reloadData()
        showCount(rows.count)
    }

    func numberOfRows(in tableView: NSTableView) -> Int { rows.count }

    func tableView(_ tableView: NSTableView, viewFor column: NSTableColumn?, row: Int) -> NSView? {
        guard let column, let index = tableView.tableColumns.firstIndex(of: column),
              rows.indices.contains(row), rows[row].indices.contains(index) else { return nil }
        return rows[row][index]
    }

    static func iconButton(_ symbol: String, _ title: String, target: AnyObject?, action: Selector?) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        button.imagePosition = .imageOnly
        button.bezelStyle = .rounded
        button.controlSize = .small
        button.toolTip = title
        button.setAccessibilityLabel(title)
        button.widthAnchor.constraint(equalToConstant: DesignTokens.Settings.iconButtonWidth).isActive = true
        return button
    }

    static func padded(_ view: NSView, layout: CellLayout = .fill) -> NSView {
        let cell = NSTableCellView()
        cell.addSubview(view)
        view.translatesAutoresizingMaskIntoConstraints = false
        let inset = DesignTokens.Settings.rowHorizontalInset
        var constraints = [view.centerYAnchor.constraint(equalTo: cell.centerYAnchor)]
        if layout != .trailing {
            constraints.append(view.leadingAnchor.constraint(equalTo: cell.leadingAnchor, constant: inset))
        }
        if layout != .leading {
            constraints.append(view.trailingAnchor.constraint(equalTo: cell.trailingAnchor, constant: -inset))
        }
        NSLayoutConstraint.activate(constraints)
        return cell
    }

    static func label(_ text: String, secondary: Bool = false, alignment: NSTextAlignment = .left) -> NSTextField {
        let field = NSTextField(labelWithString: text)
        field.font = secondary ? DesignTokens.Typography.footnote : DesignTokens.Typography.rowTitle
        field.textColor = secondary ? .secondaryLabelColor : .labelColor
        field.alignment = alignment
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        field.toolTip = text
        return field
    }
}
