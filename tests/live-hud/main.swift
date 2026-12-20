import AppKit
import Foundation
import Darwin

private var checks = 0
private func expect(_ condition: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    guard condition() else { fatalError("FAIL: " + message) }
}

private func spin(_ seconds: TimeInterval) {
    let end = Date().addingTimeInterval(seconds)
    while Date() < end { RunLoop.main.run(until: Date().addingTimeInterval(0.01)) }
}

private func waitFor(_ message: String, timeout: TimeInterval = 2, _ condition: () -> Bool) {
    let end = Date().addingTimeInterval(timeout)
    while !condition(), Date() < end { spin(0.01) }
    expect(condition(), message)
}

private final class FakeWhisper: URLProtocol {
    static let lock = NSLock()
    static var requests: [URLRequest] = []
    static var bodies: [Data] = []
    static var delay: TimeInterval = 0
    static var statuses: [Int] = []
    static var responses: [String] = []
    private var work: DispatchWorkItem?

    static var count: Int {
        lock.lock(); defer { lock.unlock() }
        return requests.count
    }

    static func reset(delay: TimeInterval = 0, statuses: [Int] = [], responses: [String] = []) {
        lock.lock(); defer { lock.unlock() }
        requests = []; bodies = []; self.delay = delay; self.statuses = statuses; self.responses = responses
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var body = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                guard count > 0 else { break }
                body.append(contentsOf: buffer.prefix(count))
            }
        }
        Self.lock.lock()
        Self.requests.append(request)
        Self.bodies.append(body)
        let delay = Self.delay
        let status = Self.statuses.isEmpty ? 200 : Self.statuses.removeFirst()
        let text = Self.responses.isEmpty ? "Используй Cypress вместо Playwright." : Self.responses.removeFirst()
        Self.lock.unlock()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            let response = HTTPURLResponse(url: self.request.url!, statusCode: status,
                                           httpVersion: "HTTP/1.1", headerFields: nil)!
            self.client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            self.client?.urlProtocol(self, didLoad: try! JSONEncoder().encode(["text": text]))
            self.client?.urlProtocolDidFinishLoading(self)
        }
        self.work = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    override func stopLoading() { work?.cancel() }
}

let fm = FileManager.default
let directory = fm.temporaryDirectory.appendingPathComponent("runvoice-live-tests-" + UUID().uuidString)
try fm.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? fm.removeItem(at: directory) }
let pcmURL = directory.appendingPathComponent("rec.pcm")
let markerURL = directory.appendingPathComponent("whisper-server.model")
let safeMarkerURL = directory.appendingPathComponent("whisper-server.safe")
func setWhisperMarker(_ value: String, safe: Bool = true, endpoint: String = "127.0.0.1:8799") {
    try! value.write(to: markerURL, atomically: true, encoding: .utf8)
    if safe, let model = value.components(separatedBy: "|").first {
        try! "\(model)|\(ProcessInfo.processInfo.processIdentifier)|\(endpoint)".write(
            to: safeMarkerURL, atomically: true, encoding: .utf8)
    } else {
        try? fm.removeItem(at: safeMarkerURL)
    }
}
Paths.testListenerMatches = { _, pid in pid == Int32(ProcessInfo.processInfo.processIdentifier) }

// Заголовок WAV, растущий/нечётный PCM и ограничение длительности предпросмотра.
let pcm = Data((0..<512_001).map { UInt8($0 % 251) })
try pcm.write(to: pcmURL)
let preview = LiveTranscriber.readPreview(from: pcmURL)!
expect(preview.byteCount == 512_000, "PCM выравнивается по 16-битным отсчётам")
expect(preview.wav.count == 44 + 192_000, "В preview не больше 6 секунд")
expect(preview.wav.suffix(192_000) == pcm.subdata(in: 320_000..<512_000), "Читается хвост снимка PCM")
expect(String(data: preview.wav.prefix(4), encoding: .ascii) == "RIFF", "RIFF header")
expect(Array(preview.wav[24..<28]) == [0x80, 0x3e, 0, 0], "WAV: 16000 Hz LE")
expect(Array(preview.wav[40..<44]) == [0, 0xee, 2, 0], "WAV: длина data = 192000")
try Data(repeating: 0x12, count: 25_600).write(to: pcmURL)
expect(LiveTranscriber.readPreview(from: pcmURL) != nil, "Достаточно 0.8 с для первого preview")
expect(LiveTranscriber.readPreview(from: pcmURL, afterByteCount: 25_600) == nil, "Без нового звука PCM не перечитывается")
try Data(repeating: 0, count: 6_400).write(to: pcmURL)
expect(LiveTranscriber.readPreview(from: pcmURL) == nil, "Нет запросов на слишком короткий звук")
expect(LiveTranscriber.readPreview(from: directory.appendingPathComponent("missing")) == nil, "Нет падения без PCM")

// Геометрия в центре, у всех краёв, на экранах с отрицательными координатами.
let size = NSSize(width: 400, height: 160)
let screens = [NSRect(x: 0, y: 0, width: 1440, height: 900),
               NSRect(x: -1920, y: 150, width: 1920, height: 1080),
               NSRect(x: 0, y: -1080, width: 1920, height: 1080)]
for screen in screens {
    for x in [screen.minX + 1, screen.midX, screen.maxX - 1] {
        for y in [screen.minY + 1, screen.midY, screen.maxY - 20] {
            let anchor = NSRect(x: x, y: y, width: 1, height: 18)
            let placement = HUDPlacement.calculate(size: size, anchor: anchor, visibleFrame: screen)
            let frame = NSRect(origin: placement.origin, size: size)
            expect(screen.contains(frame), "HUD целиком на экране \(screen) / \(anchor)")
            expect(!frame.intersects(anchor), "HUD не закрывает указатель")
        }
    }
}
let atBottom = HUDPlacement.calculate(size: size, anchor: NSRect(x: 500, y: 10, width: 1, height: 18),
                                     visibleFrame: screens[0])
expect(atBottom.origin.y > 28 && atBottom.growsUpward, "У нижнего края карточка появляется над указателем")
let locked = HUDSessionPosition(anchor: NSRect(x: 600, y: 500, width: 1, height: 18),
                                visibleFrame: screens[0], reservedSize: NSSize(width: 400, height: 176))
let initial = locked.frame(for: NSSize(width: 180, height: 64))
let expanded = locked.frame(for: NSSize(width: 400, height: 176))
expect(initial.midX == expanded.midX && initial.maxY == expanded.maxY,
       "Появление текста сохраняет верхний центр при изменении ширины")
expect(initial.midX == 600.5 && initial.maxY == 490, "Бабл расположен под указателем по центру с отступом 10 pt")
expect(screens[0].contains(expanded), "Для роста карточки заранее оставлено место")
expect(locked.frame(for: initial.size) == initial, "Повторные показы сохраняют снимок позиции")
let above = HUDSessionPosition(anchor: NSRect(x: 600, y: 10, width: 0, height: 0),
                               visibleFrame: screens[0], reservedSize: size)
let smallAbove = above.frame(for: NSSize(width: 180, height: 40))
let largeAbove = above.frame(for: size)
expect(smallAbove.minY == largeAbove.minY && smallAbove.midX == largeAbove.midX,
       "Над указателем карточка сохраняет нижний центр и растёт вверх")
for screen in screens {
    for x in [screen.minX + 1, screen.maxX - 1] {
        let edge = HUDSessionPosition(anchor: NSRect(x: x, y: screen.midY, width: 0, height: 0),
                                      visibleFrame: screen, reservedSize: size)
        let compact = edge.frame(for: NSSize(width: 150, height: 40))
        let full = edge.frame(for: size)
        expect(screen.contains(compact) && screen.contains(full) && compact.midX == full.midX,
               "На краю экрана центр фиксируется с запасом под максимальный размер")
    }
}

let result = DictationState(raw: "done|Используй Cypress | Playwright.\nЕщё строка.")!
expect(result.hud?.text == "Готово", "Заголовок результата отделён от расшифровки")
expect(result == .done(message: "Используй Cypress | Playwright.\nЕщё строка."), "Полный результат сохраняется для вставки и истории")
expect(result.hud?.transcript.isEmpty == true, "Успех без расшифровки в HUD")
expect(result.hud?.autoHideAfter == 1, "Успех скрывается через секунду")
expect(DictationState(raw: "fixing|Сырой текст")?.hud?.transcript.isEmpty == true, "RAW скрыт при постобработке")
expect(DictationState.transcribing.hud?.transcript.isEmpty == true, "Финальный ASR без preview")
expect(DictationState.transcribing.hud?.showSpinner == true && DictationState.fixing(message: "").hud?.showSpinner == true,
       "Финальный ASR и правка используют один спиннер")
expect(DictationState.preparing.hud?.showSpinner == false && DictationState.recording.hud?.showSpinner == false,
       "При подготовке остаётся микрофон, при записи — эквалайзер")
expect(DictationState.done(message: "").hud?.showSpinner == false && DictationState.error(message: "").hud?.showSpinner == false,
       "Спиннер выключается после завершения и ошибки")
for state in [DictationState.done(message: "текст"), .error(message: "ошибка"), .info(message: "отмена"), .idle, .preparing] {
    expect(state.statusItemSymbol == StatusItemSymbol.idle, "Неактивное состояние возвращает исходную иконку")
}
expect(DictationState.recording.statusItemSymbol == StatusItemSymbol.listening, "Иконка слушания только при записи")
expect(DictationState.transcribing.statusItemSymbol == StatusItemSymbol.processing, "Иконка финального ASR")
expect(DictationState.fixing(message: "сырой текст").statusItemSymbol == StatusItemSymbol.processing, "Правка остаётся активным процессом")

let validResultURL = directory.appendingPathComponent("session-result.json")
try "{\"raw\":\"сырой\",\"fixed\":\"Итог\",\"model\":\"model\",\"timestamp\":1,\"readyAtMilliseconds\":1000}".write(
    to: validResultURL, atomically: true, encoding: .utf8)
let validResult = DictationResultFile.read(validResultURL)
expect(validResult?.fixed == "Итог" && DictationResultFile.resolvedText(result: validResult, fallback: "Резерв") == "Итог",
       "Результат сессии читается и имеет приоритет над резервным текстом")
let corruptResultURL = directory.appendingPathComponent("corrupt-result.json")
try "{PRIVATE_BROKEN_RESULT".write(to: corruptResultURL, atomically: true, encoding: .utf8)
let corruptResult = DictationResultFile.read(corruptResultURL)
expect(corruptResult == nil && DictationResultFile.resolvedText(result: corruptResult, fallback: "Резервный текст") == "Резервный текст",
       "Повреждённый результат не теряет резервный текст из status")
DictationResultFile.remove(corruptResultURL)
expect(!fm.fileExists(atPath: corruptResultURL.path), "Повреждённый файл результата удаляется")
let sessionA = UUID()
let sessionB = UUID()
let encodedStatus = DictationStatusFile.encode("done", sessionID: sessionA, message: "PRIVATE | текст")
let parsedStatus = DictationStatus(raw: encodedStatus)
expect(parsedStatus?.state == .done(message: "PRIVATE | текст") && parsedStatus?.sessionID == sessionA,
       "Статус GUI кодирует и читает UUID сессии вместе с текстом")
expect(parsedStatus?.isDeliverableDone == true && parsedStatus?.belongs(to: sessionA) == true
       && parsedStatus?.belongs(to: sessionB) == false && parsedStatus?.belongs(to: nil) == false,
       "Запоздалый done другой сессии не принимается")
let legacyStatus = DictationStatus(raw: "done|PRIVATE_LEGACY")
expect(legacyStatus?.state == .done(message: "PRIVATE_LEGACY") && legacyStatus?.sessionID == nil
       && legacyStatus?.isDeliverableDone == false,
       "CLI done без UUID остаётся текстом и не считается GUI-доставкой")
expect(parsedStatus?.isDeliverable(to: sessionA) == true && parsedStatus?.isDeliverable(to: sessionB) == false
       && parsedStatus?.isDeliverable(to: nil) == false,
       "Доставка done требует совпадающий UUID текущей сессии")
expect(parsedStatus?.shouldApply(currentSessionID: sessionB, lastState: nil, lastSessionID: nil) == false
       && parsedStatus?.shouldApply(currentSessionID: nil, lastState: nil, lastSessionID: nil) == false
       && parsedStatus?.shouldApply(currentSessionID: sessionA, lastState: nil, lastSessionID: nil) == true,
       "Новый экземпляр игнорирует запоздалый done чужой сессии")
let clearedDoneStatus = DictationStatus(raw: "done")
expect(clearedDoneStatus?.shouldApply(currentSessionID: sessionA, lastState: nil, lastSessionID: nil) == false
       && clearedDoneStatus?.shouldApply(currentSessionID: sessionA, lastState: .done(message: ""),
                                         lastSessionID: nil) == false,
       "Очищенный done без UUID не инициирует повторную доставку")
let staleStatusText = DictationStatusFile.encode("done", sessionID: sessionB, message: "PRIVATE_STALE")
let newStatusText = DictationStatusFile.encode("done", sessionID: sessionA, message: "NEW_RESULT")
let staleStatusURL = directory.appendingPathComponent("stale-status")
try staleStatusText.write(to: staleStatusURL, atomically: true, encoding: .utf8)
let readStarted = DispatchSemaphore(value: 0)
let allowClear = DispatchSemaphore(value: 0)
DictationStatusFile.testAfterRead = {
    readStarted.signal()
    allowClear.wait()
}
var clearedResult: DictationStatus?
let readGroup = DispatchGroup()
readGroup.enter()
DispatchQueue.global().async {
    clearedResult = DictationStatusFile.readStatus(at: staleStatusURL, currentSessionID: sessionA,
                                                   lastState: nil, lastSessionID: nil)
    readGroup.leave()
}
readStarted.wait()
let statusWriter = Process()
statusWriter.executableURL = URL(fileURLWithPath: "/bin/zsh")
statusWriter.arguments = ["-fc", """
  zmodload zsh/system || exit 1
  lock=$1
  file=$2
  body=$3
  : >> "$lock" 2>/dev/null || exit 1
  zsystem flock -t 5 -i 0.05 "$lock" 2>/dev/null || exit 1
  print -rn -- "$body" > "$file"
  """, "zsh", staleStatusURL.path + ".lock", staleStatusURL.path, newStatusText]
try statusWriter.run()
Thread.sleep(forTimeInterval: 0.15)
expect(statusWriter.isRunning, "Публикация статуса новой сессии ждёт общую блокировку")
allowClear.signal()
readGroup.wait()
statusWriter.waitUntilExit()
expect(statusWriter.terminationStatus == 0 && clearedResult == nil,
       "Очистка чужого статуса и публикация нового сериализованы")
let deliveredStatus = DictationStatusFile.readStatus(at: staleStatusURL, currentSessionID: sessionA,
                                                      lastState: nil, lastSessionID: nil)
expect(deliveredStatus?.state == .done(message: "NEW_RESULT") && deliveredStatus?.sessionID == sessionA,
       "Статус текущей сессии доставляется после очистки чужого")
DictationStatusFile.testAfterRead = nil
let cliStatusURL = directory.appendingPathComponent("cli-status")
try "done|CLI_TEXT".write(to: cliStatusURL, atomically: true, encoding: .utf8)
expect(DictationStatusFile.readStatus(at: cliStatusURL, currentSessionID: sessionA,
                                      lastState: nil, lastSessionID: nil) == nil
       && (try? String(contentsOf: cliStatusURL, encoding: .utf8)) == "done|CLI_TEXT",
       "CLI-статус без UUID не очищается как чужой GUI-статус")
let deliveredStatusURL = directory.appendingPathComponent("delivered-status")
try "done|PRIVATE_DELIVERED_PHRASE".write(to: deliveredStatusURL, atomically: true, encoding: .utf8)
try fm.setAttributes([.posixPermissions: 0o644], ofItemAtPath: deliveredStatusURL.path)
DictationStatusFile.clearDeliveredText(at: deliveredStatusURL)
let clearedStatus = try String(contentsOf: deliveredStatusURL, encoding: .utf8)
let clearedPermissions = try fm.attributesOfItem(atPath: deliveredStatusURL.path)[.posixPermissions] as? NSNumber
expect(clearedStatus == "done" && DictationState(raw: clearedStatus) == .done(message: "")
       && DictationStatus(raw: clearedStatus)?.sessionID == nil,
       "После доставки status хранит done без текста")
expect(clearedPermissions?.intValue == 0o600, "Очищенный status сохраняет приватные права")

let pausedState = DictationState(raw: "paused")!
expect(pausedState == .paused && pausedState.key == "paused", "Пауза читается из файла статуса")
expect(pausedState.statusItemSymbol == "pause.circle.fill", "Пауза явно обозначена в строке меню")
var pausedContent = pausedState.hud!
pausedContent.transcript = "Используй Cypress вместо Playwright."
expect(pausedContent.isPaused && pausedContent.showLevel && pausedContent.showStop,
       "Пауза сохраняет строку записи, таймер и кнопку отмены")
expect(pausedContent.text == "Пауза" && !pausedContent.showSpinner && pausedContent.autoHideAfter == nil,
       "Пауза остаётся на экране без спиннера")
expect(pausedContent.transcript == "Используй Cypress вместо Playwright.", "Предварительный текст доступен в паузе")
expect(!DictationState.recording.hud!.isPaused && !DictationState.transcribing.hud!.isPaused,
       "Пауза не переносится в активную запись или финальную обработку")

var recordingClock = HUDRecordingClock()
expect(recordingClock.elapsed(at: 100) == 0, "Новые часы пусты")
recordingClock.resume(at: 100)
recordingClock.resume(at: 105)
expect(recordingClock.elapsed(at: 112.75) == 12.75, "Перерисовка не перезапускает время записи")
recordingClock.pause(at: 112.75)
expect(recordingClock.elapsed(at: 900) == 12.75, "Время паузы не считается записанным аудио")
recordingClock.pause(at: 950)
expect(recordingClock.elapsed(at: 1000) == 12.75, "Повторный статус паузы не прибавляет время")
recordingClock.resume(at: 1000)
expect(recordingClock.elapsed(at: 1007.25) == 20, "Продолжение складывает активные части записи")
recordingClock.reset()
expect(recordingClock.elapsed(at: 2000) == 0, "Завершение очищает часы следующей сессии")
recordingClock.pause(at: 2000)
expect(recordingClock.elapsed(at: 3000) == 0, "Пауза до запуска не создаёт время записи")

// Результат показывает только метаданные итогового текста и реального получателя.
let receiver = HUDApplication(name: "WebStorm", bundleURL: URL(fileURLWithPath: "/Applications/WebStorm.app"))
let receipt = HUDContent.completed(text: "Раз два три, раз два три!", application: receiver)
expect(receipt.delivery?.wordCount == 6 && receipt.displayText == "WebStorm · 6 слов", "Счётчик слов финального текста")
expect(receipt.transcript.isEmpty && receipt.autoHideAfter == 1, "Успех компактен, без расшифровки, на одну секунду")
expect(HUDDelivery(text: "Используй Cypress вместо Playwright.", application: nil).wordCount == 4, "Подсчёт смешанной речи")
expect(HUDDelivery(text: " \n … , 😀 ", application: nil).wordCount == 0, "Пунктуация и emoji не считаются словами")
expect(HUDDelivery.words(1) == "1 слово" && HUDDelivery.words(2) == "2 слова" && HUDDelivery.words(5) == "5 слов", "Склонение счётчика")
expect(HUDDelivery.words(11) == "11 слов" && HUDDelivery.words(14) == "14 слов" && HUDDelivery.words(21) == "21 слово", "Исключения склонения")
let clipboardReceipt = HUDContent.completed(text: "Итоговый текст", application: receiver, pasted: false)
expect(clipboardReceipt.delivery?.application == nil && clipboardReceipt.displayText == "Скопировано · 2 слова", "Без отправки вставки не показывается приложение-получатель")
func receiptWidth(_ text: String, maximum: CGFloat = 360) -> CGFloat {
    let title = NSTextField(labelWithString: text)
    title.font = DesignTokens.HUD.titleFont
    return HUDLayout.compactWidth(titleWidth: title.fittingSize.width, showsApplication: true, maximum: maximum)
}
let smallReceipt = receiptWidth("Safari · 1 слово")
let largeReceipt = receiptWidth("Visual Studio Code · 123 слова")
expect(smallReceipt < largeReceipt && largeReceipt < 360, "Ширина успеха соответствует содержимому")
expect(receiptWidth(String(repeating: "длинное имя ", count: 20), maximum: 220) == 220,
       "Длинное название ограничено шириной экрана")

let instantaneousSpectrum = WaveformView(frame: NSRect(x: 0, y: 0, width: 72, height: 24))
instantaneousSpectrum.setSpectrum(Array(repeating: 0.25, count: WaveformLevels.count))
expect(abs(instantaneousSpectrum.activityLevel - 0.42) < 0.001, "Спектр принимает новый кадр мгновенно, без таймера сглаживания")
var envelope = RecordingAuraEnvelope()
envelope.advance(toward: instantaneousSpectrum.activityLevel, elapsed: 0.05)
let earlyAura = envelope.level
for _ in 0..<14 { envelope.advance(toward: instantaneousSpectrum.activityLevel, elapsed: 0.05) }
let speechAura = envelope.level
expect(speechAura > earlyAura && speechAura < 0.5, "Только аура нарастает плавно на уровне обычной речи")
instantaneousSpectrum.setSpectrum(Array(repeating: 0, count: WaveformLevels.count))
expect(instantaneousSpectrum.activityLevel == 0, "Эквалайзер мгновенно сбрасывает тишину")
envelope.advance(toward: instantaneousSpectrum.activityLevel, elapsed: 0.05)
expect(envelope.level > 0 && envelope.level < speechAura, "Аура продолжает плавный спад после мгновенного сброса спектра")
envelope.reset()
expect(envelope.level == 0, "Сброс останавливает остаточную ауру")
expect(RecordingAuraEnvelope.target(for: Array(repeating: 1, count: 18)) == 0.88, "Громкий звук оставляет запас до края круга")
expect(RecordingAuraEnvelope.target(for: Array(repeating: 0.02, count: 18)) == 0, "Фоновый уровень не усиливается")

var waveform = WaveformLevels()
var lowBands = [CGFloat](repeating: 0, count: 18); lowBands[3] = 0.8
waveform.update(lowBands)
expect(waveform.levels.count == 18 && waveform.levels[3] == 0.8, "Полоса сохраняет частотную позицию")
var highBands = [CGFloat](repeating: 0, count: 18); highBands[12] = 0.7
waveform.update(highBands)
expect(waveform.levels[3] == 0 && waveform.levels[12] == 0.7, "Новый спектр заменяет старый без прокрутки и следа")
waveform.update([.nan, -1, 10])
expect(Array(waveform.levels.prefix(3)) == [0, 0, 1] && waveform.levels.dropFirst(3).allSatisfy { $0 == 0 },
       "Некорректные/отсутствующие уровни нормализуются без старых полос")
waveform.reset()
expect(waveform.levels.allSatisfy { $0 == 0 }, "В новой диктовке нет волн от предыдущей записи")

// Дефектные гипотезы не должны попадать в HUD и переписывать хороший черновик.
expect(LivePreviewText.clean(" \nИспользуй\t Cypress   вместо Playwright. ") == "Используй Cypress вместо Playwright.", "Пробелы и переносы нормализуются")
expect(LivePreviewText.clean("Текст,,,, ,,,, дальше.... ...") == "Текст, дальше…", "Пунктуационные петли удалены")
expect(LivePreviewText.clean(String(repeating: ", . ", count: 100)) == nil, "Одна пунктуация не является распознанным текстом")
expect(LivePreviewText.clean("[BLANK_AUDIO]") == nil, "Маркер тишины не показывается")
expect(LivePreviewText.clean("C++ и v3.5, file.swift") == "C++ и v3.5, file.swift", "Технические обозначения сохранены")
expect(LivePreviewText.clean("один два три один два три конец") == "один два три конец", "Дублированный фрагмент сокращается")
expect(LivePreviewText.clean("да да, хорошо") == "да да, хорошо", "Обычный короткий повтор сохранён")
expect(LivePreviewText.clean(String(repeating: "ошибка ", count: 80)) == nil, "Зациклившийся декодер не меняет HUD")
var stabilizer = LivePreviewStabilizer()
expect(stabilizer.update("Используй Cypress", windowStart: 0) == "Используй", "Первый отклик ранний")
expect(stabilizer.update("Используй Cypress вместо", windowStart: 0) == "Используй Cypress", "Подтверждение слов по соседним окнам")
expect(stabilizer.update(",,,,,,", windowStart: 0) == nil, "Мусор не сбрасывает подтверждённый текст")
expect(stabilizer.update("Используй Cypress вместо Playwright", windowStart: 0) == "Используй Cypress вместо", "Черновик растёт после мусорного ответа")
expect(stabilizer.update("Cypress вместо Playwright сегодня", windowStart: 19200) == "Используй Cypress вместо Playwright", "Сдвиг окна не дублирует слова")
expect(stabilizer.update("вместо Playwright сегодня", windowStart: 38400, settled: true) == "Используй Cypress вместо Playwright сегодня", "Последний хвост подтверждается на паузе")
expect(stabilizer.update("вместо Playwright сегодня", windowStart: 57600) == nil, "Одинаковая гипотеза не перерисовывается")

// Длинный старый участок не должен побеждать уже подтверждённое продолжение.
for (prefix, first, second, third, fourth, confirmed, last) in [
    ("We carefully discussed every important detail of our large new software project",
     " then opened Cypress", " afterwards opened Cypress and added tests",
     " next opened Cypress and added tests today", " now opened Cypress and added tests today for authentication",
     " and added tests", " today"),
    ("Сегодня мы подробно обсудили все важные вопросы нашего нового большого рабочего проекта",
     " затем открыли Cypress", " потом открыли Cypress и добавили тесты",
     " снова открыли Cypress и добавили тесты авторизации", " теперь открыли Cypress и добавили тесты авторизации приложения",
     " и добавили тесты", " авторизации"),
    ("Сегодня мы подробно обсудили все важные вопросы нашего нового большого рабочего проекта",
     " затем открыли Cypress", " потом открыли Cypress и запустили GitHub Actions",
     " снова открыли Cypress и запустили GitHub Actions workflow", " теперь открыли Cypress и запустили GitHub Actions workflow для Playwright",
     " и запустили GitHub Actions", " workflow")
] {
    var anchored = LivePreviewStabilizer()
    let original = prefix + first
    expect(anchored.update(original, windowStart: 0, firstWordOnly: false) == original, "Исходный стабильный текст")
    expect(anchored.update(prefix + second, windowStart: 32000) == nil, "Новые слова из одного ответа ещё не опубликованы")
    expect(anchored.update(prefix + third, windowStart: 64000) == original + confirmed,
           "Подтверждённое продолжение опубликовано во втором совпавшем ответе")
    expect(anchored.update(prefix + fourth, windowStart: 96000) == original + confirmed + last,
           "Старый текст сохраняется, следующий хвост требует собственного подтверждения")
}
var conservative = LivePreviewStabilizer()
_ = conservative.update("We opened Cypress", windowStart: 0, firstWordOnly: false)
_ = conservative.update("We opened Cypress and added tests", windowStart: 32000)
expect(conservative.update("We opened Cypress and added checks", windowStart: 64000) == "We opened Cypress and added",
       "Расхождение внутри продолжения останавливает подтверждение перед спорным словом")
expect(conservative.update("We opened Cypress and added checks today", windowStart: 96000) == "We opened Cypress and added checks",
       "Спорное слово появляется только после повторного совпадения")
var earlyFragment = LivePreviewStabilizer()
expect(earlyFragment.update("U", windowStart: 0) == "U", "Ранний первый отклик сохранён")
expect(earlyFragment.update("Use Cypress", windowStart: 0) == nil, "Одного исправленного ответа недостаточно для замены первого фрагмента")
expect(earlyFragment.update("Use Cypress instead", windowStart: 0) == "Use Cypress", "Подтверждённое полное слово восстанавливает привязку")
expect(earlyFragment.update("Use Cypress instead of Playwright", windowStart: 0) == "Use Cypress instead", "После восстановления подтверждение продолжается без зависания")
var pendingFirstWord = LivePreviewStabilizer()
_ = pendingFirstWord.update("Исп", windowStart: 0)
_ = pendingFirstWord.update("Используй Cypress", windowStart: 0)
expect(pendingFirstWord.update("Используй Cypress", windowStart: 0) == "Используй Cypress", "Неполное русское слово восстанавливается по двум ответам")
var repeatedFragment = LivePreviewStabilizer()
_ = repeatedFragment.update("U", windowStart: 0)
_ = repeatedFragment.update("U", windowStart: 0)
expect(repeatedFragment.update("Use", windowStart: 0) == nil, "Даже повторённый ранний фрагмент требует подтверждения исправления")
expect(repeatedFragment.update("Use Cypress", windowStart: 0) == "Use", "Полное слово заменяет повторявшийся фрагмент только после совпадения")
expect(repeatedFragment.update("Use Cypress instead", windowStart: 0) == "Use Cypress", "Подтверждение второго слова завершает восстановление начала")

for width: CGFloat in [200, 332] {
    let long = (1...60).map { "Строка \($0): Используй Cypress вместо Playwright." }.joined(separator: "\n")
    let snippet = HUDTranscriptLayout.fit(long, width: width, lineCount: 4)
    expect(snippet.lines == 4 && snippet.text.contains("60"), "Показаны последние четыре строки")
    let fittedAgain = HUDTranscriptLayout.fit(snippet.sourceText, width: width, keeping: snippet, lineCount: 4)
    expect(fittedAgain.text == snippet.text && fittedAgain.lines <= 4, "Обрезка не вызывает новый перенос и скачок")
}
let manyLines = (1...100).map { "Строка \($0): проверяем распознавание и отображение текста." }.joined(separator: "\n")
expect(HUDTranscriptLayout.fit(manyLines, width: 332).lines == 3, "Default preview — три строки")
for count in 1...10 {
    let snippet = HUDTranscriptLayout.fit(manyLines, width: 332, lineCount: count)
    expect(snippet.lines == count, "Выбранный предел строк \(count) поддерживается")
    expect(HUDTranscriptLayout.fit(snippet.sourceText, width: 332, keeping: snippet, lineCount: count).text == snippet.text,
           "Обрезка по \(count) строкам стабильна")
}
let firstPage = HUDTranscriptLayout.fit(String(repeating: "Подтверждённые слова продолжают строку. ", count: 12), width: 332)
let anchoredPage = HUDTranscriptLayout.fit("Сдвинутое окно " + firstPage.sourceText + " Новые слова", width: 332, keeping: firstPage)
let expectedPage = HUDTranscriptLayout.fit(firstPage.sourceText + " Новые слова", width: 332, keeping: firstPage)
expect(anchoredPage.text == expectedPage.text, "Сдвиг начала ASR-окна не переносит видимые строки заново")
expect(HUDTranscriptLayout.fit("", width: 332).lines == 0, "Пустой preview не занимает строки")

// Измеряем готовую подпись целиком: наивное добавление многоточия после обрезки
// могло бы вытеснить последнюю строку за пределы поля.
func renderedPreviewLines(_ text: String, width: CGFloat) -> Int {
    let storage = NSTextStorage(string: text, attributes: [.font: DesignTokens.HUDTranscript.font])
    let layout = NSLayoutManager()
    let container = NSTextContainer(size: NSSize(width: max(20, width - 4), height: .greatestFiniteMagnitude))
    container.lineFragmentPadding = 0
    layout.addTextContainer(container)
    storage.addLayoutManager(layout)
    layout.ensureLayout(for: container)
    var count = 0
    layout.enumerateLineFragments(forGlyphRange: layout.glyphRange(for: container)) { _, _, _, _, _ in count += 1 }
    return count
}
let shortPreview = HUDTranscriptLayout.fit("Используй Cypress", width: 332)
expect(shortPreview.text == "Используй Cypress" && !shortPreview.leadingTextHidden, "Короткий текст без многоточия")
let exactPreview = HUDTranscriptLayout.fit("Один\nДва\nТри", width: 332)
expect(exactPreview.lines == 3 && !exactPreview.leadingTextHidden, "Точно три строки ещё не требуют маркера")
let overflowPreview = HUDTranscriptLayout.fit("Ноль\nОдин\nДва\nТри", width: 332)
expect(overflowPreview.text == "... Один\nДва\nТри" && overflowPreview.lines == 3, "При скрытой первой строке появляется один префикс")
expect(overflowPreview.sourceText == "Один\nДва\nТри", "Служебные точки отделены от текста стабилизации")
let resetPreview = HUDTranscriptLayout.fit("Новая запись", width: 332)
expect(!resetPreview.leadingTextHidden && resetPreview.text == "Новая запись", "Новая сессия без предыдущей привязки не наследует маркер")
let revisedPreview = HUDTranscriptLayout.fit("Исправленная короткая гипотеза", width: 332, keeping: overflowPreview)
expect(!revisedPreview.leadingTextHidden, "Короткая пересмотренная гипотеза без скрытого начала не наследует маркер")
let rebasedPreview = HUDTranscriptLayout.fit(overflowPreview.sourceText, width: 332, keeping: overflowPreview)
expect(rebasedPreview.text == overflowPreview.text, "Сдвиг ASR-буфера к видимому началу сохраняет маркер")
let emptyPreview = HUDTranscriptLayout.fit(" ", width: 332, keeping: overflowPreview)
expect(emptyPreview.text.isEmpty && emptyPreview.lines == 0 && !emptyPreview.leadingTextHidden, "Пустой preview очищает маркер")
for width: CGFloat in [80, 200, 332] {
    for count in [1, 3, 10] {
        for source in [manyLines,
                       String(repeating: "Русский English Cypress Playwright 👨‍👩‍👧‍👦. ", count: 30) + "Последние слова",
                       String(repeating: "abcdefghij", count: 230) + "END"] {
            let snippet = HUDTranscriptLayout.fit(source, width: width, lineCount: count)
            expect(snippet.text.hasPrefix("... ") && snippet.leadingTextHidden, "Скрытое начало обозначено при ширине \(width), строках \(count)")
            expect(renderedPreviewLines(snippet.text, width: width) <= count && snippet.lines <= count,
                   "Многоточие входит в лимит строк и не скрывает конец")
            expect(source.hasSuffix(snippet.sourceText) && !snippet.sourceText.isEmpty, "Видимый фрагмент сохраняет конец исходного текста")
            let repeated = HUDTranscriptLayout.fit(source, width: width, keeping: snippet, lineCount: count)
            expect(repeated.text == snippet.text && repeated.lines == snippet.lines, "Повторное обновление не сдвигает строки и не дублирует префикс")
        }
    }
}
var growingSnippet: HUDTranscriptLayout.Snippet?
for index in 1...40 {
    let source = String(repeating: "Добавляем слова в предварительный текст. ", count: index)
    let snippet = HUDTranscriptLayout.fit(source, width: 332, keeping: growingSnippet)
    expect(renderedPreviewLines(snippet.text, width: 332) <= 3, "Растущий текст с маркером остаётся в трёх строках")
    if snippet.leadingTextHidden {
        expect(snippet.text == "... " + snippet.sourceText, "При обновлении добавляется только один служебный маркер")
    }
    growingSnippet = snippet
}
expect(!LiveTranscriber.containsSpeech(Data(repeating: 0, count: 32000)), "Новая тишина не вызывает бесконечный ASR")
expect(LiveTranscriber.containsSpeech(Data(repeating: 0x12, count: 32000)), "Речь проходит energy gate")
var acrossPause = LivePreviewStabilizer()
_ = acrossPause.update("Начало записи", windowStart: 0, firstWordOnly: false)
_ = acrossPause.update("Запись продолжается дальше", windowStart: 19200)
expect(acrossPause.update("Тихая пауза завершилась", windowStart: 220000) == nil, "Новый кусок ещё не подтверждён")
expect(acrossPause.update("Тихая пауза завершилась успешно", windowStart: 240000)?.hasPrefix("Начало записи") == true,
       "После разрыва окна предыдущие строки не исчезают целиком")

let configuration = URLSessionConfiguration.ephemeral
configuration.protocolClasses = [FakeWhisper.self]
let session = URLSession(configuration: configuration)
defer { session.invalidateAndCancel() }
let transcriber = LiveTranscriber(directory: directory,
                                  serverURL: URL(string: "http://127.0.0.1:8799")!,
                                  session: session, interval: 0.04)
var texts: [String] = []
var timings: [LiveTranscriber.Timing] = []
var warmups = 0
transcriber.onUpdate = { texts.append($0) }
transcriber.onTiming = { timings.append($0) }
transcriber.onNeedsServer = { warmups += 1 }
try Data(repeating: 0x12, count: 64_000).write(to: pcmURL)

// Чужой сервер: нет совпадающего маркера — аудио не отправляется.
FakeWhisper.reset()
setWhisperMarker("/other-model|/server")
transcriber.start(modelPath: "/model", language: "ru")
spin(0.16)
expect(FakeWhisper.count == 0, "Не отправляем аудио чужому серверу")
expect(warmups == 1, "Прогрев не запускается каждый тик")
transcriber.stop()

// Старый маркер без подтверждения безопасного слушателя не принимается,
// даже если модель совпадает и прогрев ещё не завершён.
FakeWhisper.reset()
setWhisperMarker("/model|/server", safe: false)
transcriber.start(modelPath: "/model", language: "ru")
spin(0.16)
expect(FakeWhisper.count == 0, "Старый маркер без подтверждения не получает POST предпросмотра")
expect(warmups == 2, "Без подтверждения запускается фоновый прогрев")
setWhisperMarker("/model|/server")
waitFor("После подтверждения безопасного слушателя preview работает") { FakeWhisper.count == 1 }
transcriber.stop()

// Подтверждение привязано к endpoint: после смены порта старый safe-маркер
// не разрешает POST, пока новый слушатель не подтверждён.
let movedTranscriber = LiveTranscriber(directory: directory,
                                       serverURL: URL(string: "http://127.0.0.1:8798")!,
                                       session: session, interval: 0.04)
FakeWhisper.reset()
setWhisperMarker("/model|/server", endpoint: "127.0.0.1:8799")
movedTranscriber.start(modelPath: "/model", language: "ru")
spin(0.16)
expect(FakeWhisper.count == 0, "Старый safe-маркер другого порта не получает POST предпросмотра")
setWhisperMarker("/model|/server", endpoint: "127.0.0.1:8798")
waitFor("Подтверждённый новый endpoint получает preview") { FakeWhisper.count == 1 }
movedTranscriber.stop()

// Один запрос в полёте, затем повтор только при накоплении нового звука.
setWhisperMarker("/model|/server")
texts.removeAll()
FakeWhisper.reset(delay: 0.25)
transcriber.start(modelPath: "/model", language: "auto")
waitFor("Начался preview-запрос") { FakeWhisper.count == 1 }
spin(0.13)
expect(FakeWhisper.count == 1, "Preview-запросы не выполняются одновременно")
waitFor("Текст пришёл до остановки записи") { texts.count == 1 }
spin(0.12)
expect(FakeWhisper.count == 1, "Повторно не распознаём тот же звук")
FakeWhisper.lock.lock()
let body = String(decoding: FakeWhisper.bodies[0], as: UTF8.self)
FakeWhisper.lock.unlock()
expect(body.contains("\r\n\r\nauto\r\n"), "Язык передаётся в preview")
expect(body.contains("filename=\"preview.wav\""), "Аудио передаётся multipart WAV")
expect(body.contains("name=\"audio_ctx\"\r\n\r\n512\r\n"), "Preview использует короткий контекст")
expect(body.contains("name=\"no_timestamps\"\r\n\r\ntrue\r\n"), "Preview не вычисляет ненужные метки")
FakeWhisper.lock.lock()
let connection = FakeWhisper.requests[0].value(forHTTPHeaderField: "Connection")
FakeWhisper.lock.unlock()
expect(connection == "close", "Отмена preview закрывает HTTP-соединение")
try Data(repeating: 0x34, count: 96_000).write(to: pcmURL)
waitFor("Новый звук запускает следующий запрос") { FakeWhisper.count == 2 }
transcriber.stop()
expect(transcriber.retainedPreviewText.last.isEmpty && transcriber.retainedPreviewText.stable.isEmpty,
       "stop очищает последний текст и буфер стабилизатора предпросмотра")
spin(0.35)
expect(texts.count == 1, "После остановки запоздалый ответ не меняет HUD")

// Новая сессия не наследует счётчик/текст предыдущей; HTTP-ошибка не убивает preview.
FakeWhisper.reset(statuses: [503, 200])
transcriber.start(modelPath: "/model", language: "en")
waitFor("После ошибки предпросмотр возобновился", timeout: 4) { texts.count == 2 }
expect(FakeWhisper.count == 2, "После HTTP-ошибки есть повторная попытка")
transcriber.stop()

FakeWhisper.reset()
try Data(repeating: 0x12, count: 25_600).write(to: pcmURL)
let previousCount = texts.count
transcriber.start(modelPath: "/model", language: "ru")
waitFor("Короткий фрагмент даёт ранний текст") { texts.count == previousCount + 1 }
expect(texts.last == "Используй", "Первый короткий ответ не показывает достроенный конец фразы")
transcriber.stop()

// Нативная запись передаёт PCM напрямую, без опроса файла.
FakeWhisper.reset()
try? fm.removeItem(at: pcmURL)
let memoryCount = texts.count
transcriber.start(modelPath: "/model", language: "auto", vocabulary: ["Cypress", "Playwright"], inMemory: true)
transcriber.append(Data(repeating: 0x12, count: 25_600))
waitFor("Preview из памяти без rec.pcm") { texts.count > memoryCount }
expect(FakeWhisper.bodies.last?.range(of: Data("Cypress, Playwright".utf8)) != nil, "Словарь передаётся в Whisper prompt")
transcriber.stop()
transcriber.append(Data(repeating: 0x12, count: 32_000))
spin(0.08)
expect(FakeWhisper.count == 1, "Поздний PCM после stop игнорируется")

FakeWhisper.reset(responses: ["Начало записи", String(repeating: "повтор ", count: 80),
                               "Начало записи продолжается", "Начало записи продолжается дальше"])
let beforeGlitch = texts.count
transcriber.start(modelPath: "/model", language: "ru", inMemory: true)
transcriber.append(Data(repeating: 0x12, count: 64_000))
waitFor("Первый ответ до дефектной гипотезы") { texts.count > beforeGlitch }
let good = texts.last
transcriber.append(Data(repeating: 0x12, count: 19_200))
waitFor("Ответ с зацикливанием получен") { FakeWhisper.count == 2 }
spin(0.08)
expect(texts.last == good && texts.count == beforeGlitch + 1, "Петля не заменяет последнюю хорошую строку")
transcriber.append(Data(repeating: 0x12, count: 19_200))
waitFor("Восстановление после петли") { FakeWhisper.count == 3 }
spin(0.08)
transcriber.append(Data(repeating: 0x12, count: 19_200))
waitFor("Подтверждённая речь снова растёт") { texts.last == "Начало записи продолжается" }
transcriber.stop()

FakeWhisper.reset()
transcriber.start(modelPath: "/model", language: "ru", inMemory: true)
transcriber.append(Data(repeating: 0x12, count: 25_600))
waitFor("Речь перед паузой") { FakeWhisper.count == 1 }
spin(0.08)
transcriber.append(Data(repeating: 0, count: 19_200))
waitFor("Одно подтверждение хвоста на паузе") { FakeWhisper.count == 2 }
spin(0.08)
transcriber.append(Data(repeating: 0, count: 192_000))
spin(0.12)
expect(FakeWhisper.count == 2, "Длинная тишина не порождает повторные запросы и пунктуацию")
transcriber.stop()

expect(timings.contains { $0.outcome == .published } && timings.contains { $0.outcome == .unchanged }
       && timings.contains { $0.outcome == .failed }, "Диагностика различает публикацию, ожидание подтверждения и ошибку")
expect(timings.allSatisfy { $0.requestMS >= 0 && $0.stabilizationMS >= 0 }, "Метрики длительности неотрицательны")
expect(timings.contains { $0.updateGapMS != nil }, "Интервал между публикациями измеряется отдельно от первого отклика")

// Длинный таймер делает немедленное продолжение проверяемым без гонки на 100 мс.
let immediate = LiveTranscriber(directory: directory, serverURL: URL(string: "http://127.0.0.1:8799")!,
                                session: session, interval: 10)
FakeWhisper.reset(delay: 0.15)
try Data(repeating: 0x12, count: 25_600).write(to: pcmURL)
immediate.start(modelPath: "/model", language: "ru")
waitFor("Первый запрос занят") { FakeWhisper.count == 1 }
try Data(repeating: 0x34, count: 96_000).write(to: pcmURL)
try Data(repeating: 0x56, count: 160_000).write(to: pcmURL)
waitFor("Накопившийся звук отправлен сразу после ответа, до следующего тика") { FakeWhisper.count == 2 }
expect(FakeWhisper.bodies.last?.range(of: LiveTranscriber.wav(pcm: Data(repeating: 0x56, count: 160_000))) != nil,
       "Отправлено самое свежее аудио, промежуточные снимки не стоят в очереди")
spin(0.2)
expect(FakeWhisper.count == 2, "Без нового звука немедленное продолжение не создаёт лишний запрос")
immediate.stop()

FakeWhisper.reset(delay: 0.1)
try Data(repeating: 0x12, count: 25_600).write(to: pcmURL)
immediate.onUpdate = { _ in immediate.stop() }
immediate.start(modelPath: "/model", language: "ru")
waitFor("Запрос перед отменой в callback") { FakeWhisper.count == 1 }
try Data(repeating: 0x34, count: 96_000).write(to: pcmURL)
spin(0.25)
expect(FakeWhisper.count == 1, "Отмена в onUpdate запрещает немедленный следующий запрос")

let failing = LiveTranscriber(directory: directory, serverURL: URL(string: "http://127.0.0.1:8799")!,
                              session: session, interval: 0.01)
FakeWhisper.reset(statuses: Array(repeating: 503, count: 8))
failing.start(modelPath: "/model", language: "ru")
waitFor("Ошибка сервера получена") { FakeWhisper.count == 1 }
spin(0.3)
expect(FakeWhisper.count == 1, "Проверка каждые 10 мс не создаёт поток повторов при HTTP-ошибке")
waitFor("После ограниченной паузы повтор разрешён") { FakeWhisper.count == 2 }
failing.stop()

// Parakeet использует ту же оконную политику, но без HTTP/Whisper-сервера.
let local = LiveTranscriber(directory: directory, serverURL: URL(string: "http://127.0.0.1:1")!, interval: 0.01)
var localRequests: [Data] = []
var localResponses: [(Result<String, Error>) -> Void] = []
var localTexts: [String] = []
var localCancelled = 0
var localWarmups = 0
local.onUpdate = { localTexts.append($0) }
local.onNeedsServer = { localWarmups += 1 }
let localRecognizer: LiveTranscriber.Recognizer = { pcm, completion in
    localRequests.append(pcm)
    localResponses.append(completion)
    return { localCancelled += 1 }
}
local.start(modelPath: "parakeet", language: "auto", inMemory: true, recognizer: localRecognizer)
local.append(Data(repeating: 0x12, count: 25_598))
spin(0.04)
expect(localRequests.isEmpty, "Parakeet ждёт 0.8 с начального PCM")
local.append(Data([0x12, 0x12]))
waitFor("Первый локальный preview") { localRequests.count == 1 }
local.append(Data(repeating: 0x34, count: 256_000))
spin(0.06)
expect(localRequests.count == 1 && localWarmups == 0, "Локальный preview не создаёт очередь или прогрев Whisper")
localResponses[0](.success("Используй Cypress вместо Playwright"))
waitFor("Свежий локальный снимок отправлен сразу после ответа") { localRequests.count == 2 }
expect(localRequests[1] == Data(repeating: 0x34, count: 192_000), "Parakeet получает последние 6 с PCM без WAV-заголовка")
let oldLocalCallback = localResponses[1]
let oldLocalTextCount = localTexts.count
local.stop()
oldLocalCallback(.success("Устаревший ответ"))
spin(0.04)
expect(localTexts.count == oldLocalTextCount && localCancelled == 1, "Остановка отменяет локальный запрос и игнорирует поздний ответ")
local.start(modelPath: "parakeet", language: "auto", inMemory: true, recognizer: localRecognizer)
local.append(Data(repeating: 0x12, count: 25_600))
waitFor("Новая локальная сессия") { localRequests.count == 3 }
localResponses[2](.failure(URLError(.cannotDecodeContentData)))
spin(0.15)
expect(localRequests.count == 3, "Ошибка локальной модели использует backoff, без потока повторов")
waitFor("Локальная модель повторяет запрос после паузы") { localRequests.count == 4 }
local.stop()

// Изолированный pasteboard: общий пользовательский буфер не используется.
let pasteboard = NSPasteboard.withUniqueName()
defer { pasteboard.releaseGlobally() }
pasteboard.setString("До диктовки", forType: .string)
let delivery = DictationPasteboard(pasteboard: pasteboard, restoreDelay: 0.04)
var pasted: [String] = []
delivery.deliver("Итоговый текст", restoreClipboard: true) {
    pasted.append(pasteboard.string(forType: .string) ?? "")
    return true
}
expect(pasted == ["Итоговый текст"], "Буфер заполнен до отправки ⌘V, одна вставка")
spin(0.08)
expect(pasteboard.string(forType: .string) == "До диктовки", "Буфер восстановлен после вставки")
delivery.deliver("Другой текст", restoreClipboard: true) { true }
pasteboard.clearContents()
pasteboard.setString("Пользователь скопировал новое", forType: .string)
spin(0.08)
expect(pasteboard.string(forType: .string) == "Пользователь скопировал новое", "Восстановление не затирает новое копирование")
let notSent = delivery.deliver("Без разрешения", restoreClipboard: true) { false }
expect(!notSent, "Невозможность отправить вставку передаётся в результат HUD")
spin(0.08)
expect(pasteboard.string(forType: .string) == "Без разрешения", "Без Accessibility текст остаётся для ручной вставки")
delivery.deliver("Оставить в буфере", restoreClipboard: false) { true }
spin(0.08)
expect(pasteboard.string(forType: .string) == "Оставить в буфере", "Выключенное восстановление учитывается")

try testPausedPreview()

// C4: Swift hot path проверяет реальный PID слушателя того же loopback
// endpoint; замена слушателя при живом прежнем PID блокирует POST.
do {
    let previousMatcher = Paths.testListenerMatches
    Paths.testListenerMatches = nil
    defer { Paths.testListenerMatches = previousMatcher }
    let listenerScript = directory.appendingPathComponent("c4-listener.py")
    try """
    #!/usr/bin/env python3
    import http.server, json, pathlib, sys, time
    port = int(sys.argv[1])
    control = pathlib.Path(sys.argv[2])
    requests = control / "requests"
    class Handler(http.server.BaseHTTPRequestHandler):
        def log_message(self, *args):
            pass
        def do_GET(self):
            self.send_response(200)
            self.end_headers()
        def do_POST(self):
            length = int(self.headers.get("Content-Length", "0"))
            self.rfile.read(length)
            with requests.open("a") as log:
                log.write("request\\n")
            self.send_response(200)
            self.send_header("Content-Type", "application/json")
            self.end_headers()
            self.wfile.write(json.dumps({"text": "C4 preview"}).encode())
    server = http.server.HTTPServer(("127.0.0.1", port), Handler)
    server.timeout = 0.05
    (control / "ready").write_text("1")
    while not (control / "close").exists():
        server.handle_request()
    server.server_close()
    (control / "socket-closed").write_text("1")
    while not (control / "exit").exists():
        time.sleep(0.05)
    """.write(to: listenerScript, atomically: true, encoding: .utf8)
    try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: listenerScript.path)
    func freeLoopbackPort() -> Int {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        defer { close(fd) }
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        var count = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &address) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { value in
                precondition(bind(fd, value, count) == 0)
                precondition(getsockname(fd, value, &count) == 0)
            }
        }
        return Int(UInt16(bigEndian: address.sin_port))
    }
    func startListener(_ control: URL) throws -> Process {
        try fm.createDirectory(at: control, withIntermediateDirectories: true)
        try? fm.removeItem(at: control.appendingPathComponent("ready"))
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["python3", listenerScript.path, String(port), control.path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        waitFor("Локальный слушатель готов") { fm.fileExists(atPath: control.appendingPathComponent("ready").path) }
        return process
    }
    let port = freeLoopbackPort()
    let serverURL = URL(string: "http://127.0.0.1:\(port)")!
    let controlA = directory.appendingPathComponent("c4-a", isDirectory: true)
    let controlB = directory.appendingPathComponent("c4-b", isDirectory: true)
    let listenerA = try startListener(controlA)
    defer {
        try? Data().write(to: controlA.appendingPathComponent("exit"))
        if listenerA.isRunning { listenerA.terminate() }
    }
    let realDirectory = directory.appendingPathComponent("c4-real", isDirectory: true)
    try fm.createDirectory(at: realDirectory, withIntermediateDirectories: true)
    try "/c4-model|/server".write(to: realDirectory.appendingPathComponent("whisper-server.model"),
                                 atomically: true, encoding: .utf8)
    try "/c4-model|\(listenerA.processIdentifier)|127.0.0.1:\(port)".write(
        to: realDirectory.appendingPathComponent("whisper-server.safe"), atomically: true, encoding: .utf8)
    try Data(repeating: 0x12, count: 64_000).write(to: realDirectory.appendingPathComponent("rec.pcm"))
    let real = LiveTranscriber(directory: realDirectory, serverURL: serverURL, interval: 0.04)
    var realTexts: [String] = []
    real.onUpdate = { realTexts.append($0) }
    expect(Paths.whisperServerListenerMatches(serverURL: serverURL,
                                              pid: Int32(listenerA.processIdentifier)),
           "lsof подтверждает живой PID слушателя endpoint")
    real.start(modelPath: "/c4-model", language: "ru")
    waitFor("Штатный preview идёт на подтверждённый endpoint") {
        fm.fileExists(atPath: controlA.appendingPathComponent("requests").path) && !realTexts.isEmpty
    }
    real.stop()

    try Data().write(to: controlA.appendingPathComponent("close"))
    waitFor("Прежний слушатель освободил сокет") {
        fm.fileExists(atPath: controlA.appendingPathComponent("socket-closed").path)
    }
    expect(listenerA.isRunning, "Прежний PID остаётся живым после освобождения сокета")
    expect(!Paths.whisperServerListenerMatches(serverURL: serverURL,
                                               pid: Int32(listenerA.processIdentifier)),
           "Живой прежний PID без сокета не считается слушателем")
    let listenerB = try startListener(controlB)
    defer {
        try? Data().write(to: controlB.appendingPathComponent("exit"))
        if listenerB.isRunning { listenerB.terminate() }
    }
    expect(Paths.whisperServerListenerMatches(serverURL: serverURL,
                                              pid: Int32(listenerB.processIdentifier)),
           "Новый PID слушателя того же endpoint подтверждён")
    let beforeB = fm.fileExists(atPath: controlB.appendingPathComponent("requests").path)
    let realOld = LiveTranscriber(directory: realDirectory, serverURL: serverURL, interval: 0.04)
    var oldTexts: [String] = []
    realOld.onUpdate = { oldTexts.append($0) }
    realOld.start(modelPath: "/c4-model", language: "ru")
    spin(0.25)
    expect(oldTexts.isEmpty && !beforeB, "Старый safe-маркер не отправляет POST новому слушателю")
    realOld.stop()

    let pidB = Int32(listenerB.processIdentifier)
    try "/c4-model|\(pidB)|127.0.0.1:\(port)".write(
        to: realDirectory.appendingPathComponent("whisper-server.safe"), atomically: true, encoding: .utf8)
    let realNew = LiveTranscriber(directory: realDirectory, serverURL: serverURL, interval: 0.04)
    var newTexts: [String] = []
    realNew.onUpdate = { newTexts.append($0) }
    realNew.start(modelPath: "/c4-model", language: "ru")
    waitFor("После подтверждения нового слушателя preview работает") {
        fm.fileExists(atPath: controlB.appendingPathComponent("requests").path) && !newTexts.isEmpty
    }
    realNew.stop()
    try? Data().write(to: controlB.appendingPathComponent("close"))
    waitFor("Новый слушатель освободил сокет") {
        fm.fileExists(atPath: controlB.appendingPathComponent("socket-closed").path)
    }
    try? Data().write(to: controlA.appendingPathComponent("exit"))
    listenerA.waitUntilExit()
    try? Data().write(to: controlB.appendingPathComponent("exit"))
    listenerB.waitUntilExit()
}
print("OK: \(checks) проверок live preview, состояний и размещения HUD")

// Настоящий Parakeet: отдельные файлы модели/синтетического PCM задаются явно.
// Микрофон, глобальный буфер и пользовательские AI-профили не используются.
if let input = ProcessInfo.processInfo.environment["RUNVOICE_TEST_PCM"],
   let helperPath = ProcessInfo.processInfo.environment["RUNVOICE_TEST_PARAKEET_HELPER"],
   let modelPath = ProcessInfo.processInfo.environment["RUNVOICE_TEST_PARAKEET_MODELS"] {
    let inputPCM = try Data(contentsOf: URL(fileURLWithPath: input))
    let fullWAV = directory.appendingPathComponent("full-parakeet.wav")
    try LiveTranscriber.wav(pcm: inputPCM).write(to: fullWAV)
    let client = FluidSpeechClient(makeWorker: { _ in
        ASRProcess(executable: URL(fileURLWithPath: helperPath), directory: URL(fileURLWithPath: modelPath))
    }, isInstalled: { _ in true })
    let local = LiveTranscriber(directory: directory, serverURL: URL(string: "http://127.0.0.1:1")!)
    let language = ProcessInfo.processInfo.environment["RUNVOICE_TEST_LANGUAGE"] ?? "auto"
    let model = FluidModel(rawValue: ProcessInfo.processInfo.environment["RUNVOICE_TEST_FLUID_MODEL"] ?? "") ?? .parakeet
    let stream = ProcessInfo.processInfo.environment["RUNVOICE_TEST_STREAM"] == "1"
    var updates: [String] = []
    var measurements: [LiveTranscriber.Timing] = []
    var firstTextMS: Int?
    let warmupStarted = ProcessInfo.processInfo.systemUptime
    client.warmUp(model: model)
    let readyDeadline = Date().addingTimeInterval(120)
    while !client.ready && client.healthy, Date() < readyDeadline { spin(0.05) }
    expect(client.ready, "Фоновый прогрев Parakeet завершён до начала диктовки")
    let warmupMS = Int((ProcessInfo.processInfo.systemUptime - warmupStarted) * 1000)
    let started = ProcessInfo.processInfo.systemUptime
    local.onUpdate = { text in
        updates.append(text)
        if firstTextMS == nil { firstTextMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1000) }
    }
    local.onTiming = { measurements.append($0) }
    client.start(model: model, language: language)
    local.start(modelPath: model.rawValue, language: language, inMemory: true,
                recognizer: { pcm, completion in client.preview(pcm, completion: completion) })
    if stream {
        for offset in stride(from: 0, to: inputPCM.count, by: 1600) {
            local.append(inputPCM.subdata(in: offset..<min(offset + 1600, inputPCM.count)))
            spin(0.05)
        }
    } else {
        local.append(inputPCM)
        let deadline = Date().addingTimeInterval(30)
        while updates.isEmpty, Date() < deadline { spin(0.05) }
    }
    local.stop()
    let stopped = ProcessInfo.processInfo.systemUptime
    var completed = false
    var finalText: String?
    client.finish(audio: fullWAV) { finalText = $0; completed = true }
    let deadline = Date().addingTimeInterval(300)
    while !completed, Date() < deadline { spin(0.05) }
    expect(completed && !(finalText ?? "").isEmpty, "Настоящий Parakeet распознаёт полный WAV")
    expect(!updates.isEmpty, "Настоящий Parakeet публикует текст до завершения записи")
    if let expected = ProcessInfo.processInfo.environment["RUNVOICE_TEST_EXPECT_SUFFIX"] {
        expect(finalText?.localizedCaseInsensitiveContains(expected) == true, "Финальный Parakeet содержит контрольную фразу")
    }
    let finalMS = Int((ProcessInfo.processInfo.systemUptime - stopped) * 1000)
    let gaps = measurements.compactMap(\.updateGapMS).sorted()
    let requestTimes = measurements.map(\.requestMS).sorted()
    let metrics: [String: Any] = ["first_text_ms": firstTextMS ?? -1, "updates": updates.count, "warmup_ms": warmupMS,
        "requests": measurements.count, "median_gap_ms": gaps.isEmpty ? -1 : gaps[gaps.count / 2],
        "max_gap_ms": gaps.last ?? -1, "median_request_ms": requestTimes.isEmpty ? -1 : requestTimes[requestTimes.count / 2],
        "final_ms": finalMS, "audio_seconds": Double(inputPCM.count) / 32000]
    let metricsJSON = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
    print("Parakeet timings [\(model.rawValue)]: " + String(decoding: metricsJSON, as: UTF8.self))
    if ProcessInfo.processInfo.environment["RUNVOICE_TEST_TRACE"] == "1" {
        let trace = ["preview": updates.joined(separator: "\n"), "final": finalText ?? ""]
        let url = URL(fileURLWithPath: input).deletingPathExtension().appendingPathExtension("parakeet.json")
        try JSONSerialization.data(withJSONObject: trace, options: [.prettyPrinted, .sortedKeys]).write(to: url)
    }
    client.unload()
}

// Необязательная интеграция с отдельным настоящим whisper-server и синтетической речью.
if let input = ProcessInfo.processInfo.environment["RUNVOICE_TEST_PCM"],
   let address = ProcessInfo.processInfo.environment["RUNVOICE_TEST_SERVER"],
   let url = URL(string: address) {
    let inputPCM = try Data(contentsOf: URL(fileURLWithPath: input))
    let streaming = ProcessInfo.processInfo.environment["RUNVOICE_TEST_STREAM"] == "1"
    try (streaming ? Data() : inputPCM).write(to: pcmURL)
    setWhisperMarker("/integration-model|test-server",
                     endpoint: "\(url.host ?? ""):\(url.port ?? -1)")
    let live = LiveTranscriber(directory: directory, serverURL: url)
    var transcript: String?
    var firstResult: (text: String, milliseconds: Int)?
    let expected = ProcessInfo.processInfo.environment["RUNVOICE_TEST_EXPECT"]
    let expectedSuffix = ProcessInfo.processInfo.environment["RUNVOICE_TEST_EXPECT_SUFFIX"]
    var trace: [String] = []
    var updateTimes: [Int] = []
    var requestTimings: [LiveTranscriber.Timing] = []
    let started = ProcessInfo.processInfo.systemUptime
    var feeder: Timer?
    let file = streaming ? try FileHandle(forWritingTo: pcmURL) : nil
    defer { feeder?.invalidate(); try? file?.close() }
    if streaming {
        var offset = 0
        // Микрофон продолжает отдавать маленькие пакеты тишины во время паузы.
        // Один большой скачок файла не воспроизводит подтверждение хвоста.
        let audioWithPause = inputPCM + Data(repeating: 0, count: 64_000)
        feeder = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { _ in
            guard offset < audioWithPause.count else {
                feeder?.invalidate()
                return
            }
            let end = min(audioWithPause.count, offset + 1600)
            try? file?.write(contentsOf: audioWithPause.subdata(in: offset..<end))
            offset = end
        }
    }
    live.onUpdate = {
        trace.append($0)
        updateTimes.append(Int((ProcessInfo.processInfo.systemUptime - started) * 1000))
        transcript = $0
        if firstResult == nil { firstResult = ($0, Int((ProcessInfo.processInfo.systemUptime - started) * 1000)) }
    }
    live.onTiming = { requestTimings.append($0) }
    live.start(modelPath: "/integration-model",
               language: ProcessInfo.processInfo.environment["RUNVOICE_TEST_LANGUAGE"] ?? "en",
               vocabulary: (ProcessInfo.processInfo.environment["RUNVOICE_TEST_VOCAB"] ?? "").components(separatedBy: ","))
    let end = Date().addingTimeInterval(max(35, Double(inputPCM.count) / 32_000 + 12))
    func words(_ text: String) -> [String] {
        text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init)
    }
    func complete() -> Bool {
        guard let transcript else { return false }
        if let expectedSuffix { return Array(words(transcript).suffix(words(expectedSuffix).count)) == words(expectedSuffix) }
        return expected.map { words($0) == words(transcript) } ?? true
    }
    while !complete(), Date() < end { spin(0.05) }
    live.stop()
    feeder?.invalidate()
    if ProcessInfo.processInfo.environment["RUNVOICE_TEST_TIMINGS"] == "1" {
        let gaps = zip(updateTimes, updateTimes.dropFirst()).map { $1 - $0 }.sorted()
        let requests = requestTimings.map(\.requestMS).sorted()
        let metrics: [String: Any] = [
            "audio_seconds": Double(inputPCM.count) / 32_000,
            "first_ms": updateTimes.first ?? 0, "updates": updateTimes.count,
            "gap_median_ms": gaps.isEmpty ? 0 : gaps[gaps.count / 2],
            "gap_p95_ms": gaps.isEmpty ? 0 : gaps[Int(Double(gaps.count - 1) * 0.95)],
            "gap_max_ms": gaps.last ?? 0, "requests": requests.count,
            "request_median_ms": requests.isEmpty ? 0 : requests[requests.count / 2],
            "failed_requests": requestTimings.filter { $0.outcome == .failed }.count,
        ]
        let data = try JSONSerialization.data(withJSONObject: metrics, options: [.sortedKeys])
        FileHandle.standardOutput.write(Data("Whisper preview timings: ".utf8) + data + Data([10]))
    }
    if ProcessInfo.processInfo.environment["RUNVOICE_TEST_TRACE"] == "1",
       let data = try? JSONEncoder().encode(trace) {
        FileHandle.standardOutput.write(Data("Preview trace: ".utf8) + data + Data([10]))
    }
    expect(transcript?.isEmpty == false, "Реальный Whisper вернул предварительный текст до остановки")
    expect(complete(), "Полный фрагмент распознан без потери слов")
    print("Whisper integration OK: first=\(firstResult!.milliseconds) ms, first text=\(firstResult!.text), complete=\(transcript!)")
}
