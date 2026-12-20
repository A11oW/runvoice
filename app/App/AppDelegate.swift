import AppKit
import AVFoundation
import ApplicationServices
import Carbon.HIToolbox
import CoreGraphics

// MARK: - Приложение

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private var updateItem: NSMenuItem?
    private var updateBadge: UpdateBadgeView?
    private var updateObserver: NSObjectProtocol?
    private var hud: HUDController!
    private var timer: Timer?
    private let hotkeys = HotkeyMonitor()
    private let runner = DictationRunner()
    private let dictationPasteboard = DictationPasteboard()
    private lazy var dictation = DictationSession(runner: runner)
    private var wakeObserver: NSObjectProtocol?
    private var settingsWindow: SettingsWindow?
    private var transcribeWindow: AudioTranscribeWindow?
    private var lastTrust: Bool?
    private var toggleItem: NSMenuItem?
    private var improveItem: NSMenuItem?
    private lazy var statusHint = StatusHintController()
    private var startupHintPending = true

    private var lastStateKey = ""
    private var lastState: DictationState?
    private var lastStatusSessionID: UUID?
    private var liveTranscript = ""
    private var liveStartedAt = Date()
    private var closeAt: Date?
    private var isImproving = false
    private var improveToken: UUID?
    private var pendingHistoryWrites = 0

    private var isFinishingDictation: Bool {
        if pendingHistoryWrites > 0 { return true }
        guard let status = DictationStatusFile.readStatus(
            at: Paths.guiStatus, currentSessionID: dictation.statusSessionID,
            lastState: lastState, lastSessionID: lastStatusSessionID),
              case .done = status.state, status.isDeliverable(to: dictation.statusSessionID) else { return false }
        return status.state != lastState
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        // Снимки не включают микрофон/хоткеи и не сбрасывают статус живой диктовки.
        if startSnapshotMode() { return }
        if MicrophoneDiagnostics.startIfRequested() { return }
        let cleanedSessions = Paths.cleanupAbandonedSessions()
        if cleanedSessions > 0 { Log.write("sessions cleanup removed=\(cleanedSessions)") }
        Log.write("launch screens=\(NSScreen.screens.count)")
        let saved = SettingsStore.load()
        WhisperModelStore.cleanupPartialDownloads()
        HistoryStore.shared.load()
        HistoryStore.shared.prune()
        Log.write("settings fix=\(saved.promptFix.count) improve=\(saved.promptImprove.count) improveEnabled=\(saved.improveEnabled) providers=\(saved.providers.count)")
        Log.write("accessibility=\(AXIsProcessTrusted())")
        Log.write("deps " + Dependency.allCases.map { "\($0.title)=\($0.isOK() ? "ok" : "missing")" }.joined(separator: ", "))
        setupStatusItem()
        hud = HUDController()
        hud.setPreviewOptions(saved.recognitionPreview)
        hud.onStop = { [weak self] in
            self?.cancelDictationFromHUD()
        }
        hud.onTogglePause = { [weak self] in
            guard let self, let sessionID = self.dictation.recordingSessionID,
                  self.dictation.togglePause(expectedSessionID: sessionID) else { return }
            self.closeAt = nil
        }
        dictation.onTranscript = { [weak self] text in
            guard let self, self.dictation.recordingSessionID != nil,
                  var content = (self.dictation.pausedSessionID != nil
                                 ? DictationState.paused : DictationState.recording).hud,
                  let text = LivePreviewText.clean(text) else { return }
            if self.liveTranscript.isEmpty {
                Log.write("performance: first_preview_ms=\(Int(Date().timeIntervalSince(self.liveStartedAt) * 1000))")
            }
            self.liveTranscript = text
            self.closeAt = nil
            content.transcript = text
            self.hud.present(content)
        }
        hotkeys.onAction = { [weak self] mouseLocation in
            self?.run(mouseLocation: mouseLocation)
        }
        hotkeys.onImprove = { [weak self] mouseLocation in
            self?.performImproveSelection(mouseLocation: mouseLocation)
        }
        hotkeys.recordingSessionIDProvider = { [weak self] in self?.dictation.recordingSessionID }
        hotkeys.pausedSessionIDProvider = { [weak self] in self?.dictation.pausedSessionID }
        hotkeys.onTogglePauseRecording = { [weak self] sessionID in
            guard let self, self.dictation.togglePause(expectedSessionID: sessionID) else { return }
            self.closeAt = nil
        }
        hotkeys.onFinishRecording = { [weak self] sessionID in
            guard let self, self.dictation.finishRecording(expectedSessionID: sessionID) else { return }
            self.closeAt = nil
        }
        hotkeys.onCancelRecording = { [weak self] sessionID in
            guard let self, self.dictation.cancelRecording(expectedSessionID: sessionID) else { return }
            self.closeAt = nil
        }
        hotkeys.start(settings: saved)
        updateHotkeyTitles(saved)
        dictation.onSpectrum = { [weak self] levels in
            self?.hud.setSpectrum(levels)
        }
        dictation.onResultReady = { [weak self] in
            self?.deliverReadyResult()
        }
        requestPermissions()

        if !AXIsProcessTrusted() {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.promptForAccessibility()
            }
        }

        // сбросить возможный «зависший» статус от прошлого запуска, не трогая
        // статус другой активной GUI-сессии; сброс идёт под общей блокировкой
        DictationStatusFile.resetAtLaunch(at: Paths.guiStatus)

        let t = Timer(timeInterval: 0.06, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t

        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
            guard let self, self.startupHintPending else { return }
            self.showStartupHint(shortcut: SettingsStore.load().hotkeyToggle.display)
        }

        if CommandLine.arguments.contains("--settings") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { [weak self] in
                self?.openSettings()
            }
        }

        if let index = CommandLine.arguments.firstIndex(of: "--transcribe-file"),
           index + 1 < CommandLine.arguments.count {
            let path = CommandLine.arguments[index + 1]
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in
                self?.showTranscribe()
                self?.transcribeWindow?.transcribe(url: URL(fileURLWithPath: path))
            }
        }

        LocalAPIService.shared.configure(saved)
        dictation.prewarm()
        UpdateCoordinator.shared.isBusy = { [weak self] in
            guard let self else { return true }
            return self.dictation.isBusy || self.isImproving || MicTester.isBusy
                || self.settingsWindow?.hasActiveOperations == true || LocalAPIService.shared.hasPendingWork
        }
        updateObserver = NotificationCenter.default.addObserver(forName: UpdateCoordinator.didChange, object: nil, queue: .main) { [weak self] _ in self?.refreshUpdateIndicator() }
        UpdateCoordinator.shared.start(backend: SparkleUpdateBackend())
        refreshUpdateIndicator()
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main) { [weak self] _ in
                UpdateCoordinator.shared.tick()
                self?.dictation.wake()
                LocalAPIService.shared.stop()
                LocalAPIService.shared.configure(SettingsStore.load())
            }
    }

    private func startSnapshotMode() -> Bool {
        let arguments = CommandLine.arguments
        guard arguments.contains("--snapshot-states") || arguments.contains("--snapshot")
                || arguments.contains("--snapshot-hud") || arguments.contains("--snapshot-hint")
                || arguments.contains("--snapshot-transcribe")
                || arguments.contains("--snapshot-transcribe-summary") else { return false }
        switch ProcessInfo.processInfo.environment["RUNVOICE_SNAPSHOT_APPEARANCE"] {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        // Снимок показывает активные контролы. Обычная политика активации и явная
        // активация приложения делают окно ключевым предсказуемо; на вид окон это
        // не влияет, процесс завершается сразу после съёмки.
        NSApp.setActivationPolicy(.regular)
        NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        setupStatusItem()
        hud = HUDController()
        let countIndex = arguments.firstIndex(of: "--snapshot-preview-lines")
        let count = countIndex.flatMap { $0 + 1 < arguments.count ? Int(arguments[$0 + 1]) : nil }
            ?? RecognitionPreview.defaultLineCount
        hud.setPreviewOptions(RecognitionPreview(enabled: !arguments.contains("--snapshot-preview-off"), lineCount: count))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { [weak self] in
            guard let self else { return }
            if arguments.contains("--snapshot-update-indicators") {
                self.snapshotUpdateIndicators()
                NSApp.terminate(nil)
            } else if arguments.contains("--snapshot-hint") {
                self.showStartupHint(shortcut: SettingsStore.load().hotkeyToggle.display)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    self.statusHint.snapshot(to: "/tmp/runvoice-startup-hint.png")
                    NSApp.terminate(nil)
                }
            } else if arguments.contains("--snapshot-states") {
                self.snapshotStates()
            } else if arguments.contains("--snapshot") {
                self.openSettings()
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.8) { self.snapshotSettings() }
            } else if arguments.contains("--snapshot-transcribe") {
                self.showTranscribe()
                self.transcribeWindow?.showSample(
                    text: """
                    Сегодня мы разберём, как устроена локальная расшифровка аудио. \
                    Модель Whisper работает прямо на этом компьютере: запись не \
                    отправляется в облако. Выберите файл или перетащите его в окно, \
                    дождитесь результата и скопируйте готовый текст.
                    """,
                    fileName: "лекция-2026-11-12.m4a")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.whenKey(self.transcribeWindow?.window) {
                        self.snapshotWindow(self.transcribeWindow?.window,
                                            to: "/tmp/runvoice-transcribe.png")
                        NSApp.terminate(nil)
                    }
                }
            } else if arguments.contains("--snapshot-transcribe-summary") {
                self.showTranscribe()
                self.transcribeWindow?.showSummarySample(
                    transcript: """
                    Сегодня мы разберём, как устроена локальная расшифровка аудио. \
                    Модель Whisper работает прямо на этом компьютере: запись не \
                    отправляется в облако. Выберите файл или перетащите его в окно, \
                    дождитесь результата и скопируйте готовый текст.
                    """,
                    summary: """
                    • Расшифровка аудио выполняется локально моделью Whisper.
                    • Запись не отправляется в облако.
                    • Файл можно выбрать вручную или перетащить в окно.
                    • Готовый текст доступен для редактирования и копирования.
                    """,
                    fileName: "лекция-2026-11-12.m4a",
                    prompt: "Сделай саммари в 4 пунктах, деловой стиль.")
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                    self.whenKey(self.transcribeWindow?.window) {
                        self.snapshotWindow(self.transcribeWindow?.window,
                                            to: "/tmp/runvoice-transcribe-summary.png")
                        NSApp.terminate(nil)
                    }
                }
            } else {
                let content = HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                         hudIcon: "mic", accent: .neutral,
                                         autoHideAfter: nil, showLevel: true, showStop: true)
                self.hud.snapshot(to: "/tmp/runvoice-hud.png", content: content) {
                    NSApp.terminate(nil)
                }
            }
        }
        return true
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        openSettings()
        return true
    }

    private func setupStatusItem() {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        setIcon("waveform")

        let menu = NSMenu()
        menu.delegate = self
        let header = NSMenuItem(title: "Runvoice", action: nil, keyEquivalent: "")
        header.isEnabled = false
        menu.addItem(header)
        menu.addItem(.separator())
        toggleItem = add(menu, "Диктовка", #selector(toggleDictation))
        improveItem = add(menu, "Улучшить текст", #selector(improveSelection))
        add(menu, "Расшифровать аудио…", #selector(openTranscribe))
        menu.addItem(.separator())
        add(menu, "Настройки…", #selector(openSettings))
        updateItem = add(menu, "Проверить обновления…", #selector(checkUpdates))
        menu.addItem(.separator())
        add(menu, "Открыть лог", #selector(openLog))
        add(menu, "Открыть папку данных", #selector(openData))
        menu.addItem(.separator())
        add(menu, "Выход", #selector(quit))
        statusItem.menu = menu
    }

    @objc private func checkUpdates() { UpdateCoordinator.shared.check() }

    private func snapshotUpdateIndicators() {
        guard let button = statusItem.button else { return }
        for (theme, appearance) in [("light", NSAppearance.Name.aqua), ("dark", NSAppearance.Name.darkAqua)] {
            button.appearance = NSAppearance(named: appearance)
            for (state, symbol) in [("idle", "waveform"), ("recording", "mic"), ("paused", "pause.fill"), ("processing", "ellipsis")] {
                setIcon(symbol)
                updateBadge?.isHidden = false
                button.layoutSubtreeIfNeeded()
                guard let bitmap = button.bitmapImageRepForCachingDisplay(in: button.bounds) else { continue }
                button.cacheDisplay(in: button.bounds, to: bitmap)
                if let png = bitmap.representation(using: .png, properties: [:]) {
                    try? png.write(to: URL(fileURLWithPath: "/tmp/runvoice-update-\(theme)-\(state).png"))
                }
            }
        }
    }

    private func refreshUpdateIndicator() {
        guard let button = statusItem?.button else { return }
        let version = UpdateCoordinator.shared.availableVersion
        updateItem?.title = version.map { "Доступно обновление \($0)…" } ?? "Проверить обновления…"
        if updateBadge == nil {
            let badge = UpdateBadgeView(frame: .zero)
            badge.translatesAutoresizingMaskIntoConstraints = false
            button.addSubview(badge)
            NSLayoutConstraint.activate([
                badge.widthAnchor.constraint(equalToConstant: DesignTokens.StatusItem.badgeSize.width), badge.heightAnchor.constraint(equalToConstant: DesignTokens.StatusItem.badgeSize.height),
                badge.trailingAnchor.constraint(equalTo: button.trailingAnchor, constant: -DesignTokens.StatusItem.badgeInset),
                badge.topAnchor.constraint(equalTo: button.topAnchor, constant: DesignTokens.StatusItem.badgeInset)
            ])
            updateBadge = badge
        }
        updateBadge?.isHidden = version == nil
        button.setAccessibilityLabel(version.map { "Runvoice: доступна версия \($0)" } ?? "Runvoice")
    }

    func menuWillOpen(_ menu: NSMenu) { hideStartupHint(); refreshUpdateIndicator() }

    private func showStartupHint(shortcut: String) {
        startupHintPending = false
        guard let button = statusItem.button, let window = button.window, window.isVisible else { return }
        let anchor = window.convertToScreen(button.convert(button.bounds, to: nil))
        guard anchor.width > 0, anchor.height > 0,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(NSPoint(x: anchor.midX, y: anchor.midY)) }) else { return }
        statusHint.show(shortcut: shortcut, anchor: anchor, visibleFrame: screen.visibleFrame)
    }

    private func hideStartupHint() {
        startupHintPending = false
        statusHint.dismiss()
    }

    @discardableResult
    private func add(_ menu: NSMenu, _ title: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        menu.addItem(item)
        return item
    }

    @objc private func toggleDictation() { run() }
    @objc private func quit() { NSApp.terminate(nil) }

    @objc private func openSettings() { showSettings(tab: nil) }

    @objc private func openTranscribe() { showTranscribe() }

    private func showTranscribe() {
        if transcribeWindow == nil {
            let window = AudioTranscribeWindow(runner: runner)
            window.onOpenSettings = { [weak self] in
                self?.showSettings(tab: "ai")
            }
            transcribeWindow = window
        }
        transcribeWindow?.show()
    }

    private func showSettings(tab: String?) {
        if settingsWindow == nil {
            settingsWindow = SettingsWindow()
            settingsWindow?.canRemoveModel = { [weak self] in
                guard let self else { return false }
                return !self.dictation.isBusy && !self.isFinishingDictation && !self.isImproving
                    && self.transcribeWindow?.isTranscribingFile != true
                    && !LocalAPIService.shared.hasPendingWork
            }
            settingsWindow?.onModelRemoved = { [weak self] in
                self?.dictation.wake()
                LocalAPIService.shared.stop()
                LocalAPIService.shared.configure(SettingsStore.load())
            }
            settingsWindow?.onCaptureStateChanged = { [weak self] capturing in
                self?.hotkeys.setSuspended(capturing)
            }
            settingsWindow?.onAPISettingsSaved = {
                LocalAPIService.shared.configure(SettingsStore.load())
            }
            settingsWindow?.onSettingsSaved = { [weak self] in
                guard let self else { return }
                let settings = SettingsStore.load()
                self.hud.setPreviewOptions(settings.recognitionPreview)
                self.dictation.updatePreviewSettings(settings)
                if !settings.showsRecognitionPreview { self.liveTranscript = "" }
                self.reloadHotkeys()
                self.statusHint.update(shortcut: settings.hotkeyToggle.display)
                self.dictation.prewarm()
                self.transcribeWindow?.refreshSettings()
                LocalAPIService.shared.configure(settings)
            }
        }
        settingsWindow?.show()
        if let tab { settingsWindow?.selectTab(tab) }
    }

    private func snapshotStates() {
        func paused(_ text: String = "") -> HUDContent {
            var content = DictationState.paused.hud!
            content.transcript = text
            return content
        }
        let webStormURL = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.jetbrains.WebStorm")
        let application = HUDApplication(name: webStormURL == nil ? "TextEdit" : "WebStorm",
                                        bundleURL: webStormURL ?? URL(fileURLWithPath: "/System/Applications/TextEdit.app"))
        let states: [(name: String, content: HUDContent, timer: String?, level: CGFloat)] = [
            ("preparing", HUDContent(text: "Готовлю микрофон…", busy: true, icon: "mic",
                                     hudIcon: "mic", accent: .neutral, autoHideAfter: nil), nil, 0),
            ("recording", HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                     hudIcon: "mic", accent: .neutral,
                                     autoHideAfter: nil, showLevel: true,
                                     showStop: true), "00:12", 0.62),
            ("recording-hover", HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                           hudIcon: "mic", accent: .neutral,
                                           autoHideAfter: nil, showLevel: true,
                                           showStop: true), "00:12", 0.62),
            ("recording-loud", DictationState.recording.hud!, "00:12", 1),
            ("recording-transition", DictationState.recording.hud!, "00:12", 0.62),
            ("recording-resumed", DictationState.recording.hud!, "00:13", 0.62),
            ("recording-quiet", HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                     hudIcon: "mic", accent: .neutral,
                                     autoHideAfter: nil, showLevel: true,
                                     showStop: true), "00:12", 0.14),
            ("recording-silent", HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                     hudIcon: "mic", accent: .neutral,
                                     autoHideAfter: nil, showLevel: true,
                                     showStop: true), "00:12", 0),
            ("recording-live", HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                          hudIcon: "mic", accent: .neutral,
                                          autoHideAfter: nil, showLevel: true, showStop: true,
                                          transcript: "Используй Cypress вместо Playwright. Добавь проверку авторизации и запусти тесты в GitHub Actions."), "00:18", 0.62),
            ("recording-long", HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                                          hudIcon: "mic", accent: .neutral,
                                          autoHideAfter: nil, showLevel: true, showStop: true,
                                          transcript: "Это длинная проверка предварительного распознавания речи. "
                                            + "Сначала мы проверяем первое предложение и продолжаем говорить. "
                                            + "Добавляем тесты Cypress для формы авторизации и запускаем их в GitHub Actions. "
                                            + "Проверяем корректное переключение между русскими словами и английскими названиями. "
                                            + "Затем открываем настройки, выбираем число видимых строк и сохраняем результат. "
                                            + "Во время записи доступны таймер, уровень микрофона и кнопка остановки. "
                                            + "Предыдущий текст постепенно уходит за границы карточки. "
                                            + "На экране остаётся выбранное количество последних строк, подтверждённых соседними фрагментами записи."), "02:18", 0.62),
            ("paused", paused(), "00:12", 0),
            ("paused-live", paused("Используй Cypress вместо Playwright. Добавь проверку авторизации и запусти тесты в GitHub Actions."), "00:18", 0),
            ("transcribing", DictationState.transcribing.hud!, nil, 0),
            ("fixing", DictationState.fixing(message: "Этот текст не должен появиться в карточке").hud!, nil, 0),
            ("done", HUDContent.completed(text: "Раз два три раз два три", application: application), nil, 0),
            ("done-short", HUDContent.completed(text: "Готово", application: HUDApplication(name: "Safari",
                                        bundleURL: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Safari"))), nil, 0),
            ("done-long", HUDContent.completed(text: String(repeating: "слово ", count: 123),
                                        application: HUDApplication(name: "Visual Studio Code",
                                        bundleURL: NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.microsoft.VSCode"))), nil, 0),
            ("done-copied", HUDContent.completed(text: "Итоговый текст доступен в буфере", application: nil, pasted: false), nil, 0),
            ("done-without-ai", HUDContent.completedWithoutAI(pasted: true), nil, 0),
            ("done-without-ai-copied", HUDContent.completedWithoutAI(pasted: false), nil, 0),
            ("info", HUDContent(text: "Запись не идёт", busy: false, icon: "info.circle",
                                hudIcon: "info.circle.fill",
                                accent: .info, autoHideAfter: nil), nil, 0),
            ("error", HUDContent(text: "Речь не распознана (тишина?)", busy: false,
                                 icon: "exclamationmark.triangle",
                                 hudIcon: "exclamationmark.triangle.fill",
                                 accent: .warning, autoHideAfter: nil), nil, 0),
            ("improve", HUDContent(text: "Улучшаю текст…", busy: true, icon: "sparkles",
                                   hudIcon: "sparkles", accent: .neutral,
                                   autoHideAfter: nil, showSpinner: true), nil, 0),
            ("improve-copied", HUDContent(text: "Улучшено и скопировано", busy: false,
                                          icon: "info.circle",
                                          hudIcon: "info.circle.fill",
                                          accent: .info, autoHideAfter: nil), nil, 0),
        ]

        func capture(_ index: Int) {
            guard index < states.count else {
                NSApp.terminate(nil)
                return
            }
            let state = states[index]
            hud.snapshot(to: "/tmp/runvoice-state-\(state.name).png",
                         content: state.content,
                         timer: state.timer,
                         level: state.level,
                         hovering: state.name == "recording-hover",
                         morph: state.name == "recording-transition" ? 0.5 : nil) {
                capture(index + 1)
            }
        }

        capture(0)
    }

    private func whenKey(_ window: NSWindow?, attempts: Int = 200, _ body: @escaping () -> Void) {
        guard let window, !window.isKeyWindow, attempts > 0 else { body(); return }
        if !NSRunningApplication.current.isActive {
            NSRunningApplication.current.activate(options: [.activateAllWindows, .activateIgnoringOtherApps])
        }
        window.makeKeyAndOrderFront(nil)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
            self?.whenKey(window, attempts: attempts - 1, body)
        }
    }

    private func snapshotWindow(_ window: NSWindow?, to path: String) {
        _ = window?.makeFirstResponder(nil)
        guard let view = window?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        let image = NSImage(size: view.bounds.size)
        image.lockFocus()
        NSColor.windowBackgroundColor.setFill()
        view.bounds.fill()
        if let cg = rep.cgImage, let ctx = NSGraphicsContext.current?.cgContext {
            ctx.draw(cg, in: view.bounds)
        }
        image.unlockFocus()
        if let tiff = image.tiffRepresentation,
           let bitmap = NSBitmapImageRep(data: tiff),
           let png = bitmap.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }

    private func snapshotSettings() {
        func capture(to path: String, view target: NSView? = nil) {
            guard let view = target ?? settingsWindow?.window?.contentView,
                  let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
            view.cacheDisplay(in: view.bounds, to: rep)
            let image = NSImage(size: view.bounds.size)
            image.lockFocus()
            (settingsWindow?.window?.backgroundColor ?? .windowBackgroundColor).setFill()
            view.bounds.fill()
            if let cg = rep.cgImage, let ctx = NSGraphicsContext.current?.cgContext {
                ctx.draw(cg, in: view.bounds)
            }
            image.unlockFocus()
            if let tiff = image.tiffRepresentation,
               let bitmap = NSBitmapImageRep(data: tiff),
               let png = bitmap.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: path))
            }
        }

        let captures: [(String, String)] = [
            ("general", "/tmp/runvoice-settings.png"),
            ("general-memory", "/tmp/runvoice-settings-memory.png"),
            ("models", "/tmp/runvoice-settings-models.png"),
            ("dictionary", "/tmp/runvoice-settings-dictionary.png"),
            ("providers", "/tmp/runvoice-settings-providers.png"),
            ("ai", "/tmp/runvoice-settings-ai.png"),
            ("improve", "/tmp/runvoice-settings-improve.png"),
            ("summary", "/tmp/runvoice-settings-summary.png"),
            ("history", "/tmp/runvoice-settings-history.png"),
            ("history-detail", "/tmp/runvoice-settings-history-detail.png"),
            ("hotkeys", "/tmp/runvoice-settings-hotkeys.png"),
            ("api", "/tmp/runvoice-settings-api.png"),
            ("samples", "/tmp/runvoice-settings-samples.png"),
            ("sample-recording", "/tmp/runvoice-settings-sample-recording.png"),
        ]
        func next(_ index: Int) {
            guard index < captures.count else { NSApp.terminate(nil); return }
            let (tab, path) = captures[index]
            if tab == "samples" || tab == "sample-recording" {
                let target = self.settingsWindow?.prepareSampleSnapshot(recording: tab == "sample-recording")
                guard let view = target else { next(index + 1); return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                    self.whenKey(self.settingsWindow?.window) {
                        _ = self.settingsWindow?.window?.makeFirstResponder(nil)
                        capture(to: path, view: view)
                        if let panel = self.settingsWindow?.window?.attachedSheet {
                            self.settingsWindow?.window?.endSheet(panel, returnCode: .cancel)
                            panel.orderOut(nil)
                        }
                        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { next(index + 1) }
                    }
                }
                return
            }
            NSApp.activate(ignoringOtherApps: true)
            self.settingsWindow?.window?.makeKeyAndOrderFront(nil)
            switch tab {
            case "improve", "summary": self.settingsWindow?.selectTab("ai")
            case "general-memory": self.settingsWindow?.selectTab("general")
            case "history-detail": self.settingsWindow?.selectTab("history")
            default: self.settingsWindow?.selectTab(tab)
            }
            if tab == "dictionary" { self.settingsWindow?.prepareDictionarySnapshot() }
            if tab == "improve" { self.settingsWindow?.scrollAIToImprove() }
            if tab == "summary" { self.settingsWindow?.scrollAIToSummary() }
            if tab == "general-memory" { self.settingsWindow?.scrollToStorage() }
            if tab == "history-detail" { self.settingsWindow?.scrollToHistoryDetail() }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) {
                self.whenKey(self.settingsWindow?.window) {
                    _ = self.settingsWindow?.window?.makeFirstResponder(nil)
                    self.settingsWindow?.window?.contentView?.layoutSubtreeIfNeeded()
                    capture(to: path)
                    next(index + 1)
                }
            }
        }
        next(0)
    }

    @objc private func openAccessibility() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") {
            NSWorkspace.shared.open(url)
        }
    }

    @objc private func openLog() {
        Log.ensureFile(at: Paths.log)
        NSWorkspace.shared.open(Paths.log)
    }

    @objc private func openData() { NSWorkspace.shared.open(Paths.state) }

    // MARK: - Запуск пайплайна

    private func run(mouseLocation: NSPoint? = nil) {
        guard !UpdateCoordinator.shared.isInstalling else { return }
        hideStartupHint()
        guard !["transcribing", "fixing"].contains(lastStateKey) else { return }
        if isImproving {
            showImproveHUD("Идёт улучшение текста", icon: "info.circle.fill",
                           accent: .info, duration: 2.5)
            return
        }
        if !dictation.isBusy {
            guard !isFinishingDictation else { return }
            // Быстрый запуск может пройти preparing между двумя tick().
            // Очищаем текст новой сессии до первого recording, не при resume.
            liveTranscript = ""
            liveStartedAt = Date()
            hud.beginSession(mouseLocation: mouseLocation ?? NSEvent.mouseLocation)
        }
        do {
            try dictation.toggle()
            if dictation.isBusy { closeAt = nil }
        } catch DictationRunner.Failure.missingScript {
            showAlert("В ресурсах приложения не найден dictate.sh")
        } catch DictationRunner.Failure.missingModel(let path) {
            showMissingModel(path: path)
        } catch {
            showAlert(error.localizedDescription)
        }
    }

    private func cancelDictationFromHUD() {
        guard dictation.recordingSessionID != nil || lastStateKey == "preparing" else { return }
        dictation.cancel()
        Log.write("cancel: запрошена отмена нативной записи из HUD")
    }

    @objc private func improveSelection() {
        performImproveSelection(mouseLocation: NSEvent.mouseLocation)
    }

    private func performImproveSelection(mouseLocation: NSPoint) {
        guard !UpdateCoordinator.shared.isInstalling else { return }
        hideStartupHint()
        guard !isImproving else { return }

        // Не заменяем карточку записи/паузы временным сообщением: это
        // сбросило бы её часы и скрыло сохранённый предварительный текст.
        if dictation.recordingSessionID != nil {
            Log.write("improve: ignored during active dictation")
            return
        }

        if dictation.isBusy || ["preparing", "recording", "paused", "transcribing", "fixing"].contains(lastStateKey) {
            showImproveHUD("Идёт диктовка", icon: "info.circle.fill",
                           accent: .info, duration: 2.5)
            return
        }

        hud.beginSession(mouseLocation: mouseLocation)

        let settings = SettingsStore.load()
        guard settings.improveEnabled else {
            showImproveHUD("Улучшение текста выключено", icon: "info.circle.fill",
                           accent: .info, duration: 3)
            return
        }
        guard let provider = settings.improveProvider else {
            showImproveHUD("Не выбран AI-провайдер для улучшения", icon: "exclamationmark.triangle.fill",
                           accent: .warning, duration: 4)
            return
        }

        switch SelectionService.capture() {
        case .failure(let error):
            showImproveHUD(error.localizedDescription, icon: "info.circle.fill",
                           accent: .info, duration: 3)
        case .success(let context):
            guard context.text.count <= 20_000 else {
                showImproveHUD("Слишком длинный текст (макс. 20 000)", icon: "exclamationmark.triangle.fill",
                               accent: .warning, duration: 4)
                return
            }

            isImproving = true
            let token = UUID()
            improveToken = token
            showImproveHUD("Улучшаю текст…", icon: "sparkles",
                           accent: .neutral, duration: 0, busy: true)
            Log.write("improve: capture \(context.source == .accessibility ? "ax" : "clipboard"), \(context.text.count) символов")

            let prompt = settings.promptImprove.isEmpty ? DefaultPrompts.improve : settings.promptImprove
            Log.write("improve: kind=\(provider.kind.rawValue)")
            AIClient.generate(provider: provider, system: prompt, text: context.text) { [weak self] result in
                guard let self, self.improveToken == token else { return }

                switch result {
                case .success(let improved):
                    let outcome = SelectionService.replace(context, with: improved)
                    self.isImproving = false
                    self.improveToken = nil
                    switch outcome {
                    case .replaced, .pasted:
                        let application = self.hudApplication(NSRunningApplication(processIdentifier: context.pid))
                        self.hud.present(.completed(text: improved, application: application))
                        self.setIcon(StatusItemSymbol.idle)
                        self.closeAt = Date().addingTimeInterval(1)
                    case .copied:
                        self.showImproveHUD("Улучшено и скопировано", icon: "info.circle.fill",
                                            accent: .info, duration: 4)
                    }
                    Log.write("improve: готово, \(improved.count) символов")
                case .failure(let error):
                    self.isImproving = false
                    self.improveToken = nil
                    self.showImproveHUD(error.localizedDescription, icon: "exclamationmark.triangle.fill",
                                        accent: .warning, duration: 5)
                }
            }

            DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
                guard let self, self.improveToken == token, self.isImproving else { return }
                self.isImproving = false
                self.improveToken = nil
                self.showImproveHUD("Модель не ответила", icon: "exclamationmark.triangle.fill",
                                    accent: .warning, duration: 5)
            }
        }
    }

    private func showImproveHUD(_ text: String, icon: String,
                                accent: HUDContent.Accent, duration: TimeInterval,
                                busy: Bool = false) {
        let normalized = text.replacingOccurrences(of: "\n", with: " ")
        let display = normalized.count > 120 ? String(normalized.prefix(117)) + "…" : normalized
        let content = HUDContent(text: display, busy: busy, icon: icon, hudIcon: icon,
                                 accent: accent, autoHideAfter: nil, showSpinner: busy)
        hud.present(content)
        setIcon(StatusItemSymbol.idle)
        closeAt = duration > 0 ? Date().addingTimeInterval(duration) : nil
    }

    private func showMissingModel(path: String?) {
        let alert = NSAlert()
        if let path {
            alert.messageText = "Модель Whisper недоступна"
            alert.informativeText = "Файл \(path) не найден или повреждён.\nВыберите другую модель в «Настройки» → «Модели»."
        } else {
            alert.messageText = "Модель Whisper не выбрана"
            alert.informativeText = "Откройте «Настройки» → «Модели», скачайте модель или выберите уже скачанную."
        }
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Отмена")
        if alert.runModal() == .alertFirstButtonReturn {
            showSettings(tab: "models")
        }
    }

    /// Отправляет ⌘V из процесса приложения (у него есть Accessibility).
    private func postPaste() -> Bool {
        guard AXIsProcessTrusted() else {
            Log.write("paste: accessibility denied")
            return false
        }
        let key: CGKeyCode = 9   // физическая клавиша V
        guard let down = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: true),
              let up = CGEvent(keyboardEventSource: nil, virtualKey: key, keyDown: false) else { return false }
        down.flags = .maskCommand
        up.flags = .maskCommand
        down.post(tap: .cghidEventTap)
        usleep(30_000)
        up.post(tap: .cghidEventTap)
        Log.write("paste: app cgEvent")
        return true
    }

    private func showAlert(_ text: String) {
        let a = NSAlert()
        a.messageText = "Runvoice"
        a.informativeText = text
        a.runModal()
    }

    // MARK: - Хоткеи

    private func reloadHotkeys() {
        let settings = SettingsStore.load()
        hotkeys.reload(settings: settings)
        updateHotkeyTitles(settings)
    }

    private func updateHotkeyTitles(_ settings: Settings) {
        toggleItem?.title = "Диктовка   \(settings.hotkeyToggle.display)"
        improveItem?.title = "Улучшить текст   \(settings.hotkeyImprove.display)"
    }


    private func hudApplication(_ application: NSRunningApplication?) -> HUDApplication? {
        guard let application, let name = application.localizedName, !name.isEmpty else { return nil }
        return HUDApplication(name: name, bundleURL: application.bundleURL)
    }

    private func clearDeliveredStatus(sessionID: UUID?) {
        DictationStatusFile.clearSessionText(at: Paths.guiStatus, sessionID: sessionID)
        lastState = .done(message: "")
        lastStateKey = "done"
        lastStatusSessionID = nil
        liveTranscript = ""
    }

    private func completeDictation(fallbackText: String) -> HUDContent? {
        let deliveredSessionID = dictation.statusSessionID
        let resultURL = dictation.resultFileURL
        let result = resultURL.flatMap { DictationResultFile.read($0) }
        let text = DictationResultFile.resolvedText(result: result, fallback: fallbackText)
        guard !text.isEmpty else {
            if let resultURL { DictationResultFile.remove(resultURL) }
            dictation.deliveryDidComplete()
            clearDeliveredStatus(sessionID: deliveredSessionID)
            return nil
        }
        var application: HUDApplication?
        let sent = dictationPasteboard.deliver(text, restoreClipboard: SettingsStore.load().restoreClipboard) {
            // До CGEvent сохраняем только метаданные. Иконка и подсчёт слов — после
            // отправки ⌘V, чтобы оформление результата не задерживало вставку.
            application = self.hudApplication(NSWorkspace.shared.frontmostApplication)
            return self.postPaste()
        }
        if let ready = result?.readyAtMilliseconds {
            Log.write("performance: ready_to_paste_ms=\(max(0, Int(Date().timeIntervalSince1970 * 1000 - ready)))")
        }
        // Запись истории не задерживает отправку ⌘V и показ результата.
        if let result {
            pendingHistoryWrites += 1
            DispatchQueue.main.async { [weak self] in
                defer { self?.pendingHistoryWrites -= 1 }
                let date = result.timestamp.map { Date(timeIntervalSince1970: $0) } ?? Date()
                HistoryStore.shared.add(text: result.fixed, raw: result.raw,
                                        model: result.model, date: date)
            }
        }
        if let resultURL { DictationResultFile.remove(resultURL) }
        dictation.deliveryDidComplete()
        clearDeliveredStatus(sessionID: deliveredSessionID)
        if dictation.finishedWithoutAI { return .completedWithoutAI(pasted: sent) }
        return .completed(text: text, application: application, pasted: sent)
    }

    private func deliverReadyResult() {
        guard dictation.hasPendingResult,
              let content = completeDictation(fallbackText: "") else { return }
        setIcon(DictationState.done(message: "").statusItemSymbol)
        hud.present(content)
        if let delay = content.autoHideAfter {
            closeAt = Date().addingTimeInterval(delay)
        }
        Log.write("state=done")
    }

    private func hideHUD() {
        hud.dismiss()
        closeAt = nil
        setIcon("waveform")     // после завершения — значок приложения
        Log.write("hideHUD")
    }

    private func tick() {
        let trust = AXIsProcessTrusted()
        if trust != lastTrust {
            let previousTrust = lastTrust
            lastTrust = trust
            Log.write("accessibility=\(trust)")
            if trust, previousTrust == false {
                // После обновления подписи macOS может запросить доступ заново.
                // Регистрируем hotkey сразу после выдачи разрешения.
                reloadHotkeys()
            }
        }
        if let closeAt, Date() >= closeAt { hideHUD(); return }
        guard let status = DictationStatusFile.readStatus(
            at: Paths.guiStatus, currentSessionID: dictation.statusSessionID,
            lastState: lastState, lastSessionID: lastStatusSessionID) else { return }

        lastState = status.state
        lastStatusSessionID = status.sessionID
        lastStateKey = status.state.key
        closeAt = nil
        Log.write("state=\(status.state.key)")
        apply(status.state)
    }

    private func apply(_ state: DictationState) {
        guard var content = state.hud else {
            hideHUD()
            return
        }

        if case .preparing = state {
            liveTranscript = ""
            liveStartedAt = Date()
        }
        if state == .recording || state == .paused { content.transcript = liveTranscript }
        setIcon(state.statusItemSymbol)

        if case .done(let text) = state {
            content = completeDictation(fallbackText: text) ?? content
        }

        hud.present(content)

        if let delay = content.autoHideAfter {
            closeAt = Date().addingTimeInterval(delay)
        }
    }

    private func setIcon(_ name: String) {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "Runvoice")
        image?.isTemplate = true
        statusItem.button?.image = image
        refreshUpdateIndicator()
        Log.write("icon=\(name)")
    }

    func applicationWillTerminate(_ notification: Notification) {
        LocalAPIService.shared.stop()
        dictation.shutdown()
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        if let updateObserver { NotificationCenter.default.removeObserver(updateObserver) }
    }

    // MARK: - Разрешения

    private func promptForAccessibility() {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.messageText = "Runvoice нужен доступ Accessibility"
        alert.informativeText = "Без этого разрешения приложение не сможет вставлять распознанный текст в активное окно.\n\nВключите Runvoice в списке Accessibility."
        alert.addButton(withTitle: "Открыть настройки")
        alert.addButton(withTitle: "Позже")
        if alert.runModal() == .alertFirstButtonReturn {
            openAccessibility()
        }
    }

    private func requestPermissions() {
        AVCaptureDevice.requestAccess(for: .audio) { _ in }
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }
}
