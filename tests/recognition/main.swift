import AppKit
import Darwin

let cleanupEnvironment = ProcessInfo.processInfo.environment
if let stopFile = cleanupEnvironment["RUNVOICE_SESSION_CLEANUP_LOOP"] {
    while !FileManager.default.fileExists(atPath: stopFile) {
        _ = Paths.cleanupAbandonedSessions()
        Thread.sleep(forTimeInterval: 0.005)
    }
    exit(0)
}
if cleanupEnvironment["RUNVOICE_SESSION_CLEANUP_ONCE"] == "1" {
    _ = Paths.cleanupAbandonedSessions()
    exit(0)
}

let application = NSApplication.shared
application.setActivationPolicy(.accessory)
var checks = 0
func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}
func spin(_ duration: TimeInterval = 0.03) {
    RunLoop.main.run(until: Date().addingTimeInterval(duration))
}
func waitFor(_ message: String, _ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(4)
    while !condition(), Date() < deadline { spin() }
    expect(condition(), message)
}
func descendants(_ view: NSView) -> [NSView] {
    [view] + view.subviews.flatMap(descendants)
}

func captureStorageWindow(_ window: NSWindow, as name: String) throws {
    guard let directory = ProcessInfo.processInfo.environment["RUNVOICE_SETTINGS_STORAGE_SNAPSHOTS"],
          let view = window.contentView else { return }
    window.displayIfNeeded()
    guard let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
    view.cacheDisplay(in: view.bounds, to: bitmap)
    let image = NSImage(size: view.bounds.size)
    window.effectiveAppearance.performAsCurrentDrawingAppearance {
        image.lockFocus()
        window.backgroundColor.setFill()
        view.bounds.fill()
        if let cg = bitmap.cgImage, let context = NSGraphicsContext.current?.cgContext {
            context.draw(cg, in: view.bounds)
        }
        image.unlockFocus()
    }
    guard let tiff = image.tiffRepresentation else { return }
    try NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?
        .write(to: URL(fileURLWithPath: directory).appendingPathComponent(name + ".png"))
}

func dismissStorageAlert(_ sheet: NSWindow) {
    descendants(sheet.contentView!).compactMap { $0 as? NSButton }.first { $0.title == "ОК" }!.performClick(nil)
    waitFor("Диалог закрывается по ОК") { sheet.sheetParent == nil }
}

func testSettingsStorage() throws {
    let url = SettingsStore.url
    let original = try? Data(contentsOf: url)
    let originalHistory = try? Data(contentsOf: Paths.history)
    defer {
        _ = chflags(url.path, 0)
        if let original { try? original.write(to: url, options: .atomic) }
        else { try? FileManager.default.removeItem(at: url) }
        if let originalHistory { try? originalHistory.write(to: Paths.history, options: .atomic) }
        else { try? FileManager.default.removeItem(at: Paths.history) }
        HistoryStore.shared.load()
    }

    var initial = Settings()
    initial.language = "auto"
    initial.promptSummary = "Прежний промпт"
    try SettingsStore.save(initial)
    let before = try Data(contentsOf: url)

    let settings = SettingsWindow()
    var commonSaves = 0, apiSaves = 0
    settings.onSettingsSaved = { commonSaves += 1 }
    settings.onAPISettingsSaved = { apiSaves += 1 }
    settings.show()
    settings.selectTab("api")
    let root = settings.window!.contentView!
    let port = descendants(root).compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "api-port" }!
    let save = descendants(root).compactMap { $0 as? NSButton }.first { $0.title == "Сохранить" }!
    port.stringValue = "9012"
    settings.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: port))

    expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0, "Тестовый файл защищён от записи")
    save.performClick(nil)
    waitFor("API-only показывает ошибку вместо закрытия окна") { settings.window?.attachedSheet != nil }
    let saveError = settings.window!.attachedSheet!
    expect(descendants(saveError.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }
        .contains("Не удалось сохранить настройки"), "Ошибка записи указана явно")
    settings.show()
    expect(port.stringValue == "9012" && commonSaves == 0 && apiSaves == 0, "API-only сохраняет черновик и не применяет настройки")
    try captureStorageWindow(saveError, as: "settings-write-error")
    dismissStorageAlert(saveError)

    settings.selectTab("models")
    let language = descendants(root).compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "Язык распознавания" }!
    language.selectItem(withTitle: "English")
    save.performClick(nil)
    waitFor("Обычное сохранение показывает ошибку записи") { settings.window?.attachedSheet != nil }
    expect(language.titleOfSelectedItem == "English" && commonSaves == 0 && apiSaves == 0,
           "Ошибочное сохранение оставляет язык в черновике без callback")
    dismissStorageAlert(settings.window!.attachedSheet!)

    let transcribe = AudioTranscribeWindow(runner: DictationRunner())
    transcribe.showSummarySample(transcript: "На встрече решили обновить тест-план.",
                                 summary: "Решение: обновить тест-план.",
                                 fileName: "Планирование.m4a", prompt: "Выдели решения и задачи.")
    transcribe.show()
    let transcribeViews = descendants(transcribe.window!.contentView!)
    let savePrompt = transcribeViews.compactMap { $0 as? NSButton }.first { $0.title == "Сохранить по умолчанию" }!
    let prompt = transcribeViews.compactMap { $0 as? NSTextView }.first { $0.accessibilityLabel() == "Промпт саммари" }!
    savePrompt.performClick(nil)
    expect(transcribeViews.compactMap { ($0 as? NSTextField)?.stringValue }.contains("Не удалось сохранить промпт саммари")
           && prompt.string == "Выдели решения и задачи.", "Ошибка записи промпта видна, введённый текст остаётся")
    let promptErrorField = transcribeViews.compactMap { $0 as? NSTextField }
        .first { $0.stringValue == "Не удалось сохранить промпт саммари" }!
    let isDark = transcribe.window!.effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
    let expectedError = isDark
        ? NSColor(srgbRed: 255 / 255.0, green: 149 / 255.0, blue: 140 / 255.0, alpha: 1)
        : NSColor(srgbRed: 163 / 255.0, green: 33 / 255.0, blue: 32 / 255.0, alpha: 1)
    let actualError = promptErrorField.textColor!.usingColorSpace(.sRGB)!
    expect(abs(actualError.redComponent - expectedError.redComponent) < 0.01
           && abs(actualError.greenComponent - expectedError.greenComponent) < 0.01
           && abs(actualError.blueComponent - expectedError.blueComponent) < 0.01,
           "Строка ошибки промпта использует согласованный цвет темы")
    try captureStorageWindow(transcribe.window!, as: "transcribe-summary-write-error")
    let after = try Data(contentsOf: url)
    expect(before == after, "Все ошибочные сохранения оставили файл без изменений")

    expect(chflags(url.path, 0) == 0, "Тестовое хранилище снова доступно")
    save.performClick(nil)
    expect(commonSaves == 1 && SettingsStore.load().language == "en", "Повтор успешно сохраняет обычный черновик")
    savePrompt.performClick(nil)
    let saved = SettingsStore.load()
    expect(saved.promptSummary == prompt.string && saved.language == "en" && saved.apiPort == 9012,
           "Сохранение промпта опирается на свежие настройки, сохраняя язык и порт")
    transcribe.window?.orderOut(nil)

    let damaged = Data("{\"providers\":[],".utf8)
    try damaged.write(to: url, options: .atomic)
    try Data("[".utf8).write(to: Paths.history, options: .atomic)
    let reopening = SettingsWindow()
    reopening.show()
    waitFor("При открытии над нечитаемыми настройками есть диалог восстановления") { reopening.window?.attachedSheet != nil }
    reopening.selectTab("history")
    let recovery = reopening.window!.attachedSheet!
    let labels = descendants(recovery.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }
    expect(labels.contains("Не удалось прочитать файл настроек") && labels.contains { $0.hasSuffix("/settings.json") },
           "В диалоге восстановления указан путь к исходному файлу")
    try captureStorageWindow(recovery, as: "settings-read-error")
    dismissStorageAlert(recovery)
    waitFor("После диалога настроек показывается отдельный диалог истории") { reopening.window?.attachedSheet != nil }
    let historyRecovery = reopening.window!.attachedSheet!
    let historyLabels = descendants(historyRecovery.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }
    expect(historyLabels.contains("Не удалось прочитать файл истории") && historyLabels.contains { $0.hasSuffix("/history.json") },
           "Путь к нечитаемой истории указан отдельно")
    let historyButtons = descendants(reopening.window!.contentView!).compactMap { $0 as? NSButton }
    expect(historyButtons.contains { $0.title == "Удалить" && !$0.isEnabled } &&
           historyButtons.contains { $0.title == "Очистить историю…" && !$0.isEnabled },
           "При нечитаемой истории оба действия записи недоступны")
    try captureStorageWindow(historyRecovery, as: "history-read-error")
    dismissStorageAlert(historyRecovery)
    reopening.selectTab("history")
    expect(reopening.window?.attachedSheet == nil, "Диалог истории показан один раз")
    transcribe.show()
    expect(transcribe.window?.attachedSheet == nil, "Второе окно не повторяет предупреждение об этом файле")
    let preserved = try Data(contentsOf: url)
    expect(preserved == damaged, "Открытие окон не заменяет повреждённый файл")
    reopening.window?.orderOut(nil)
    transcribe.window?.orderOut(nil)
}

func testUnchangedProviderKey() throws {
    let provider = AIProvider(name: "Первый профиль", kind: .openai, model: "fixture",
                              baseURL: "http://127.0.0.1:10001")
    let original = SettingsStore.load()
    defer {
        Keychain.delete(account: provider.keychainAccount)
        try? SettingsStore.save(original)
    }
    var before = Settings()
    before.providers = [provider]
    before.language = "auto"
    try SettingsStore.save(before)
    Keychain.set("test-first", for: provider.keychainAccount)
    let settings = SettingsWindow()
    settings.show()
    settings.selectTab("models")
    let views = descendants(settings.window!.contentView!)
    let language = views.compactMap { $0 as? NSPopUpButton }.first { $0.accessibilityLabel() == "Язык распознавания" }!
    let save = views.compactMap { $0 as? NSButton }.first { $0.title == "Сохранить" }!
    Keychain.set("test-rotated", for: provider.keychainAccount)
    language.selectItem(withTitle: "English")
    save.performClick(nil)
    expect(SettingsStore.load().language == "en" && Keychain.value(for: provider.keychainAccount) == "test-rotated",
           "Сохранение несвязанных настроек не переписывает неизменённый ключ")

    Keychain.testFailure = { operation, account in operation == .read && account == provider.keychainAccount }
    settings.show()
    settings.selectTab("models")
    language.selectItem(withTitle: "Русский")
    save.performClick(nil)
    Keychain.testFailure = nil
    expect(SettingsStore.load().language == "ru" && Keychain.value(for: provider.keychainAccount) == "test-rotated",
           "Пустое поле при недоступном Keychain не удаляет ключ и не блокирует несвязанные настройки")
}

func testProviderKeyWindows() throws {
    let original = SettingsStore.load()
    try SettingsStore.save(Settings())
    var accounts: [String] = []
    defer {
        Keychain.testFailure = nil
#if RUNVOICE_TEST_BUILD
        SettingsStore.testMarkerFailure = nil
#endif
        try? FileManager.default.removeItem(at: SettingsStore.keyWriteMarkerURL)
        for account in accounts { Keychain.delete(account: account) }
        try? SettingsStore.save(original)
    }

    let settings = SettingsWindow()
    var saves = 0
    settings.onSettingsSaved = { saves += 1 }
    settings.show()
    settings.selectTab("providers")
    let root = settings.window!.contentView!
    func button(_ predicate: (NSButton) -> Bool) -> NSButton {
        descendants(root).compactMap { $0 as? NSButton }.first(where: predicate)!
    }
    let save = button { $0.title == "Сохранить" }
    let add = button { $0.accessibilityLabel() == "Добавить провайдера…" }

    func inModal(_ action: @escaping (NSView) -> Void) {
        let timer = Timer(timeInterval: 0.1, repeats: false) { _ in
            action(NSApp.modalWindow!.contentView!)
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
    }

    func finishEditing(_ root: NSView, name: String? = nil, key: String) {
        let fields = descendants(root).compactMap { $0 as? NSTextField }
        func field(_ title: String) -> NSTextField {
            let label = fields.first { !$0.isEditable && $0.stringValue == title }!
            return (label.superview as! NSStackView).arrangedSubviews.compactMap { $0 as? NSTextField }
                .first { $0.isEditable }!
        }
        if let name {
            field("Название").stringValue = name
            field("Модель").stringValue = "fixture"
            field("Базовый URL").stringValue = "http://127.0.0.1:10103"
        }
        field("API-ключ").stringValue = key
        descendants(root).compactMap { $0 as? NSButton }.first { $0.title == "Сохранить" }!.performClick(nil)
    }

    inModal { finishEditing($0, name: "Один", key: "test-one") }
    add.performClick(nil)
    inModal { finishEditing($0, name: "Два", key: "test-two") }
    add.performClick(nil)
    save.performClick(nil)
    let profiles = SettingsStore.load().providers
    accounts = profiles.map(\.keychainAccount)
    expect(saves == 1 && profiles.count == 2 &&
           Keychain.value(for: accounts[0]) == "test-one" && Keychain.value(for: accounts[1]) == "test-two",
           "Окно сохраняет два профиля с собственными ключами в тестовом Keychain")

    func edit(_ profile: AIProvider, key: String) {
        let item = NSMenuItem(title: "Изменить…", action: nil, keyEquivalent: "")
        item.representedObject = profile.id
        inModal { finishEditing($0, key: key) }
        NSApp.sendAction(NSSelectorFromString("editProviderMenu:"), to: settings, from: item)
    }

    settings.show()
    settings.selectTab("providers")
    edit(profiles[0], key: "test-one-edited")
    edit(profiles[1], key: "test-two-edited")
    Keychain.testFailure = { operation, _ in operation == .set }
    save.performClick(nil)
    waitFor("Ошибка записи ключа видна в настройках") { settings.window?.attachedSheet != nil }
    try captureStorageWindow(settings.window!.attachedSheet!, as: "settings-key-write-error")
    expect(saves == 1, "Ошибка Keychain не сигнализирует о применении изменений")
    dismissStorageAlert(settings.window!.attachedSheet!)

    var attempts = 0
    Keychain.testFailure = { operation, _ in
        guard operation == .set else { return false }
        attempts += 1
        return attempts > 1
    }
    save.performClick(nil)
    waitFor("Неудача отката видна в настройках") { settings.window?.attachedSheet != nil }
    let failure = settings.window!.attachedSheet!
    expect(descendants(failure.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }
        .contains("Настройки сохранены не полностью") && saves == 1, "После неудачи отката нет ложного подтверждения")
    try captureStorageWindow(failure, as: "settings-key-rollback-error")
    dismissStorageAlert(failure)
    Keychain.testFailure = nil
#if RUNVOICE_TEST_BUILD
    let blockedJSON = try Data(contentsOf: SettingsStore.url)
    let blockedMarker = try Data(contentsOf: SettingsStore.keyWriteMarkerURL)
    let blockedKeys = accounts.map { Keychain.value(for: $0) }
    var markerWrites = 0
    SettingsStore.testMarkerFailure = { markerWrites += 1; return markerWrites == 2 }
    save.performClick(nil)
    waitFor("Отказ перезаписи маркера виден в настройках") { settings.window?.attachedSheet != nil }
    let markerFailure = settings.window!.attachedSheet!
    expect(descendants(markerFailure.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }
        .contains("Не удалось сохранить настройки") && saves == 1, "Отказ маркера не подтверждает сохранение")
    let afterMarkerFailureJSON = try Data(contentsOf: SettingsStore.url)
    let afterMarkerFailureMarker = try Data(contentsOf: SettingsStore.keyWriteMarkerURL)
    expect(afterMarkerFailureJSON == blockedJSON && afterMarkerFailureMarker == blockedMarker
           && accounts.map({ Keychain.value(for: $0) }) == blockedKeys,
           "Отказ маркера возвращает JSON, ключи и маркер без callback")
    dismissStorageAlert(markerFailure)
    SettingsStore.testMarkerFailure = nil
#endif
    save.performClick(nil)
    expect(saves == 2 && Keychain.value(for: accounts[0]) == "test-one-edited" &&
           Keychain.value(for: accounts[1]) == "test-two-edited", "Повтор сохраняет оба ранее введённых ключа")

    settings.show()
    settings.selectTab("providers")
    edit(profiles[0], key: "test-one-final")
    let table = descendants(root).compactMap { $0 as? NSTableView }.first!
    let row = SettingsStore.load().providers.firstIndex { $0.id == profiles[1].id }!
    let cell = table.view(atColumn: 0, row: row, makeIfNecessary: true)!
    descendants(cell).compactMap { $0 as? NSButton }.first!.performClick(nil)
    inModal { root in
        descendants(root).compactMap { $0 as? NSButton }.first { $0.title == "Удалить" }!.performClick(nil)
    }
    button { $0.title == "Удалить выбранных провайдеров" }.performClick(nil)
    save.performClick(nil)
    settings.show()
    expect(saves == 3 && SettingsStore.load().providers.map(\.id) == [profiles[0].id] &&
           Keychain.value(for: accounts[0]) == "test-one-final" && Keychain.value(for: accounts[1]) == nil,
           "FR-007: после повторного открытия остался только изменённый ключ, удалённый профиль не оставил ключ")
    settings.window?.orderOut(nil)
}

func testMigrationFailureWindow() throws {
    let url = SettingsStore.url
    let original = try? Data(contentsOf: url)
    let direct = Keychain.directAPIKeyAccount
    let legacy = Data(#"{"baseURL":"http://127.0.0.1:10103","model":"legacy-fixture"}"#.utf8)
    defer {
        Keychain.testFailure = nil
        Keychain.delete(account: direct)
        if let original { try? original.write(to: url, options: .atomic) }
        else { try? FileManager.default.removeItem(at: url) }
        _ = SettingsStore.load()
    }

    try legacy.write(to: url, options: .atomic)
    Keychain.set("test-migration", for: direct)
    Keychain.testFailure = { operation, account in operation == .read && account == direct }
    let settings = SettingsWindow()
    settings.show()
    waitFor("Ошибка старой миграции видна в настройках") { settings.window?.attachedSheet != nil }
    let sheet = settings.window!.attachedSheet!
    expect(descendants(sheet.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }
        .contains("Не удалось обновить старые настройки"), "При сбое виден согласованный текст восстановления")
    try captureStorageWindow(sheet, as: "settings-migration-error")
    dismissStorageAlert(sheet)

    let transcribe = AudioTranscribeWindow(runner: DictationRunner())
    transcribe.show()
    let unchanged = try Data(contentsOf: url)
    expect(transcribe.window?.attachedSheet == nil && unchanged == legacy, "Предупреждение не повторяется, старый файл сохраняется")
    transcribe.window?.orderOut(nil)
    settings.window?.orderOut(nil)
}

func testHistoryStorage() throws {
    let url = Paths.history
    let original = try? Data(contentsOf: url)
    let settingsURL = SettingsStore.url
    let originalSettings = try? Data(contentsOf: settingsURL)
    let history = HistoryStore.shared
    defer {
        _ = chflags(url.path, 0)
        if let original { try? original.write(to: url, options: .atomic) }
        else { try? FileManager.default.removeItem(at: url) }
        if let originalSettings { try? originalSettings.write(to: settingsURL, options: .atomic) }
        else { try? FileManager.default.removeItem(at: settingsURL) }
        _ = history.takeWriteFailure()
        history.load()
    }

    try SettingsStore.save(Settings())
    let healthySettings = try Data(contentsOf: settingsURL)
    let damaged = Data("[{\"text\":\"Незавершённая запись\"}".utf8)
    try damaged.write(to: url, options: .atomic)
    history.load()
    history.add(text: "Новая диктовка", raw: nil, model: nil)
    history.prune()
    history.delete(id: UUID())
    history.clear()
    let afterAdd = try Data(contentsOf: url)
    expect(afterAdd == damaged && history.isUnreadable, "Диктовка, обрезка, удаление и очистка не заменяют нечитаемую историю")

    let encoder = JSONEncoder()
    encoder.dateEncodingStrategy = .iso8601
    let fresh = HistoryEntry(id: UUID(), date: Date(), text: "Свежая запись", raw: nil, model: nil)
    let old = HistoryEntry(id: UUID(), date: .distantPast, text: "Давняя запись", raw: nil, model: nil)
    let healthy = try encoder.encode([fresh, old])
    try healthy.write(to: url, options: .atomic)
    let damagedSettings = Data("{".utf8)
    try damagedSettings.write(to: settingsURL, options: .atomic)
    history.add(text: "Новая диктовка", raw: nil, model: nil)
    history.prune()
    let whileSettingsDamaged = try Data(contentsOf: url)
    expect(whileSettingsDamaged == healthy, "Нечитаемые настройки не включают запись и обрезку истории по умолчанию")
    try damaged.write(to: url, options: .atomic)
    history.add(text: "Новая диктовка", raw: nil, model: nil)
    history.prune()
    let unchangedHistory = try Data(contentsOf: url)
    let unchangedSettings = try Data(contentsOf: settingsURL)
    expect(unchangedHistory == damaged && unchangedSettings == damagedSettings, "При повреждении обоих файлов исходные байты сохраняются")

    try healthy.write(to: url, options: .atomic)
    try healthySettings.write(to: settingsURL, options: .atomic)
    let settings = SettingsWindow()
    settings.show()
    settings.selectTab("history")
    let table = descendants(settings.window!.contentView!).compactMap { $0 as? NSTableView }.first!
    expect(table.numberOfRows == 2, "После восстановления история снова видна в окне")

    var changed = false
    let observer = NotificationCenter.default.addObserver(forName: HistoryStore.didChange, object: nil, queue: .main) { _ in changed = true }
    defer { NotificationCenter.default.removeObserver(observer) }
    expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0, "Тестовая история защищена от замены")
    history.clear()
    waitFor("Неуспешная запись истории показывает диалог") { settings.window?.attachedSheet != nil }
    let sheet = settings.window!.attachedSheet!
    expect(descendants(sheet.contentView!).compactMap { ($0 as? NSTextField)?.stringValue }.contains("Не удалось сохранить историю")
           && table.numberOfRows == 2, "Очистка не удаляет строки из таблицы до успешной записи")
    try captureStorageWindow(sheet, as: "history-write-error")
    dismissStorageAlert(sheet)
    settings.window?.orderOut(nil)
    history.delete(id: fresh.id)
    history.add(text: "Не сохранено", raw: nil, model: nil)
    history.prune()
    let afterWriteFailure = try Data(contentsOf: url)
    expect(afterWriteFailure == healthy && history.entries.map(\.id) == [fresh.id, old.id] && !changed,
           "Неуспешные операции не меняют записи на диске и не посылают уведомление об успехе")

    expect(chflags(url.path, 0) == 0, "История снова доступна для записи")
    history.prune()
    expect(changed && history.entries.map(\.id) == [fresh.id], "После восстановления обрезка удаляет только просроченную запись")
    history.delete(id: fresh.id)
    try FileManager.default.removeItem(at: url)
    history.add(text: "После восстановления", raw: nil, model: nil)
    expect(history.entries.map(\.text) == ["После восстановления"], "Отсутствующую историю можно создать заново")
}

func runChecks() throws {
    try testAudioSample()
    var initial = Settings()
    initial.providers = []
    initial.dictationProviderID = nil
    initial.improveProviderID = nil
    initial.fluidModel = .nemotron
    initial.language = "auto"
    try SettingsStore.save(initial)
    HistoryStore.shared.add(text: "Пример записи", raw: nil, model: nil)
    HistoryStore.shared.add(text: "Ещё одна запись", raw: nil, model: nil)
    let isolation = SettingsWindow()
    var commonSaves = 0, apiSaves = 0
    isolation.onSettingsSaved = { commonSaves += 1 }
    isolation.onAPISettingsSaved = { apiSaves += 1 }
    isolation.show(); isolation.selectTab("api")
    let isolationViews = descendants(isolation.window!.contentView!)
    let apiLabels = isolationViews.compactMap { ($0 as? NSTextField)?.stringValue }
    expect(apiLabels.contains("Модель распознавания") && apiLabels.contains("runvoice-active")
           && apiLabels.contains("Использовать для распознавания"), "В API отдельно показаны псевдоним клиента и выбор модели")
    let apiButtons = isolationViews.compactMap { $0 as? NSButton }
    let checkConnection = apiButtons.first { $0.title == "Проверить соединение" }!
    let restartServer = apiButtons.first { $0.title == "Перезапустить сервер" }!
    expect(!checkConnection.isEnabled && !restartServer.isEnabled, "При выключенном API диагностика недоступна")
    let copyAddress = apiButtons.first { $0.accessibilityLabel() == "Копировать адрес API" }!
    let copyAlias = apiButtons.first { $0.accessibilityLabel() == "Копировать модель распознавания API" }!
    let clipboard = NSPasteboard.general
    let previousItems = (clipboard.pasteboardItems ?? []).map { item in
        let copy = NSPasteboardItem()
        for type in item.types { if let data = item.data(forType: type) { copy.setData(data, forType: type) } }
        return copy
    }
    copyAddress.performClick(nil)
    let copiedAddress = clipboard.string(forType: .string)
    copyAlias.performClick(nil)
    let copiedAlias = clipboard.string(forType: .string)
    clipboard.clearContents()
    if !previousItems.isEmpty { clipboard.writeObjects(previousItems) }
    expect(copiedAddress == "http://127.0.0.1:8790/runvoice/v1/audio/transcriptions"
           && copiedAlias == "runvoice-active", "Кнопки копируют адрес и псевдоним отдельно")
    let isolationPort = isolationViews.compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "api-port" }!
    isolationPort.stringValue = "8799"
    isolation.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: isolationPort))
    expect(!copyAddress.isEnabled && copyAlias.isEnabled, "Неверный порт отключает только копирование адреса")
    isolationPort.stringValue = "8790"
    isolation.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: isolationPort))
    let filter = isolationViews.compactMap { $0 as? NSSwitch }.first { $0.identifier?.rawValue == "api-audio-filter" }!
    let dictionary = isolationViews.compactMap { $0 as? NSSwitch }.first { $0.identifier?.rawValue == "api-use-vocabulary" }!
    let threshold = isolationViews.compactMap { $0 as? NSSlider }.first { $0.identifier?.rawValue == "api-minimum-dbfs" }!
    expect(filter.state == .on && dictionary.state == .on && threshold.doubleValue == -55, "Фильтр и словарь API включены, порог -55")
    filter.performClick(nil); dictionary.performClick(nil); threshold.doubleValue = -40
    expect(!threshold.isEnabled, "Выключение фильтра отключает ползунок")
    isolationViews.compactMap { $0 as? NSButton }.first { $0.title == "Сохранить" }!.performClick(nil)
    let apiOnlySaved = SettingsStore.load()
    expect(commonSaves == 0 && apiSaves == 1, "API-only сохранение не вызывает обновление хоткеев, HUD и прогрева диктовки")
    expect(!apiOnlySaved.differsOutsideAPI(from: initial) && !apiOnlySaved.apiUseVocabulary && !apiOnlySaved.apiAudioFilterEnabled && apiOnlySaved.apiMinimumSpeechDbfs == -40, "API-only сохранение сохраняет остальные поля без нормализации")
    try SettingsStore.save(initial)
    let controller = SettingsWindow()
    controller.show()
    controller.selectTab("models")
    let root = controller.window!.contentView!
    func views() -> [NSView] {
        let visible = descendants(root)
        let cells = visible.compactMap { $0 as? NSTableView }.flatMap { table in
            (0..<table.numberOfRows).flatMap { row in
                (0..<table.numberOfColumns).compactMap { table.view(atColumn: $0, row: row, makeIfNecessary: true) }
            }.flatMap(descendants)
        }
        var seen = Set<ObjectIdentifier>()
        return (visible + cells).filter { seen.insert(ObjectIdentifier($0)).inserted }
    }
    func labels() -> [String] { views().compactMap { ($0 as? NSTextField)?.stringValue } }
    func button(_ predicate: (NSButton) -> Bool, line: UInt = #line) -> NSButton {
        let buttons = views().compactMap { $0 as? NSButton }
        guard let match = buttons.first(where: predicate) else {
            preconditionFailure("Кнопка не найдена в сценарии на строке \(line): \(buttons.map(\.title))")
        }
        return match
    }
    controller.selectTab("history")
    let historyList = views().compactMap { $0 as? NSTableView }.first!
    expect(historyList.usesAlternatingRowBackgroundColors && labels().contains("Всего: 2"),
           "История отображает общий счётчик и системное чередование")
    expect(historyList.headerView?.frame.height == 32, "Шапка нативной таблицы имеет высоту 32 pt")
    let search = views().compactMap { $0 as? NSSearchField }.first { $0.placeholderString == "Поиск по тексту" }!
    search.stringValue = "Нет совпадений"
    controller.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: search))
    expect(historyList.numberOfRows == 0 && labels().contains("Всего: 2") && button { $0.title == "Очистить историю…" }.isEnabled,
           "Фильтр истории не меняет общий итог и не блокирует очистку")
    controller.selectTab("general")
    expect(views().contains { $0.identifier?.rawValue == "check-updates" }, "В Основных доступна ручная проверка обновлений")
    expect(labels().contains { $0.contains("Проверка при запуске и раз в сутки") }, "Основные показывают состояние механизма обновлений без сетевого запуска в тестах")
    expect(!views().contains { $0.identifier?.rawValue == "record-audio-sample" }, "В разделе Основные нет записи сэмпла")
    let sidebarSearch = views().compactMap { $0 as? NSSearchField }.first!
    expect(sidebarSearch.frame.height == 32, "Боковой поиск имеет высоту 32 pt")
    func filterSidebar(_ text: String) {
        sidebarSearch.stringValue = text
        application.sendAction(sidebarSearch.action!, to: sidebarSearch.target, from: sidebarSearch)
    }
    filterSidebar("словарь")
    expect(views().compactMap { $0 as? SettingsSidebarItem }.filter { !$0.isHidden }.map(\.title) == ["Словарь"],
           "Поиск оставляет только совпадающий раздел")
    filterSidebar("zzz")
    let emptySearch = views().compactMap { $0 as? NSTextField }.first { $0.stringValue == "Ничего не найдено" }
    expect(emptySearch?.isHidden == false, "Поиск без совпадений показывает пустое состояние")
    filterSidebar("")
    expect(emptySearch?.isHidden == true, "Очистка поиска скрывает пустое состояние")
    expect(views().compactMap { $0 as? SettingsSidebarItem }.allSatisfy { !$0.isHidden },
           "Очистка поиска возвращает все разделы")
    let hotkeysItem = views().compactMap { $0 as? SettingsSidebarItem }.first { $0.pageID == "hotkeys" }!
    hotkeysItem.performClick(nil)
    expect(views().contains { $0.identifier?.rawValue == "pause-recording-on-space" },
           "Клик по пункту сайдбара открывает раздел")
    let draftPause = views().compactMap { $0 as? NSSwitch }
        .first { $0.identifier?.rawValue == "pause-recording-on-space" }!
    draftPause.state = .off
    views().compactMap { $0 as? SettingsSidebarItem }.first { $0.pageID == "general" }!.performClick(nil)
    hotkeysItem.performClick(nil)
    expect(draftPause.state == .off, "Клик по сайдбару сохраняет черновик")
    draftPause.state = .on
    controller.selectTab("general")
    let version = views().compactMap { $0 as? SampleAccessLabel }.first { $0.identifier?.rawValue == "settings-version" }!
    let testVersion = Bundle.main.object(forInfoDictionaryKey: "RVTestVersion") as? String ?? ""
    let baseVersion = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
    expect(!testVersion.isEmpty, "Тестовая сборка содержит RVTestVersion")
    let pattern = "^" + NSRegularExpression.escapedPattern(for: baseVersion) + "-test\\+(?:[0-9a-f]{7}|nogit)(?:-dirty)?$"
    expect(testVersion.range(of: pattern, options: .regularExpression) != nil,
           "RVTestVersion соответствует формату тестовой версии")
    expect(version.stringValue == "v\(testVersion)", "Строка версии показывает помеченную тестовую версию")
    expect(version.stringValue.hasPrefix("v\(baseVersion)-test+"),
           "Строка версии содержит пометку тестовой сборки")
    expect(labels().contains { $0.hasPrefix("Версия \(testVersion).") },
           "Статус обновлений показывает помеченную тестовую версию")
    for count in 1...3 {
        let event = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                      timestamp: ProcessInfo.processInfo.systemUptime,
                                      windowNumber: controller.window!.windowNumber,
                                      context: nil, eventNumber: count, clickCount: count, pressure: 1)!
        version.mouseDown(with: event)
        expect(controller.window!.attachedSheet == nil, "Первые три клика по версии не открывают скрытую модалку")
    }
    let fourth = NSEvent.mouseEvent(with: .leftMouseDown, location: .zero, modifierFlags: [],
                                   timestamp: ProcessInfo.processInfo.systemUptime,
                                   windowNumber: controller.window!.windowNumber,
                                   context: nil, eventNumber: 4, clickCount: 4, pressure: 1)!
    version.mouseDown(with: fourth)
    waitFor("Четвёртый клик открывает модальное окно") { controller.window!.attachedSheet?.title == "Аудиосэмплы" }
    let sampleSheet = controller.window!.attachedSheet!
    version.mouseDown(with: fourth)
    expect(controller.window!.attachedSheet === sampleSheet, "Повторное открытие не дублирует модалку")
    let sampleButtons = descendants(sampleSheet.contentView!).compactMap { $0 as? NSButton }
    expect(["Запись сэмпла", "Папка сэмплов", "Выбрать папку сэмпла…"].allSatisfy { title in sampleButtons.contains { $0.title == title } },
           "Скрытая модалка содержит все три действия с сэмплами")
    sampleButtons.first { $0.title == "Закрыть" }!.performClick(nil)
    waitFor("Скрытая модалка закрыта") { controller.window!.attachedSheet == nil }
    controller.selectTab("api")
    let apiEnabled = views().compactMap { $0 as? NSSwitch }.first { $0.identifier?.rawValue == "api-enabled" }!
    let apiImprove = views().compactMap { $0 as? NSSwitch }.first { $0.identifier?.rawValue == "api-improve-text" }!
    let apiPort = views().compactMap { $0 as? NSTextField }.first { $0.identifier?.rawValue == "api-port" }!
    expect(apiEnabled.state == .off && apiImprove.state == .off && apiPort.stringValue == "8790",
           "Раздел API содержит независимые выключенные переключатели и порт 8790")
    root.layoutSubtreeIfNeeded()
    expect(apiEnabled.convert(apiEnabled.bounds, to: root).intersects(root.bounds) && apiEnabled.window != nil, "Элементы API видны в области раздела после раскладки прокрутки")
    expect(labels().contains { $0.contains("127.0.0.1:8790/runvoice/v1/audio/transcriptions") }, "Раздел показывает полный совместимый адрес")
    let apiModel = views().compactMap { $0 as? NSPopUpButton }.first { $0.identifier?.rawValue == "api-recognition-model" }!
    expect(apiModel.titleOfSelectedItem == "Как в приложении", "Модель API наследуется по умолчанию")
    expect(!apiModel.itemTitles.contains { $0.hasPrefix("FluidAudio") }, "Нескачанные FluidAudio отсутствуют в списке API")
    controller.selectTab("hotkeys")
    let pauseOnSpace = views().compactMap { $0 as? NSSwitch }
        .first { $0.identifier?.rawValue == "pause-recording-on-space" }!
    let pauseTitle = (pauseOnSpace.accessibilityTitleUIElement() as? NSTextField)?.stringValue
    expect(pauseOnSpace.state == .on && pauseTitle == "Пауза диктовки по пробелу",
           "Пауза по пробелу доступна в разделе Хоткеи и включена по умолчанию")
    expect(labels().contains { $0.contains("на паузе Enter") }
        && labels().contains { $0.contains("на паузе Esc") }, "Enter и Esc объясняют действие на паузе")
    pauseOnSpace.state = .off
    controller.selectTab("models")
    let technology = views().compactMap { $0 as? NSPopUpButton }
        .first { $0.accessibilityLabel() == "Технология распознавания" }!
    func selectTechnology(_ index: Int) {
        technology.selectItem(at: index)
        application.sendAction(technology.action!, to: technology.target, from: technology)
        spin()
    }
    expect(technology.numberOfItems == 2, "Технология содержит библиотеки, а не имена моделей")
    let whisperButtons = views().compactMap { $0 as? NSButton }.filter { $0.title == "Скачать" }
    expect(whisperButtons.count == WhisperModelCatalog.models.count, "Все модели Whisper видны сразу, без раскрытия скрытого каталога")
    expect(whisperButtons.contains { $0.identifier?.rawValue == "medium-q5_0" }, "Средняя квантованная модель доступна по кнопке")
    expect(!labels().contains(FluidModel.parakeet.title), "В каталоге Whisper нет моделей FluidAudio")
    expect(labels().contains { $0.contains("экспериментальная") }, "Донастройки Whisper явно помечены как экспериментальные")
    let headings = ["Движок", "Найдены на компьютере", "Скачивание"]
    func expectSectionOrder() {
        expect(labels().filter { headings.contains($0) } == headings,
               "Обе технологии показывают движок и две таблицы в одинаковом порядке")
    }
    expectSectionOrder()
    expect(labels().contains("Скачивание"),
           "В каталоге Whisper есть отдельный блок скачивания")
    expect(labels().contains { $0.contains("Язык — подсказка модели") }, "Whisper объясняет язык как подсказку")
    let language = views().compactMap { $0 as? NSPopUpButton }
        .first { $0.accessibilityLabel() == "Язык распознавания" }!
    let preview = views().compactMap { $0 as? RecognitionPreviewControls }.first!
    language.selectItem(at: 0)
    preview.options = RecognitionPreview(enabled: false, lineCount: 7)
    controller.selectTab("dictionary")
    let vocabulary = views().compactMap { $0 as? SpeechVocabularyEditor }.first!
    expect(labels().contains { $0.contains("Whisper —") && $0.contains("Nemotron —")
        && $0.contains("Parakeet и Phonon —") && $0.contains("при отключённой AI-правке")
        && $0.contains("для всех моделей") }, "Словарь объясняет три способа применения и общий этап AI-правки")
    vocabulary.input.string = "Cypress, shared"
    controller.selectTab("models")
    expect(vocabulary.input.string == "Cypress, shared", "Переход между разделами сохраняет незавершённый ввод словаря")
    if !RecognitionTechnology.fluidAudio.isSupported {
        expect(technology.item(at: 1)?.isEnabled == false, "На Intel FluidAudio недоступен")
        controller.window?.orderOut(nil)
        return
    }
    func install(_ model: FluidModel) throws {
        let root = FluidModelStore.directory(for: model)
        let validated = root.appendingPathComponent("validated-model")
        try FileManager.default.createDirectory(at: validated, withIntermediateDirectories: true)
        try validated.path.write(to: root.appendingPathComponent("installed-model"), atomically: true, encoding: .utf8)
    }
    try install(.nemotron)
    selectTechnology(1)
    expectSectionOrder()
    expect(labels().contains { $0.contains("подсказку потоковой модели") }, "Nemotron имеет отдельное пояснение языка")
    expect(language.indexOfSelectedItem == 0 && preview.options == RecognitionPreview(enabled: false, lineCount: 7),
           "Смена технологии сохраняет язык и отключённый предпросмотр с выбранным числом строк")
    expect(vocabulary.input.string == "Cypress, shared", "Смена технологии сохраняет незавершённый словарь")
    func fluidChoice(_ model: FluidModel) -> NSButton {
        button { $0.identifier?.rawValue == model.rawValue && $0.title.isEmpty }
    }
    for model in FluidModel.allCases {
        expect(labels().contains(model.title), "Все модели FluidAudio показаны в совместимом каталоге")
    }
    expect(fluidChoice(.nemotron).state == .on, "Переключение технологии восстанавливает выбранный Nemotron")
    expect(!views().contains { ($0 as? NSButton)?.accessibilityLabel() == "Использовать " + FluidModel.parakeet.title },
           "Нескачанную модель нельзя выбрать до успешной проверки")
    expect(!labels().contains { $0.contains("Whisper") && $0.contains("Turbo") }, "Модели разных технологий не смешиваются")
    expect(!views().contains { ($0 as? NSButton)?.title.contains("резервный Whisper") == true },
           "У FluidAudio нет окна резерва")
    expect(labels().contains { $0.contains("Язык распознавания") }, "Общие параметры доступны для FluidAudio")
    let marker = FluidModelStore.directory(for: .nemotron).appendingPathComponent("installed-model")
    try FileManager.default.removeItem(at: marker)
    button { $0.title == "Сохранить" }.performClick(nil)
    expect(SettingsStore.load().recognitionTechnology == .whisper, "Новая технология без готовой модели не сохраняется")
    expect(labels().contains { $0.contains("Сначала скачайте и проверьте") }, "Недоступная модель объясняется в окне без блокирующего диалога")
    try install(.nemotron)
    selectTechnology(1)
    fluidChoice(.nemotron).performClick(nil)

    let first = WhisperModelStore.modelsDirectory.appendingPathComponent("ggml-tiny.bin")
    let secondModel = WhisperModelCatalog.models.first { $0.experimental }!
    let second = WhisperModelStore.modelsDirectory.appendingPathComponent(secondModel.fileName)
    let fakeModel = Data("lmgg".utf8) + Data(count: 1_000_001)
    try fakeModel.write(to: first)
    try fakeModel.write(to: second)
    selectTechnology(0)
    expect(labels().contains { $0.contains("Язык — подсказка модели") }, "Возврат к Whisper восстанавливает его пояснение")
    button { $0.identifier?.rawValue == second.path && $0.title.isEmpty }.performClick(nil)
    expect(labels().contains { $0.contains("экспериментальная") },
           "У установленного экспериментального Whisper сохраняется пометка")
    expect(!labels().contains("Папки и скрытые модели"), "Отдельного списка папок и скрытых моделей нет")
    selectTechnology(1)
    expect(fluidChoice(.nemotron).state == .on, "Выбор модели сохраняется при смене технологии")
    expect(SettingsStore.load().recognitionTechnology == .whisper, "Черновые переключения не сохраняются автоматически")

    // Настоящий дочерний процесс проверяет поведение UI при загрузке и отмене.
    let helper = Bundle.main.resourceURL!.appendingPathComponent("RunvoiceASR")
    try FileManager.default.createDirectory(at: helper.deletingLastPathComponent(), withIntermediateDirectories: true)
    try """
    #!/usr/bin/env python3
    import sys, json, time, pathlib
    root = pathlib.Path(sys.argv[2])
    print('RUNVOICE_ASR ' + json.dumps({'event': 'progress', 'progress': 0.5}), flush=True)
    time.sleep(0.4)
    model = root / 'validated-model'
    model.mkdir(parents=True, exist_ok=True)
    (root / 'installed-model').write_text(str(model))
    print('RUNVOICE_ASR ' + json.dumps({'event': 'installed'}), flush=True)
    """.write(to: helper, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
    button { $0.identifier?.rawValue == FluidModel.nemotron.rawValue && $0.title == "Проверить" }.performClick(nil)
    waitFor("Прогресс проверки виден в строке установленной модели") {
        labels().contains { $0.contains("Проверка: 50%") }
    }
    expect(!button { $0.identifier?.rawValue == FluidModel.nemotron.rawValue && $0.title == "Удалить модель…" }.isEnabled,
           "Проверяемую модель нельзя удалить")
    button { $0.title == "Отменить проверку" }.performClick(nil)
    expect(FluidModelStore.installed(.nemotron), "Отмена проверки сохраняет установленную модель")
    button { $0.identifier?.rawValue == FluidModel.parakeet.rawValue && $0.title == "Скачать" }.performClick(nil)
    let progressDeadline = Date().addingTimeInterval(4)
    while !labels().contains(where: { $0.contains("50%") }), Date() < progressDeadline { spin() }
    if !labels().contains(where: { $0.contains("50%") }) {
        FileHandle.standardError.write(Data("Download diagnostics: \(labels()) helper=\(helper.path) executable=\(FileManager.default.isExecutableFile(atPath: helper.path))\n".utf8))
    }
    expect(labels().contains { $0.contains("50%") }, "Прогресс загрузки виден в строке модели")
    button { $0.title == "Отменить загрузку" }.performClick(nil)
    spin(0.5)
    expect(!FluidModelStore.installed(.parakeet), "Отмена не создаёт маркер установки")
    button { $0.identifier?.rawValue == FluidModel.parakeet.rawValue && $0.title == "Скачать" }.performClick(nil)
    selectTechnology(0)
    waitFor("Фоновая загрузка заканчивается при открытом каталоге Whisper") { FluidModelStore.installed(.parakeet) }
    selectTechnology(1)
    expect(fluidChoice(.nemotron).state == .on, "Скачивание другой модели не меняет выбор")
    expect(fluidChoice(.parakeet).isEnabled, "После успешной загрузки выбор модели становится доступен")
    vocabulary.input.string = "Vitest"
    for model in FluidModel.allCases {
        try install(model)
        selectTechnology(1)
        fluidChoice(model).performClick(nil)
        expectSectionOrder()
        expect(labels().contains { model == .nemotron ? $0.contains("подсказку потоковой модели")
            : $0.contains("ограничивает алфавит") && $0.contains("English — латиница")
                && $0.contains("снять это ограничение") }, "Пояснение языка соответствует выбранной модели \(model.rawValue)")
        expect(language.indexOfSelectedItem == 0 && preview.options == RecognitionPreview(enabled: false, lineCount: 7),
               "Рекомендация Авто не меняет выбранный Русский или параметры предпросмотра")
        expect(vocabulary.input.string == "Vitest", "Смена модели не очищает черновик словаря")
    }
    language.selectItem(at: 2)
    fluidChoice(.parakeet).performClick(nil)
    controller.selectTab("api")
    expect(apiModel.itemTitles.contains("FluidAudio · " + FluidModel.nemotron.title), "Список API обновляется после установки моделей")
    apiModel.selectItem(withTitle: "FluidAudio · " + FluidModel.nemotron.title)
    application.sendAction(apiModel.action!, to: apiModel.target, from: apiModel)
    expect(SettingsStore.load().apiRecognitionModel == .application, "Черновой выбор модели API не сохраняется автоматически")
    controller.selectTab("models")
    button { $0.title == "Сохранить" }.performClick(nil)
    let saved = SettingsStore.load()
    expect(saved.recognitionTechnology == .fluidAudio && saved.fluidModel == .parakeet, "Сохранить применяет технологию и модель")
    expect(saved.apiRecognitionModel == .fluidAudio(.nemotron), "Сохранение записывает независимую модель API")
    expect(saved.language == "auto", "Перерисовка каталога сохраняет выбранный язык")
    expect(!saved.previewEnabled && saved.previewLineCount == 7, "Сохранить записывает параметры отдельного блока предпросмотра")
    expect(saved.speechVocabulary == ["Cypress", "shared", "Vitest"], "Сохранение включает прежние термины и незавершённый ввод")
    expect(saved.whisperModelPath == second.path, "Технологии сохраняют независимые выбранные модели, включая явный экспериментальный Whisper")
    expect(!saved.pauseRecordingOnSpace, "Сохранение настроек записывает отключение паузы, не теряя черновик при смене вкладок")
    controller.window?.orderOut(nil)
    let reopened = SettingsWindow()
    reopened.show()
    reopened.selectTab("hotkeys")
    let loadedPause = descendants(reopened.window!.contentView!).compactMap { $0 as? NSSwitch }
        .first { $0.identifier?.rawValue == "pause-recording-on-space" }!
    expect(loadedPause.state == .off, "Повторное открытие Хоткеев восстанавливает отключённую паузу")
    reopened.selectTab("api")
    let restoredAPIModel = descendants(reopened.window!.contentView!).compactMap { $0 as? NSPopUpButton }
        .first { $0.identifier?.rawValue == "api-recognition-model" }!
    expect(restoredAPIModel.titleOfSelectedItem == "FluidAudio · " + FluidModel.nemotron.title,
           "Повторное открытие API восстанавливает отдельную модель")
    reopened.window?.orderOut(nil)
    var missingSettings = saved
    missingSettings.apiRecognitionModel = .whisper("/missing/ggml-removed-model.bin")
    try SettingsStore.save(missingSettings)
    let missingController = SettingsWindow()
    missingController.show(); missingController.selectTab("api")
    let missingModel = descendants(missingController.window!.contentView!).compactMap { $0 as? NSPopUpButton }
        .first { $0.identifier?.rawValue == "api-recognition-model" }!
    expect(missingModel.titleOfSelectedItem?.hasPrefix("Недоступна:") == true && missingModel.selectedItem?.isEnabled == false,
           "Удалённая модель API остаётся видимой и недоступной без подмены выбора")
    missingController.window?.orderOut(nil)

    let external = Paths.support.appendingPathComponent("ggml-external.bin")
    let unlinkOnly = Paths.support.appendingPathComponent("ggml-keep-file.bin")
    try fakeModel.write(to: external)
    try fakeModel.write(to: unlinkOnly)
    var removalSettings = saved
    removalSettings.whisperExternalModelPaths = [external.path, unlinkOnly.path]
    let removableProvider = AIProvider(name: "Черновики", kind: .openai,
                                       model: "fixture-model",
                                       baseURL: "https://api.example.com/v1")
    let protectedProvider = AIProvider(name: "Защищённый", kind: .anthropic,
                                       model: "fixture-model",
                                       baseURL: "https://api.anthropic.com")
    removalSettings.providers = [removableProvider, protectedProvider]
    removalSettings.dictationProviderID = protectedProvider.id
    try SettingsStore.save(removalSettings)
    controller.show(); controller.selectTab("models"); selectTechnology(0)

    func chooseModalButtons(_ trigger: NSButton, _ choices: [String]) {
        var pending = choices
        let deadline = Date().addingTimeInterval(4)
        let timer = Timer(timeInterval: 0.05, repeats: true) { _ in
            guard let alert = application.modalWindow?.contentView else { return }
            if let title = pending.first,
               let control = descendants(alert).compactMap({ $0 as? NSButton }).first(where: { $0.title == title }) {
                pending.removeFirst()
                control.performClick(nil)
            } else if Date() > deadline {
                application.abortModal()
            }
        }
        RunLoop.main.add(timer, forMode: .modalPanel)
        trigger.performClick(nil)
        timer.invalidate()
        expect(pending.isEmpty, "В диалогах удаления доступны ожидаемые действия: \(choices)")
    }

    func removeModel(_ file: URL, via choices: [String]) {
        chooseModalButtons(button { $0.identifier?.rawValue == file.path && $0.title == "Удалить модель…" }, choices)
    }

    removeModel(first, via: ["Отмена"])
    expect(FileManager.default.fileExists(atPath: first.path), "Отмена удаления управляемой модели сохраняет файл")
    removeModel(external, via: ["Удалить с диска…", "Отмена"])
    expect(FileManager.default.fileExists(atPath: external.path), "Внешняя модель сохраняется без второго подтверждения")
    removeModel(external, via: ["Удалить с диска…", "Удалить с диска"])
    expect(!FileManager.default.fileExists(atPath: external.path), "Подтверждение удаляет только внешний файл")
    removeModel(unlinkOnly, via: ["Удалить из приложения"])
    expect(FileManager.default.fileExists(atPath: unlinkOnly.path) && !labels().contains("ggml-keep-file.bin"),
           "Удаление из приложения скрывает строку и сохраняет внешний файл")
    controller.selectTab("providers")
    let providerTable = views().compactMap { $0 as? NSTableView }.first!
    expect(providerTable.tableColumns.map(\.title) == ["", "Профиль", "Тип", "Модель", ""],
           "В провайдерах только три колонки данных, отметки и действия")
    expect(!button { $0.accessibilityLabel() == "Выбрать провайдера Защищённый" }.isEnabled,
           "Используемый профиль защищён от удаления")
    button { $0.accessibilityLabel() == "Выбрать провайдера Черновики" }.performClick(nil)
    expect(labels().contains("Выбрано: 1. Всего: 2"), "У провайдеров единый счётчик отмеченных строк")

    let fm = FileManager.default
    let partial = WhisperModelStore.modelsDirectory.appendingPathComponent("ggml-tiny.bin.download")
    let temporaryAudio = Paths.state.appendingPathComponent("capture-\(UUID().uuidString).wav")
    let modelLink = WhisperModelStore.modelsDirectory.appendingPathComponent("ggml-linked.bin")
    let vadFile = WhisperModelStore.modelsDirectory.appendingPathComponent("ggml-silero-vad.bin")
    let unfinishedFluid = FluidModelStore.directory(for: .phonon25)
    try Data(count: 1700).write(to: partial)
    try Data(count: 2300).write(to: temporaryAudio)
    try fm.createSymbolicLink(at: modelLink, withDestinationURL: unlinkOnly)
    try fakeModel.write(to: vadFile)
    try fm.removeItem(at: unfinishedFluid.appendingPathComponent("installed-model"))
    let usage = SettingsStorage.measure()
    expect((usage.cache ?? 0) >= 4000 && (usage.models ?? 0) >= Int64(fakeModel.count * 2) && (usage.history ?? 0) > 0,
           "Память считает временные файлы, управляемые модели и историю")
    let unreadable = FluidModelStore.directory(for: .nemotron).appendingPathComponent("unreadable", isDirectory: true)
    try fm.createDirectory(at: unreadable, withIntermediateDirectories: false)
    try Data(count: 100).write(to: unreadable.appendingPathComponent("weights"))
    try fm.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)
    defer { try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path) }
    let partialUsage = SettingsStorage.measure()
    expect(partialUsage.models == nil && partialUsage.total == nil && partialUsage.cache == usage.cache,
           "Недоступный каталог модели влияет только на подсчёт размера моделей и итога")
    let settingsBeforeClear = SettingsStore.load()
    controller.selectTab("general")
    expect(!views().compactMap { $0 as? NSButton }
        .contains { $0.title == "Очистить кеш" || $0.title == "Очистить данные…" },
           "В разделе Память нет кнопок очистки: действия стоят в строках")
    let cacheButton = button { $0.accessibilityLabel() == "Удалить временные файлы" }
    let modelsLink = button { $0.accessibilityLabel() == "Открыть раздел моделей" }
    let historyLink = button { $0.accessibilityLabel() == "Открыть раздел истории" }
    waitFor("Очистка кеша доступна при неполном подсчёте моделей") { cacheButton.isEnabled }
    cacheButton.performClick(nil)
    expect(!fm.fileExists(atPath: partial.path) && !fm.fileExists(atPath: temporaryAudio.path)
           && fm.fileExists(atPath: first.path) && fm.fileExists(atPath: Paths.history.path),
           "Корзина в строке кеша убирает временные файлы без диалога, сохраняя модели и историю")
    expect(SettingsStore.load() == settingsBeforeClear && fm.fileExists(atPath: unlinkOnly.path)
           && fm.fileExists(atPath: modelLink.path) && fm.fileExists(atPath: vadFile.path),
           "Очистка кеша не меняет настройки, внешние файлы, ссылки и VAD")
    waitFor("После очистки размер кеша нулевой, корзина недоступна с подсказкой") {
        !cacheButton.isEnabled && cacheButton.toolTip == "Кеш пуст"
    }
    expect(SettingsStorage.measure().cache == 0, "Размер кеша после очистки равен нулю")
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: unreadable.path)

    controller.selectTab("general")
    modelsLink.performClick(nil)
    expect(labels().contains("Распознавание") && labels().contains("Движок") && fm.fileExists(atPath: first.path),
           "Шеврон строки моделей открывает Распознавание и не удаляет модели")
    controller.selectTab("general")
    historyLink.performClick(nil)
    expect(labels().contains("История") && labels().contains("Всего: 2"),
           "Шеврон строки истории открывает Историю и не удаляет записи")

    HistoryStore.shared.add(text: "Запись только в памяти", raw: nil, model: nil)
    try fm.removeItem(at: Paths.history)
    expect(!HistoryStore.shared.entries.isEmpty, "После внешнего удаления файла записи ещё загружены")
    HistoryStore.shared.clear()
    HistoryStore.shared.add(text: "Новая запись", raw: nil, model: nil)
    expect(HistoryStore.shared.entries.map(\.text) == ["Новая запись"],
           "После очистки отсутствующая на диске история не восстанавливается из памяти")
    controller.window?.orderOut(nil)
}

func testSessionCleanup() throws {
    let fm = FileManager.default
    let control = Paths.support.appendingPathComponent("session-cleanup-\(UUID().uuidString)")
    try fm.createDirectory(at: control, withIntermediateDirectories: true)
    defer { try? fm.removeItem(at: control) }

    func writeKnownFiles(_ directory: URL) throws {
        for (name, value) in [("capture.wav", "wav"), ("transcript.txt", "text"),
                              ("out.txt", "out"), ("result.json", "{}")] {
            let url = directory.appendingPathComponent(name)
            try Data(value.utf8).write(to: url)
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
    func createOwned(_ id: UUID = UUID()) -> (directory: URL, lease: FileLease)? {
        guard let owned = Paths.createSessionDirectory(id) else { return nil }
        return (owned.directory, owned.lease)
    }
    func abandonedSession() throws -> URL {
        guard let owned = createOwned() else { fatalError("Не создана тестовая сессия") }
        owned.lease.release()
        try writeKnownFiles(owned.directory)
        return owned.directory
    }
    func waitProcess(_ process: Process, _ message: String) {
        let deadline = Date().addingTimeInterval(4)
        while process.isRunning, Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        if process.isRunning { process.terminate() }
        expect(!process.isRunning, message)
    }
    func spawnHelper(_ extra: [String: String]) throws -> Process {
        let process = Process()
        process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
        var environment = ProcessInfo.processInfo.environment
        environment.merge(extra) { _, new in new }
        process.environment = environment
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        return process
    }
    func withLockHolder(_ lock: URL, marker: URL, stop: URL, _ body: () throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-fc", """
          zmodload zsh/system || exit 1
          zsystem flock -t 2 -i 0.05 "$1" 2>/dev/null || exit 1
          : > "$2"
          while [ ! -e "$3" ]; do sleep 0.02; done
          """, "zsh", lock.path, marker.path, stop.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        let deadline = Date().addingTimeInterval(4)
        while !fm.fileExists(atPath: marker.path), Date() < deadline { Thread.sleep(forTimeInterval: 0.01) }
        expect(fm.fileExists(atPath: marker.path), "Внешний владелец удерживает \(lock.lastPathComponent)")
        try body()
        try Data().write(to: stop)
        waitProcess(process, "Внешний владелец \(lock.lastPathComponent) завершён")
    }

    let abandoned = try abandonedSession()
    _ = Paths.cleanupAbandonedSessions()
    expect(!fm.fileExists(atPath: abandoned.path),
           "Подтверждённая брошенная GUI-сессия удаляется при очистке")

    if let interrupted = createOwned() {
        interrupted.lease.release()
        try writeKnownFiles(interrupted.directory)
        try Data("PRIVATE_STATUS_PHRASE".utf8).write(
            to: interrupted.directory.appendingPathComponent("status.tmp"))
        _ = Paths.cleanupAbandonedSessions()
        expect(!fm.fileExists(atPath: interrupted.directory.path),
               "Оборванная временная копия GUI-статуса удаляется вместе с сессией")
    }

    for lockName in ["owner.lock", "handler.lock", "writer.lock"] {
        guard let owned = createOwned() else { fatalError("Не создана активная сессия") }
        try writeKnownFiles(owned.directory)
        owned.lease.release()
        let marker = control.appendingPathComponent("lock-\(lockName).ready")
        let stop = control.appendingPathComponent("lock-\(lockName).stop")
        try withLockHolder(owned.directory.appendingPathComponent(lockName), marker: marker, stop: stop) {
            _ = Paths.cleanupAbandonedSessions()
            expect(fm.fileExists(atPath: owned.directory.appendingPathComponent("capture.wav").path)
                   && fm.fileExists(atPath: owned.directory.appendingPathComponent("result.json").path),
                   "Активный \(lockName) сохраняет каталог сессии при очистке")
        }
        _ = Paths.cleanupAbandonedSessions()
        expect(!fm.fileExists(atPath: owned.directory.path),
               "После освобождения \(lockName) остатки сессии удаляются")
    }

    let userDirectory = control.appendingPathComponent("user-target", isDirectory: true)
    try fm.createDirectory(at: userDirectory, withIntermediateDirectories: true)
    let userFile = userDirectory.appendingPathComponent("user.txt")
    try Data("user data".utf8).write(to: userFile)
    let linkSession = Paths.sessions.appendingPathComponent(UUID().uuidString.lowercased(), isDirectory: true)
    try fm.createSymbolicLink(at: linkSession, withDestinationURL: userDirectory)
    defer { try? fm.removeItem(at: linkSession) }
    _ = Paths.cleanupAbandonedSessions()
    expect(fm.fileExists(atPath: userFile.path)
           && (try? fm.destinationOfSymbolicLink(atPath: linkSession.path)) != nil,
           "Ссылка под именем сессии и её пользовательская цель сохраняются")

    guard let linked = createOwned() else { fatalError("Не создана сессия со ссылкой") }
    linked.lease.release()
    try Data("wav".utf8).write(to: linked.directory.appendingPathComponent("result.json"))
    let linkedTarget = control.appendingPathComponent("linked-target.txt")
    try Data("target".utf8).write(to: linkedTarget)
    let innerLink = linked.directory.appendingPathComponent("capture.wav")
    try fm.createSymbolicLink(at: innerLink, withDestinationURL: linkedTarget)
    defer { try? fm.removeItem(at: linked.directory) }
    _ = Paths.cleanupAbandonedSessions()
    expect(fm.fileExists(atPath: linked.directory.path)
           && fm.fileExists(atPath: linked.directory.appendingPathComponent("result.json").path)
           && (try? fm.destinationOfSymbolicLink(atPath: innerLink.path)) != nil
           && fm.fileExists(atPath: linkedTarget.path),
           "Ссылка внутри сессии сохраняет каталог, известные файлы и цель; частичного удаления нет")

    guard let unknown = createOwned() else { fatalError("Не создана сессия с неизвестным файлом") }
    unknown.lease.release()
    try Data("known".utf8).write(to: unknown.directory.appendingPathComponent("result.json"))
    let unknownFile = unknown.directory.appendingPathComponent("user-notes.txt")
    try Data("keep me".utf8).write(to: unknownFile)
    defer { try? fm.removeItem(at: unknown.directory) }
    _ = Paths.cleanupAbandonedSessions()
    expect(fm.fileExists(atPath: unknownFile.path)
           && fm.fileExists(atPath: unknown.directory.appendingPathComponent("result.json").path),
           "Каталог сессии с неизвестным файлом пропускается целиком")

    let userRootFile = Paths.sessions.appendingPathComponent("user-notes-\(UUID().uuidString).txt")
    try Data("user".utf8).write(to: userRootFile)
    defer { try? fm.removeItem(at: userRootFile) }
    let oldCapture = Paths.state.appendingPathComponent("capture-\(UUID().uuidString).wav")
    let oldResult = Paths.state.appendingPathComponent("last_result.json")
    let oldOut = Paths.state.appendingPathComponent("out.txt")
    let oldRec = Paths.state.appendingPathComponent("rec.wav")
    let oldStatusTemp = Paths.state.appendingPathComponent("status.4242.tmp")
    let oldFiles = [oldCapture, oldResult, oldOut, oldRec, oldStatusTemp]
    var oldBackup: [URL: Data] = [:]
    for url in oldFiles {
        if let data = try? Data(contentsOf: url) { oldBackup[url] = data }
        try Data("old".utf8).write(to: url)
    }
    defer {
        for url in oldFiles {
            if let data = oldBackup[url] { try? data.write(to: url) }
            else { try? fm.removeItem(at: url) }
        }
    }
    _ = Paths.cleanupAbandonedSessions()
    expect(fm.fileExists(atPath: userRootFile.path) && fm.fileExists(atPath: oldCapture.path)
           && fm.fileExists(atPath: oldResult.path) && fm.fileExists(atPath: oldOut.path)
           && fm.fileExists(atPath: oldRec.path) && fm.fileExists(atPath: oldStatusTemp.path),
           "Пользовательские файлы и старые общие файлы state при очистке не трогаются")

    let concurrentDirectories = try (0..<6).map { _ in try abandonedSession() }
    let cleaners = try (0..<4).map { _ in
        try spawnHelper(["RUNVOICE_SESSION_CLEANUP_ONCE": "1"])
    }
    for cleaner in cleaners {
        waitProcess(cleaner, "Параллельная очистка завершена")
        expect(cleaner.terminationStatus == 0, "Параллельная очистка вышла успешно")
    }
    expect(concurrentDirectories.allSatisfy { !fm.fileExists(atPath: $0.path) },
           "Параллельные запуски очистки удаляют подтверждённые остатки без ошибок")

    let stop = control.appendingPathComponent("cleanup-loop.stop")
    let loopCleaners = try (0..<2).map { _ in
        try spawnHelper(["RUNVOICE_SESSION_CLEANUP_LOOP": stop.path])
    }
    let activeSessions = try (0..<12).map { _ -> (directory: URL, lease: FileLease) in
        guard let owned = createOwned() else { fatalError("Не создана конкурентная сессия") }
        try Data("wav".utf8).write(to: owned.directory.appendingPathComponent("capture.wav"))
        return owned
    }
    Thread.sleep(forTimeInterval: 0.08)
    expect(activeSessions.allSatisfy { fm.fileExists(atPath: $0.directory.path) },
           "Очистка не удаляет сессии, которые параллельно создаются и удерживаются")
    try Data().write(to: stop)
    for cleaner in loopCleaners { waitProcess(cleaner, "Цикл очистки завершён") }
    for session in activeSessions {
        session.lease.release()
        _ = Paths.removeSessionDirectory(session.directory)
    }
    expect(activeSessions.allSatisfy { !fm.fileExists(atPath: $0.directory.path) },
           "После освобождения конкурентные сессии очищаются штатно")

    // Владение обработчиком передаётся дочернему процессу через stdin до
    // выполнения скрипта: барьер в самом скрипте не открывает окно уборке.
    let barrierMarker = control.appendingPathComponent("handoff-before-script")
    let barrierRelease = control.appendingPathComponent("handoff-release")
    let fakeScript = control.appendingPathComponent("fake-handler.sh")
    try """
    #!/bin/bash
    : > "$RV_BARRIER_MARKER"
    while [ ! -e "$RV_BARRIER_RELEASE" ]; do sleep 0.02; done
    exit 0
    """.write(to: fakeScript, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeScript.path)
    setenv("RV_BARRIER_MARKER", barrierMarker.path, 1)
    setenv("RV_BARRIER_RELEASE", barrierRelease.path, 1)
    defer {
        unsetenv("RV_BARRIER_MARKER")
        unsetenv("RV_BARRIER_RELEASE")
    }
    guard let handed = createOwned() else { fatalError("Не создана сессия передачи владения") }
    let handoffAudio = handed.directory.appendingPathComponent("capture.wav")
    try Data().write(to: handoffAudio)
    var handoffFinished = false
    let handoffRunner = DictationRunner(script: fakeScript)
    try handoffRunner.finish(audio: handoffAudio, transcript: "fixture", session: handed.directory,
                             settings: Settings(), ai: .disabled) { _ in handoffFinished = true }
    handed.lease.release()
    let barrierDeadline = Date().addingTimeInterval(4)
    while !fm.fileExists(atPath: barrierMarker.path), Date() < barrierDeadline { spin(0.02) }
    expect(fm.fileExists(atPath: barrierMarker.path), "Тестовый обработчик дошёл до барьера")
    let handoffCleaner = try spawnHelper(["RUNVOICE_SESSION_CLEANUP_ONCE": "1"])
    waitProcess(handoffCleaner, "Уборка при барьере обработчика завершена")
    expect(fm.fileExists(atPath: handed.directory.path),
           "Обработчик на барьере удерживает владение сессией до выполнения скрипта")
    try Data().write(to: barrierRelease)
    let finishDeadline = Date().addingTimeInterval(4)
    while !handoffFinished, Date() < finishDeadline { spin(0.02) }
    expect(handoffFinished, "Тестовый обработчик завершился после барьера")
    _ = Paths.cleanupAbandonedSessions()
    expect(!fm.fileExists(atPath: handed.directory.path),
           "После завершения обработчика каталог сессии удаляется")

    // Дочерний ASR-стаб живёт после SIGKILL Bash и держит writer.lock:
    // уборка ждёт фактического окончания писателя. Запуск идёт через
    // DictationRunner, который заранее передаёт handler.lock в stdin.
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    guard let writerSession = createOwned() else { fatalError("Не создана сессия дочернего писателя") }
    let writerWav = writerSession.directory.appendingPathComponent("capture.wav")
    try Data().write(to: writerWav)
    let childMarker = control.appendingPathComponent("child-started")
    let childRelease = control.appendingPathComponent("child-release")
    let childHandlerPID = control.appendingPathComponent("child-handler-pid")
    guard let bundledCLI = WhisperModelStore.bundledCLI else {
        fatalError("Не определён путь встроенного whisper-cli")
    }
    let fakeCLI = bundledCLI
    let whisperResources = bundledCLI.deletingLastPathComponent().deletingLastPathComponent()
    let hadWhisperResources = fm.fileExists(atPath: whisperResources.path)
    try fm.createDirectory(at: bundledCLI.deletingLastPathComponent(), withIntermediateDirectories: true)
    try """
    #!/bin/sh
    out=""
    while [ $# -gt 0 ]; do
      if [ "$1" = "-of" ]; then shift; out="$1"; fi
      shift
    done
    printf '%s' "$PPID" > "$RV_CHILD_HANDLER_PID"
    : > "$RV_CHILD_MARKER"
    while [ ! -e "$RV_CHILD_RELEASE" ]; do sleep 0.05; done
    printf '%s' "CHILD_RESULT" > "${out}.txt"
    """.write(to: fakeCLI, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fakeCLI.path)
    defer {
        try? fm.removeItem(at: fakeCLI)
        if !hadWhisperResources { try? fm.removeItem(at: whisperResources) }
    }
    let modelFile = control.appendingPathComponent("ggml-fixture.bin")
    try (Data("lmgg".utf8) + Data(count: 1_000_001)).write(to: modelFile)
    var writerSettings = Settings()
    writerSettings.whisperModelPath = modelFile.path
    setenv("WHISPER_SERVER_PORT", "1", 1)
    setenv("RV_CHILD_MARKER", childMarker.path, 1)
    setenv("RV_CHILD_RELEASE", childRelease.path, 1)
    setenv("RV_CHILD_HANDLER_PID", childHandlerPID.path, 1)
    defer {
        for name in ["WHISPER_SERVER_PORT", "RV_CHILD_MARKER", "RV_CHILD_RELEASE",
                     "RV_CHILD_HANDLER_PID"] { unsetenv(name) }
    }
    var handlerFinished = false
    let handlerRunner = DictationRunner(script: repo.appendingPathComponent("bin/dictate.sh"))
    try handlerRunner.finish(audio: writerWav, transcript: nil, session: writerSession.directory,
                             settings: writerSettings, ai: .disabled) { _ in handlerFinished = true }
    let childDeadline = Date().addingTimeInterval(5)
    while !fm.fileExists(atPath: childMarker.path), Date() < childDeadline { spin(0.02) }
    expect(fm.fileExists(atPath: childMarker.path), "Дочерний ASR-стаб запущен обработчиком")
    let handlerPID = Int32(((try? String(contentsOf: childHandlerPID, encoding: .utf8)) ?? "")
        .trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
    expect(handlerPID > 0, "Получен PID процесса, удерживающего handler.lock")
    let handlerLock = writerSession.directory.appendingPathComponent("handler.lock")
    expect(FileLease(url: handlerLock, timeout: 0) == nil,
           "handler.lock удерживается запущенным Bash-обработчиком")
    writerSession.lease.release()
    kill(handlerPID, SIGKILL)
    var handlerReleased = false
    let handlerDeadline = Date().addingTimeInterval(5)
    while Date() < handlerDeadline {
        if let lease = FileLease(url: handlerLock, timeout: 0) {
            lease.release()
            handlerReleased = true
            break
        }
        spin(0.02)
    }
    expect(handlerReleased, "Процесс-обработчик завершён и handler.lock освобождён")
    _ = Paths.cleanupAbandonedSessions()
    expect(fm.fileExists(atPath: writerSession.directory.path)
           && fm.fileExists(atPath: writerWav.path),
           "Уборка не удаляет сессию, пока дочерний писатель удерживает writer.lock")
    try Data().write(to: childRelease)
    var childCleaned = false
    let cleanupDeadline = Date().addingTimeInterval(5)
    while Date() < cleanupDeadline {
        if fm.fileExists(atPath: writerSession.directory.appendingPathComponent("out.txt").path) {
            _ = Paths.cleanupAbandonedSessions()
            if !fm.fileExists(atPath: writerSession.directory.path) { childCleaned = true; break }
        }
        spin(0.02)
    }
    expect(childCleaned && handlerFinished, "После выхода дочернего писателя остатки сессии удаляются")

    // Оконный FluidAudio получает путь WAV только под writer.lock: пока
    // управляемый стаб не откроет файл, уборка сохраняет сессию.
    let fluidMarker = control.appendingPathComponent("fluid-lock")
    let fluidRelease = control.appendingPathComponent("fluid-release")
    let fluidOwnerGone = control.appendingPathComponent("fluid-owner-gone")
    let fluidWorker = control.appendingPathComponent("fluid-worker.py")
    try """
    #!/usr/bin/env python3
    import fcntl, json, pathlib, sys, time
    control = pathlib.Path(sys.argv[2])
    def emit(value):
        print("RUNVOICE_ASR " + json.dumps(value), flush=True)
    emit({"event": "ready"})
    for line in sys.stdin:
        command = json.loads(line)
        if command.get("action") == "start":
            continue
        if command.get("action") == "transcribe":
            lock_path = command.get("lock")
            if not lock_path:
                emit({"event": "error", "id": command.get("id"), "message": "no lock"})
                continue
            (control / "fluid-lock").write_text("received-before-lock")
            while not (control / "fluid-release").exists():
                time.sleep(0.05)
            lock = open(lock_path, "r+b")
            fcntl.lockf(lock, fcntl.LOCK_EX)
            while not (control / "fluid-owner-gone").exists():
                time.sleep(0.05)
            if pathlib.Path(command["path"]).exists():
                emit({"event": "final", "id": command.get("id"), "text": "FLUID_RESULT"})
            else:
                emit({"event": "error", "id": command.get("id"), "message": "missing wav"})
            fcntl.lockf(lock, fcntl.LOCK_UN)
            lock.close()
        elif command.get("action") == "cancel":
            continue
    """.write(to: fluidWorker, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fluidWorker.path)
    guard let fluidOwned = createOwned() else { fatalError("Не создана FluidAudio-сессия") }
    let fluidWav = fluidOwned.directory.appendingPathComponent("capture.wav")
    try Data("RIFF".utf8).write(to: fluidWav)
    let fluidClient = FluidSpeechClient(makeWorker: { _ in
        ASRProcess(executable: fluidWorker, directory: control)
    }, isInstalled: { _ in true })
    fluidClient.start(model: .parakeet, language: "ru")
    var fluidFinished = false
    var fluidResult: String?
    fluidClient.finish(audio: fluidWav) { fluidResult = $0; fluidFinished = true }
    let fluidDeadline = Date().addingTimeInterval(5)
    while !fm.fileExists(atPath: fluidMarker.path), Date() < fluidDeadline { spin(0.02) }
    expect(fm.fileExists(atPath: fluidMarker.path), "FluidAudio-стаб получил команду и ждёт до захвата writer.lock")
    let writerLockURL = fluidOwned.directory.appendingPathComponent("writer.lock")
    if let freeLease = FileLease(url: writerLockURL, timeout: 0) {
        freeLease.release()
        expect(true, "Барьер FluidAudio находится до захвата writer.lock")
    } else {
        expect(false, "Барьер FluidAudio находится до захвата writer.lock")
    }
    fluidOwned.lease.release()
    _ = Paths.cleanupAbandonedSessions()
    expect(fm.fileExists(atPath: fluidWav.path) && fm.fileExists(atPath: fluidOwned.directory.path),
           "Защита действует до захвата writer.lock: WAV сохраняется после завершения владельца")
    try Data().write(to: fluidOwnerGone)
    try Data().write(to: fluidRelease)
    let fluidFinishDeadline = Date().addingTimeInterval(5)
    while !fluidFinished, Date() < fluidFinishDeadline { spin(0.02) }
    expect(fluidFinished && fluidResult == "FLUID_RESULT", "FluidAudio-стаб завершил распознавание под writer.lock")
    fluidClient.unload()
    var fluidCleaned = false
    let fluidCleanupDeadline = Date().addingTimeInterval(5)
    while Date() < fluidCleanupDeadline {
        _ = Paths.cleanupAbandonedSessions()
        if !fm.fileExists(atPath: fluidOwned.directory.path) { fluidCleaned = true; break }
        spin(0.05)
    }
    expect(fluidCleaned, "После завершения FluidAudio-стаба остатки сессии удаляются")

    // C3: стартовый сброс идёт через StatusFile API под тем же lock и не
    // затирает статус другой активной GUI-сессии.
    let launchStatusURL = control.appendingPathComponent("launch-status")
    guard let activeLaunch = createOwned(),
          let launchID = UUID(uuidString: activeLaunch.directory.lastPathComponent) else {
        fatalError("Не создана сессия для стартового сброса статуса")
    }
    let activeStatus = DictationStatusFile.encode("recording", sessionID: launchID, message: "")
    activeLaunch.lease.release()
    let launchMarker = control.appendingPathComponent("launch-owner.ready")
    let launchStop = control.appendingPathComponent("launch-owner.stop")
    try withLockHolder(activeLaunch.directory.appendingPathComponent("owner.lock"),
                       marker: launchMarker, stop: launchStop) {
        expect(DictationStatusFile.write(activeStatus, to: launchStatusURL)
               && !DictationStatusFile.resetAtLaunch(at: launchStatusURL)
               && (try? String(contentsOf: launchStatusURL, encoding: .utf8)) == activeStatus,
               "Стартовый сброс не затирает статус активной GUI-сессии")
        let activeDone = DictationStatusFile.encode("done", sessionID: launchID, message: "PRIVATE_FALLBACK")
        expect(DictationStatusFile.write(activeDone, to: launchStatusURL)
               && DictationStatusFile.readStatus(at: launchStatusURL, currentSessionID: nil,
                                                 lastState: nil, lastSessionID: nil) == nil
               && (try? String(contentsOf: launchStatusURL, encoding: .utf8)) == activeDone,
               "Первый tick второго экземпляра не меняет fallback-статус живого владельца")
    }
    let orphanRead = DictationStatusFile.readStatus(at: launchStatusURL, currentSessionID: nil,
                                                     lastState: nil, lastSessionID: nil)
    expect(orphanRead == nil
           && (try? String(contentsOf: launchStatusURL, encoding: .utf8)) == "done",
           "После завершения владельца поздний orphan-текст очищается")
    expect(DictationStatusFile.resetAtLaunch(at: launchStatusURL)
           && (try? String(contentsOf: launchStatusURL, encoding: .utf8)) == "idle",
           "Стартовый сброс использует StatusFile API под общей блокировкой")
    guard let currentResultSession = createOwned(),
          let currentResultID = UUID(uuidString: currentResultSession.directory.lastPathComponent) else {
        fatalError("Не создана текущая сессия для проверки orphan-очистки")
    }
    let currentResultURL = Paths.resultFile(in: currentResultSession.directory)
    let currentResultData = Data("{\"raw\":\"RAW\",\"fixed\":\"CURRENT\",\"model\":\"m\",\"timestamp\":1,\"readyAtMilliseconds\":1000}".utf8)
    try currentResultData.write(to: currentResultURL)
    let lateOrphan = DictationStatusFile.encode("done", sessionID: launchID, message: "LATE_ORPHAN")
    expect(DictationStatusFile.write(lateOrphan, to: launchStatusURL)
           && DictationStatusFile.readStatus(at: launchStatusURL, currentSessionID: currentResultID,
                                             lastState: nil, lastSessionID: nil) == nil
           && (try? String(contentsOf: launchStatusURL, encoding: .utf8)) == "done"
           && (try? Data(contentsOf: currentResultURL)) == currentResultData,
           "Очистка позднего orphan-текста не перезаписывает текущий результат")
    currentResultSession.lease.release()
    _ = Paths.removeSessionDirectory(currentResultSession.directory)
    _ = Paths.removeSessionDirectory(activeLaunch.directory)

    // C6: эксклюзивный worker lease удерживается на всём обходе и удалении;
    // запуск ASR-обработчика на барьере не блокирует вызывающий UI и ждёт.
    let abandonedForWorker = try abandonedSession()
    guard let activeForWorker = createOwned() else { fatalError("Не создана активная сессия для барьера уборки") }
    activeForWorker.lease.release()
    let workerStartMarker = control.appendingPathComponent("barrier-worker-started")
    let barrierWorker = control.appendingPathComponent("barrier-worker.py")
    try """
    #!/usr/bin/env python3
    import json, pathlib, sys
    control = pathlib.Path(sys.argv[2])
    (control / "barrier-worker-started").write_text("1")
    print("RUNVOICE_ASR " + json.dumps({"event": "ready"}), flush=True)
    for line in sys.stdin:
        pass
    """.write(to: barrierWorker, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: barrierWorker.path)
    let activeMarker = control.appendingPathComponent("active-owner.ready")
    let activeStop = control.appendingPathComponent("active-owner.stop")
    try withLockHolder(activeForWorker.directory.appendingPathComponent("owner.lock"),
                       marker: activeMarker, stop: activeStop) {
        let admitted = DispatchSemaphore(value: 0)
        let releaseCleanup = DispatchSemaphore(value: 0)
        Paths.testCleanupAfterAdmission = {
            admitted.signal()
            releaseCleanup.wait()
        }
        var cleanupRemoved = -1
        let cleanupGroup = DispatchGroup()
        cleanupGroup.enter()
        DispatchQueue.global().async {
            cleanupRemoved = Paths.cleanupAbandonedSessions()
            cleanupGroup.leave()
        }
        admitted.wait()
        let asrWorker = ASRProcess(executable: barrierWorker, directory: control)
        let startTime = Date()
        try asrWorker.start(mode: "serve", model: .nemotron)
        expect(Date().timeIntervalSince(startTime) < 0.5,
               "Запуск ASR-обработчика не блокирует UI, пока уборка держит эксклюзивный lease")
        spin(0.2)
        expect(!fm.fileExists(atPath: workerStartMarker.path),
               "ASR-обработчик ждёт освобождения эксклюзивного lease уборки")
        releaseCleanup.signal()
        cleanupGroup.wait()
        expect(cleanupRemoved >= 1 && !fm.fileExists(atPath: abandonedForWorker.path),
               "Уборка под эксклюзивным lease штатно удаляет брошенную сессию")
        expect(fm.fileExists(atPath: activeForWorker.directory.path),
               "Активная сессия с owner.lock сохраняется во время уборки")
        let workerDeadline = Date().addingTimeInterval(4)
        while !fm.fileExists(atPath: workerStartMarker.path), Date() < workerDeadline { spin(0.02) }
        expect(fm.fileExists(atPath: workerStartMarker.path),
               "После завершения уборки ASR-обработчик получает lease и запускается")
        asrWorker.stop()
        Paths.testCleanupAfterAdmission = nil
    }
    _ = Paths.removeSessionDirectory(activeForWorker.directory)
}

// Вложенный RunLoop должен обслуживать IPC, поэтому стартуем из timer,
// а не удерживаем выполняющийся блок serial main queue.
let startTimer = Timer.scheduledTimer(withTimeInterval: 0.3, repeats: false) { _ in
    do {
        try testPauseHUD()
        if CommandLine.arguments.contains("--hud-only") {
            print("OK: \(checks) проверок HUD без тестов настроек и распознавания")
        } else if CommandLine.arguments.contains("--settings-storage-only") {
            application.setActivationPolicy(.regular)
            NSRunningApplication.current.activate(options: [.activateAllWindows])
            switch ProcessInfo.processInfo.environment["RUNVOICE_SNAPSHOT_APPEARANCE"] {
            case "light": application.appearance = NSAppearance(named: .aqua)
            case "dark": application.appearance = NSAppearance(named: .darkAqua)
            default: break
            }
            try testSettingsStorage()
            try testUnchangedProviderKey()
            try testProviderKeyWindows()
            try testMigrationFailureWindow()
            try testHistoryStorage()
            try testSessionCleanup()
            print("OK: \(checks) проверок, включая ошибки хранения настроек и очистку сессий")
        } else {
            try testSettingsStorage()
            try testUnchangedProviderKey()
            try testProviderKeyWindows()
            try testMigrationFailureWindow()
            try testHistoryStorage()
            try testSessionCleanup()
            try runChecks()
            print("OK: \(checks) проверок последовательного выбора моделей, загрузки и сохранения")
        }
        application.terminate(nil)
    } catch {
        FileHandle.standardError.write(Data("Recognition tests: \(error)\n".utf8))
        exit(1)
    }
}
application.run()
