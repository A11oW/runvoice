import Foundation
import Darwin

/// Результат последней диктовки, который пишет bin/dictate.sh.
struct LastDictationResult: Decodable, Equatable {
    let raw: String?
    let fixed: String
    let model: String?
    let timestamp: TimeInterval?
    let readyAtMilliseconds: TimeInterval?
}

enum DictationResultFile {
    static func read(_ url: URL) -> LastDictationResult? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(LastDictationResult.self, from: data)
    }

    static func resolvedText(result: LastDictationResult?, fallback: String) -> String {
        result?.fixed ?? fallback
    }

    static func remove(_ url: URL) {
        try? FileManager.default.removeItem(at: url)
    }
}

enum DictationStatusFile {
#if RUNVOICE_TEST_BUILD
    static var testAfterRead: (() -> Void)?
#endif

    static func encode(_ state: String, sessionID: UUID? = nil, message: String = "") -> String {
        if let sessionID {
            return "\(state)|\(sessionID.uuidString.lowercased())|\(message)"
        }
        return message.isEmpty ? state : "\(state)|\(message)"
    }

    private static func withLock<T>(at url: URL, timeout: TimeInterval = 2, _ body: () -> T) -> T? {
        let lock = URL(fileURLWithPath: url.path + ".lock")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        close(fd)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock.path)
        guard let lease = FileLease(url: lock, timeout: timeout) else { return nil }
        defer { lease.release() }
        return body()
    }

    @discardableResult
    private static func writeUnlocked(_ raw: String, to url: URL) -> Bool {
        do {
            try raw.write(to: url, atomically: true, encoding: .utf8)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
            return true
        } catch {
            try? FileManager.default.removeItem(at: url)
            return false
        }
    }

    @discardableResult
    static func write(_ raw: String, to url: URL) -> Bool {
        withLock(at: url) { writeUnlocked(raw, to: url) } ?? false
    }

    /// Оставляет в status только done без текста; при ошибке записи убирает
    /// файл, чтобы доставленная фраза не осталась на диске и не повторилась.
    @discardableResult
    static func clearDeliveredText(at url: URL) -> Bool {
        withLock(at: url) { writeUnlocked("done", to: url) } ?? false
    }

    /// Стартовый сброс под тем же lock: не затирает статус другой активной
    /// GUI-сессии, чей каталог удерживает один из lock-файлов.
    @discardableResult
    static func resetAtLaunch(at url: URL) -> Bool {
        withLock(at: url) {
            if let raw = try? String(contentsOf: url, encoding: .utf8),
               let status = DictationStatus(raw: raw), let sessionID = status.sessionID,
               Paths.sessionHasActiveLocks(Paths.sessionDirectory(sessionID)) {
                return false
            }
            return writeUnlocked("idle", to: url)
        } ?? false
    }

    /// Читает статус и при необходимости очищает чужой GUI-статус под той же
    /// блокировкой; публикация новой сессии не может потеряться между шагами.
    static func readStatus(at url: URL, currentSessionID: UUID?, lastState: DictationState?,
                           lastSessionID: UUID?) -> DictationStatus? {
        withLock(at: url) {
            guard let raw = try? String(contentsOf: url, encoding: .utf8),
                  let status = DictationStatus(raw: raw) else { return nil }
            if status.shouldApply(currentSessionID: currentSessionID, lastState: lastState,
                                  lastSessionID: lastSessionID) {
                return status
            }
            if let sessionID = status.sessionID, sessionID != currentSessionID,
               !Paths.sessionHasActiveLocks(Paths.sessionDirectory(sessionID)) {
#if RUNVOICE_TEST_BUILD
                testAfterRead?()
#endif
                writeUnlocked("done", to: url)
            }
            return nil
        } ?? nil
    }

    /// Очищает текст GUI-статуса только у собственной завершённой сессии;
    /// статус без UUID и чужая запись остаются без изменений.
    @discardableResult
    static func clearSessionText(at url: URL, sessionID: UUID?) -> Bool {
        withLock(at: url) {
            guard let raw = try? String(contentsOf: url, encoding: .utf8),
                  let status = DictationStatus(raw: raw),
                  let sessionID, status.sessionID == sessionID else { return false }
            return writeUnlocked("done", to: url)
        } ?? false
    }
}

/// Что показывать в HUD для конкретного состояния.
struct HUDContent {
    enum Accent {
        case neutral, success, info, warning
    }

    let text: String
    let busy: Bool
    let icon: String
    let hudIcon: String
    let accent: Accent
    let autoHideAfter: TimeInterval?
    var showLevel = false
    var showStop = false
    var showSpinner = false
    var isPaused = false
    var transcript = ""
    var delivery: HUDDelivery? = nil

    var displayText: String {
        guard let delivery else { return text }
        return "\(delivery.application?.name ?? text) · \(delivery.words)"
    }

    static func completed(text: String, application: HUDApplication?, pasted: Bool = true) -> HUDContent {
        var content = HUDContent(text: pasted ? "Готово" : "Скопировано", busy: false,
                                 icon: pasted ? "checkmark" : "info.circle",
                                 hudIcon: pasted ? "checkmark.circle" : "info.circle",
                                 accent: pasted ? .success : .info, autoHideAfter: pasted ? 1 : 1.8)
        content.delivery = HUDDelivery(text: text, application: pasted ? application : nil)
        return content
    }

    static func completedWithoutAI(pasted: Bool) -> HUDContent {
        HUDContent(text: pasted ? "AI недоступен — вставлен исходный текст"
                                : "AI недоступен — исходный текст в буфере",
                   busy: false, icon: "exclamationmark.triangle",
                   hudIcon: "exclamationmark.triangle.fill", accent: .warning, autoHideAfter: 3)
    }
}

enum StatusItemSymbol {
    static let idle = "waveform"
    static let listening = "mic"
    static let processing = "ellipsis"
    static let paused = "pause.circle.fill"
}

/// Монотонные часы активной записи. Пауза сохраняет накопленное время,
/// повторная отрисовка не начинает отсчёт заново.
struct HUDRecordingClock {
    private var accumulated: TimeInterval = 0
    private var runningSince: TimeInterval?

    mutating func resume(at now: TimeInterval) {
        if runningSince == nil { runningSince = now }
    }

    mutating func pause(at now: TimeInterval) {
        if let runningSince { accumulated += max(0, now - runningSince) }
        runningSince = nil
    }

    mutating func reset() {
        accumulated = 0
        runningSince = nil
    }

    func elapsed(at now: TimeInterval) -> TimeInterval {
        accumulated + (runningSince.map { max(0, now - $0) } ?? 0)
    }
}

/// Состояние диктовки, которое приложение читает из файла status.
enum DictationState: Equatable {
    case preparing
    case recording
    case paused
    case transcribing
    case fixing(message: String)
    case done(message: String)
    case info(message: String)
    case error(message: String)
    case idle

    static func parse(_ raw: String) -> (name: String, message: String, sessionID: UUID?)? {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        guard let firstPipe = text.firstIndex(of: "|") else {
            return (text, "", nil)
        }
        let name = String(text[..<firstPipe])
        var rest = String(text[text.index(after: firstPipe)...])
        var sessionID: UUID?
        if let secondPipe = rest.firstIndex(of: "|") {
            let candidate = String(rest[..<secondPipe])
            if candidate.count == 36, let id = UUID(uuidString: candidate) {
                sessionID = id
                rest = String(rest[rest.index(after: secondPipe)...])
            }
        }
        return (name, rest, sessionID)
    }

    init?(name: String, message: String = "") {
        switch name {
        case "preparing": self = .preparing
        case "recording": self = .recording
        case "paused": self = .paused
        case "transcribing": self = .transcribing
        case "fixing": self = .fixing(message: message)
        case "done": self = .done(message: message)
        case "info": self = .info(message: message)
        case "error": self = .error(message: message)
        case "idle", "quit": self = .idle
        default: return nil
        }
    }

    init?(raw: String) {
        guard let parsed = Self.parse(raw), let state = DictationState(name: parsed.name, message: parsed.message) else {
            return nil
        }
        self = state
    }

    /// Ключ для сравнения с предыдущим состоянием и для лога.
    var key: String {
        switch self {
        case .preparing: return "preparing"
        case .recording: return "recording"
        case .paused: return "paused"
        case .transcribing: return "transcribing"
        case .fixing: return "fixing"
        case .done: return "done"
        case .info: return "info"
        case .error: return "error"
        case .idle: return "idle"
        }
    }

    var statusItemSymbol: String {
        switch self {
        case .recording: return StatusItemSymbol.listening
        case .paused: return StatusItemSymbol.paused
        case .transcribing, .fixing: return StatusItemSymbol.processing
        default: return StatusItemSymbol.idle
        }
    }

    /// nil — HUD нужно скрыть.
    var hud: HUDContent? {
        switch self {
        case .preparing:
            return HUDContent(text: "Готовлю микрофон…", busy: true, icon: "mic",
                              hudIcon: "mic", accent: .neutral, autoHideAfter: nil)
        case .recording:
            return HUDContent(text: "Слушаю…", busy: true, icon: "mic",
                              hudIcon: "mic", accent: .neutral, autoHideAfter: nil,
                              showLevel: true, showStop: true)
        case .paused:
            return HUDContent(text: "Пауза", busy: true, icon: "pause.circle.fill",
                              hudIcon: "pause.circle.fill", accent: .neutral, autoHideAfter: nil,
                              showLevel: true, showStop: true, isPaused: true)
        case .transcribing:
            return HUDContent(text: "Распознаю…", busy: true, icon: "waveform",
                              hudIcon: "waveform", accent: .neutral, autoHideAfter: nil, showSpinner: true)
        case .fixing:
            return HUDContent(text: "Обрабатываю текст…", busy: true, icon: "ellipsis",
                              hudIcon: "ellipsis", accent: .neutral, autoHideAfter: nil, showSpinner: true)
        case .done:
            return HUDContent(text: "Готово",
                              busy: false, icon: "checkmark", hudIcon: "checkmark.circle.fill",
                              accent: .success, autoHideAfter: 1.0)
        case .info(let message):
            return HUDContent(text: message.isEmpty ? "Готово" : message,
                              busy: false, icon: "info.circle", hudIcon: "info.circle.fill",
                              accent: .info, autoHideAfter: 1.8)
        case .error(let message):
            return HUDContent(text: message.isEmpty ? "Ошибка" : message,
                              busy: false, icon: "exclamationmark.triangle",
                              hudIcon: "exclamationmark.triangle.fill",
                              accent: .warning, autoHideAfter: 3.0)
        case .idle:
            return nil
        }
    }
}

/// Статус с идентификатором GUI-сессии; CLI-статусы остаются без него.
struct DictationStatus: Equatable {
    let state: DictationState
    let sessionID: UUID?

    init?(raw: String) {
        guard let parsed = DictationState.parse(raw),
              let state = DictationState(name: parsed.name, message: parsed.message) else { return nil }
        self.state = state
        sessionID = parsed.sessionID
    }

    func belongs(to sessionID: UUID?) -> Bool {
        guard let sessionID else { return false }
        return self.sessionID == sessionID
    }

    var isDeliverableDone: Bool {
        guard state.key == "done" else { return false }
        return sessionID != nil
    }

    func isDeliverable(to sessionID: UUID?) -> Bool {
        isDeliverableDone && belongs(to: sessionID)
    }

    func shouldApply(currentSessionID: UUID?, lastState: DictationState?, lastSessionID: UUID?) -> Bool {
        if state == lastState && sessionID == lastSessionID { return false }
        if let sessionID { return sessionID == currentSessionID }
        if case .done = state { return false }
        return true
    }
}
