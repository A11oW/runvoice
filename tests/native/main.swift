import Foundation
import AVFoundation
import Darwin

var checks = 0
func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}
func spin() { RunLoop.main.run(until: Date().addingTimeInterval(0.1)) }

if ProcessInfo.processInfo.environment["RUNVOICE_LOG_TEST_ENSURE"] == "1",
   let path = ProcessInfo.processInfo.environment["RUNVOICE_LOG_TEST_PATH"] {
    Log.ensureFile(at: URL(fileURLWithPath: path))
    exit(0)
}

if let count = ProcessInfo.processInfo.environment["RUNVOICE_LOG_TEST_WRITER"].flatMap(Int.init),
   let path = ProcessInfo.processInfo.environment["RUNVOICE_LOG_TEST_PATH"] {
    let env = ProcessInfo.processInfo.environment
    let url = URL(fileURLWithPath: path)
    let size = Int(env["RUNVOICE_LOG_TEST_SIZE"] ?? "0") ?? 0
    let payload = size > 0 ? String(repeating: "x", count: size) : ""
    let id = env["RUNVOICE_LOG_TEST_ID"] ?? "0"
    for index in 0..<count {
        Log.write("helper-\(id)-\(index) \(payload)", to: url)
    }
    exit(0)
}

testDictationKeyPolicy()
testEscapeToCancel()
testSpaceToPause()

func tonePCM(_ frequency: Double, count: Int = AudioSpectrumAnalyzer.frameSize) -> Data {
    var data = Data()
    for index in 0..<count {
        var sample = Int16(sin(2 * Double.pi * frequency * Double(index) / 16_000) * 20_000).littleEndian
        withUnsafeBytes(of: &sample) { data.append(contentsOf: $0) }
    }
    return data
}
func peakBand(_ levels: [CGFloat]) -> Int { levels.indices.max { levels[$0] < levels[$1] }! }
let spectrumAnalyzer = AudioSpectrumAnalyzer()
let lowPCM = tonePCM(250)
let lowSpectrum = spectrumAnalyzer.consume(lowPCM)!
let highPCM = tonePCM(2000)
let highSpectrum = spectrumAnalyzer.consume(highPCM)!
expect(lowSpectrum.count == 18 && highSpectrum.count == 18, "Спектр содержит 18 фиксированных частотных полос")
expect(lowSpectrum.allSatisfy { $0.isFinite && (0...1).contains($0) }, "Диапазон амплитуд спектра")
expect(peakBand(lowSpectrum) < 7 && peakBand(highSpectrum) > 10, "Частота меняет высоту нужной полосы, а не сдвигает историю")
expect(lowSpectrum.max()! > 0.6 && highSpectrum.max()! > 0.6, "Спектр реагирует на реальный PCM")
let silencePCM = Data(repeating: 0, count: AudioSpectrumAnalyzer.frameSize * 2)
expect(spectrumAnalyzer.consume(silencePCM)!.allSatisfy { $0 == 0 }, "Тишина сразу заменяет прошлый спектр")
let packetized = AudioSpectrumAnalyzer()
var packetSpectrum: [CGFloat]?
for offset in stride(from: 0, to: lowPCM.count, by: 128) {
    packetSpectrum = packetized.consume(lowPCM.subdata(in: offset..<min(offset + 128, lowPCM.count))) ?? packetSpectrum
}
expect(zip(packetSpectrum!, lowSpectrum).allSatisfy { abs($0 - $1) < 0.00001 }, "Разбиение PCM на пакеты не меняет спектр")
let latestSpectrum = spectrumAnalyzer.consume(lowPCM + highPCM)!
expect(peakBand(latestSpectrum) == peakBand(highSpectrum), "Из большого пакета показывается последний полный кадр")
let incomplete = AudioSpectrumAnalyzer()
expect(incomplete.consume(lowPCM.prefix(512)) == nil, "Неполный кадр не публикуется")
incomplete.reset()
expect(incomplete.consume(silencePCM)!.allSatisfy { $0 == 0 }, "Сброс не переносит PCM предыдущей сессии")

let terms = SpeechVocabulary.normalize([" Cypress ", "cypress", "Playwright\nGitHub Actions", "", "Кириллица"])
expect(terms == ["Cypress", "Playwright", "GitHub Actions", "Кириллица"], "Нормализация и дедупликация словаря")
expect(SpeechVocabulary.normalize((0..<100).map { "word\($0)" }).count == 64, "Ограничение размера словаря")
expect(SpeechVocabulary.prompt(Array(repeating: String(repeating: "я", count: 79), count: 100)).utf8.count <= 800, "Лимит UTF-8")
let legacy = try JSONDecoder().decode(Settings.self, from: Data("{}".utf8))
let fresh = Settings()
expect(fresh.providers.isEmpty && fresh.dictationProviderID == nil && fresh.improveProviderID == nil,
       "Новые настройки не создают AI-профилей")
expect(legacy.providers.isEmpty && !legacy.improveEnabled,
       "Старый JSON без baseURL не создаёт профиль и выключает улучшение")
let legacyDirect = try JSONDecoder().decode(Settings.self,
    from: Data("{\"provider\":\"deepseek\",\"model\":\"legacy-model\",\"baseURL\":\"https://api.example.com/v1\",\"processingMode\":\"direct\"}".utf8))
expect(legacyDirect.providers.count == 1,
       "Старый профиль с baseURL мигрирует в один профиль")
expect(legacyDirect.providers.first?.kind == .openai && legacyDirect.providers.first?.model == "legacy-model",
       "Старый direct-профиль становится OpenAI-совместимым с прежней моделью")
expect(legacyDirect.dictationProviderID == legacyDirect.providers.first?.id
       && legacyDirect.improveProviderID == legacyDirect.providers.first?.id,
       "Мигрированный профиль выбран для диктовки и улучшения")
let encodedProvider = try JSONEncoder().encode(legacyDirect)
let encodedProviderJSON = (try? JSONSerialization.jsonObject(with: encodedProvider)) as? [String: Any]
let encodedProviders = encodedProviderJSON?["providers"] as? [[String: Any]]
expect(encodedProviders?.first?["providerID"] == nil,
       "Поле providerID больше не пишется в settings.json")
expect(encodedProviders?.first?["kind"] as? String == "openai",
       "Тип профиля сохраняется как openai")
expect(WhisperModelCatalog.models.count == 17, "Каталог содержит базовые и экспериментальные RU/EN-варианты Whisper")
expect(Set(WhisperModelCatalog.models.map(\.id)).count == WhisperModelCatalog.models.count, "Варианты Whisper не дублируются")
expect(["tiny", "base", "small", "medium", "large-v2", "large-v3", "large-v3-turbo-q5_0", "large-v3-turbo-q8_0"].allSatisfy { id in
    WhisperModelCatalog.models.contains { $0.id == id }
}, "Базовые семейства и варианты качества доступны для скачивания")
expect(WhisperModelCatalog.models.allSatisfy { $0.url.scheme == "https" && $0.sha256.count == 64 && !$0.id.contains(".en") },
       "Каталог использует HTTPS, SHA-256 и мультиязычные модели")
let experimentalModels = WhisperModelCatalog.models.filter(\.experimental)
let experimentalFiles = experimentalModels.map {
    WhisperModelFile(path: "/test/\($0.fileName)", fileName: $0.fileName, sizeBytes: $0.sizeBytes, isManaged: false)
}
expect(experimentalModels.count == 2 && WhisperModelStore.autoSelect(from: experimentalFiles) == nil,
       "Экспериментальная модель не выбирается автоматически даже при отсутствии остальных")
let ordinaryFile = WhisperModelFile(path: "/test/ggml-small.bin", fileName: "ggml-small.bin", sizeBytes: 487601967, isManaged: false)
expect(WhisperModelStore.autoSelect(from: experimentalFiles + [ordinaryFile]) == ordinaryFile,
       "Донастройка Turbo не вытесняет обычную модель при автовыборе")
expect(experimentalModels.allSatisfy { model in
    WhisperModelFile(path: "/test/\(model.url.lastPathComponent)", fileName: model.url.lastPathComponent,
                     sizeBytes: model.sizeBytes, isManaged: false).catalogModel?.experimental == true
}, "Экспериментальность сохраняется при импорте исходного имени GGML-экспорта")
if ProcessInfo.processInfo.environment["RUNVOICE_TEST_DOWNLOAD_WHISPER"] == "1" {
    let model = WhisperModelCatalog.models.first { $0.id == "tiny-q5_1" }!
    let downloader = ModelDownloader(model: model)
    var downloadResult: Result<URL, Error>?
    downloader.onFinish = { downloadResult = $0 }
    downloader.start()
    let deadline = Date().addingTimeInterval(180)
    while downloadResult == nil, Date() < deadline { spin() }
    if downloadResult == nil { downloader.cancel() }
    expect(downloadResult != nil, "Реальная загрузка Whisper завершена")
    let url = try downloadResult!.get()
    expect(WhisperModelStore.isWhisperModel(at: url), "Реальный квантованный Whisper скачан с успешной проверкой SHA-256")
}
expect(legacy.recognitionTechnology == .whisper && legacy.speechVocabulary.isEmpty, "Миграция не переключает технологию")
expect(legacy.microphoneUID.isEmpty, "Микрофон старого формата мигрирует по имени")
expect(legacy.previewEnabled && legacy.previewLineCount == 3, "Старые настройки получают включённый preview на 3 строки")
expect(!legacy.stopRecordingOnEnter && !Settings().stopRecordingOnEnter, "Завершение по Enter выключено в новых и старых настройках")
expect(!legacy.cancelRecordingOnEscape && !Settings().cancelRecordingOnEscape, "Отмена по Esc выключена в новых и старых настройках")
expect(legacy.pauseRecordingOnSpace && Settings().pauseRecordingOnSpace, "Пауза по пробелу включена в новых и старых настройках")
let disabledSpace = try JSONDecoder().decode(Settings.self, from: Data("{\"pauseRecordingOnSpace\":false}".utf8))
expect(!disabledSpace.pauseRecordingOnSpace, "Отключение паузы загружается из настроек")
let spaceRoundTrip = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(disabledSpace))
expect(!spaceRoundTrip.pauseRecordingOnSpace, "Отключение паузы сохраняется при повторном чтении")
let enabledEnter = try JSONDecoder().decode(Settings.self, from: Data("{\"stopRecordingOnEnter\":true}".utf8))
expect(enabledEnter.stopRecordingOnEnter, "Включение Enter загружается из настроек")
let enterRoundTrip = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(enabledEnter))
expect(enterRoundTrip.stopRecordingOnEnter, "Выбор Enter сохраняется при повторном чтении")
let disabledPreview = try JSONDecoder().decode(Settings.self, from: Data("{\"previewEnabled\":false,\"previewLineCount\":10}".utf8))
expect(!disabledPreview.showsRecognitionPreview && disabledPreview.previewLineCount == 10, "Отключение preview не сбрасывает число строк")
let lowPreview = try JSONDecoder().decode(Settings.self, from: Data("{\"previewLineCount\":0}".utf8))
let highPreview = try JSONDecoder().decode(Settings.self, from: Data("{\"previewLineCount\":100}".utf8))
expect(lowPreview.previewLineCount == 1 && highPreview.previewLineCount == 10, "Число строк ограничено 1–10 при загрузке")
let unknown = try JSONDecoder().decode(Settings.self, from: Data("{\"recognitionEngine\":\"unknown\"}".utf8))
expect(unknown.recognitionTechnology == .whisper, "Неизвестный движок использует Whisper")
let legacyNemotron = try JSONDecoder().decode(Settings.self, from: Data("{\"recognitionEngine\":\"nemotron\",\"language\":\"auto\",\"whisperModelPath\":\"/models/whisper.bin\",\"speechVocabulary\":[\"Cypress\"]}".utf8))
expect(legacyNemotron.recognitionTechnology == .fluidAudio && legacyNemotron.fluidModel == .nemotron,
       "Выбор Nemotron преобразуется в FluidAudio без смены модели")
expect(legacyNemotron.language == "auto" && legacyNemotron.whisperModelPath == "/models/whisper.bin" && legacyNemotron.speechVocabulary == ["Cypress"],
       "Миграция технологии сохраняет язык, резервную модель и словарь")
let parakeetSettings = try JSONDecoder().decode(Settings.self, from: Data("{\"recognitionTechnology\":\"fluidaudio\",\"fluidModel\":\"parakeet-tdt-v3\"}".utf8))
expect(parakeetSettings.recognitionTechnology == .fluidAudio && parakeetSettings.fluidModel == .parakeet, "Parakeet загружается как модель FluidAudio")
let encodedSelection = try JSONSerialization.jsonObject(with: JSONEncoder().encode(parakeetSettings)) as! [String: Any]
expect(encodedSelection["recognitionEngine"] == nil && encodedSelection["fluidModel"] as? String == "parakeet-tdt-v3",
       "Сохранение разделяет технологию и модель, поле прежнего формата отсутствует")
let invalidSelection = try JSONDecoder().decode(Settings.self, from: Data("{\"recognitionTechnology\":\"unknown\",\"fluidModel\":\"unknown\",\"recognitionEngine\":\"nemotron\"}".utf8))
expect(invalidSelection.recognitionTechnology == .whisper && invalidSelection.fluidModel == .nemotron,
       "Неизвестные значения безопасны; явный новый формат приоритетнее прежнего")
let ignoredLegacy = try JSONDecoder().decode(Settings.self, from: Data("{\"recognitionTechnology\":\"fluidaudio\",\"fluidModel\":\"parakeet-tdt-v3\",\"recognitionEngine\":123}".utf8))
expect(ignoredLegacy.fluidModel == .parakeet, "Поле прежнего формата не читается при явной новой технологии")
var rememberedSelection = parakeetSettings
rememberedSelection.recognitionTechnology = .whisper
let rememberedRoundTrip = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(rememberedSelection))
expect(rememberedRoundTrip.fluidModel == .parakeet, "Выбор Whisper не теряет модель FluidAudio")
expect(FluidModel.parakeet.finishDeadline > FluidModel.nemotron.finishDeadline, "Полная запись Parakeet не ограничена коротким таймаутом потокового хвоста")
var settings = legacy
settings.recognitionTechnology = .fluidAudio; settings.speechVocabulary = terms
settings.microphoneUID = "stable-input-uid"
settings.previewEnabled = false
settings.previewLineCount = 7
let roundTrip = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(settings))
expect(roundTrip == settings, "Сохранение новых настроек")
let legacyHUD = try JSONDecoder().decode(Settings.self, from: Data("{\"showHUD\":false,\"stopRecordingOnEnter\":true,\"cancelRecordingOnEscape\":true,\"language\":\"auto\",\"speechVocabulary\":[\"Cypress\",\"GitHub Actions\"]}".utf8))
expect(legacyHUD.showsRecognitionPreview, "Старая настройка отключения HUD больше не скрывает preview")
let migrated = try JSONSerialization.jsonObject(with: JSONEncoder().encode(legacyHUD)) as! [String: Any]
expect(migrated["showHUD"] == nil, "Удалённая настройка не возвращается при сохранении")
let migratedSettings = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(legacyHUD))
expect(migratedSettings == legacyHUD && migratedSettings.cancelRecordingOnEscape && migratedSettings.stopRecordingOnEnter,
       "Миграция сохраняет Enter, Esc, язык и словарь")
let bulkTerms = try SpeechVocabulary.validate(SpeechVocabulary.splitList(" Cypress, cypress\nGitHub Actions\r\nPlaywright, ")).get()
expect(bulkTerms == ["Cypress", "GitHub Actions", "Playwright"], "Массовый ввод сохраняет фразы, порядок и первое написание")
expect((try? SpeechVocabulary.validate([String(repeating: "я", count: 81)]).get()) == nil, "Длинный термин отклоняется без обрезки")
expect((try? SpeechVocabulary.validate((0..<65).map { "term\($0)" }).get()) == nil, "Переполнение словаря отклоняется целиком")

let inputA = AudioInputDevice(id: 11, uid: "builtin", name: "Микрофон MacBook Pro", hardwareName: "MacBook Pro Microphone")
let inputB = AudioInputDevice(id: 22, uid: "usb", name: "USB Microphone", hardwareName: "USB Microphone")
expect(AudioInputDevice.match(name: inputA.name, uid: "", in: [inputA, inputB]) == inputA, "Локализованное имя связывается с UID")
expect(AudioInputDevice.match(name: inputA.hardwareName, uid: "", in: [inputA]) == inputA, "Прежнее имя Core Audio поддерживается")
expect(AudioInputDevice.match(name: "Другое имя", uid: "builtin", in: [inputA]) == inputA, "Смена языка не меняет выбранное устройство")
expect(AudioInputDevice.match(name: inputA.name, uid: "removed", in: [inputA, inputB]) == nil, "Пропавший UID не заменяется другим микрофоном")
expect(NativeAudioRecorder.configurationAction(devicePresent: true, formatMatches: true, running: true) == .ignore, "Служебное уведомление не отменяет работающий capture")
expect(NativeAudioRecorder.configurationAction(devicePresent: true, formatMatches: true, running: false) == .resume, "Остановленный engine с тем же форматом возобновляется")
expect(NativeAudioRecorder.configurationAction(devicePresent: false, formatMatches: true, running: true) == .fail, "Отключение устройства — реальная ошибка")
expect(NativeAudioRecorder.configurationAction(devicePresent: true, formatMatches: false, running: false) == .fail, "Смена формата требует нового converter")

let directory = FileManager.default.temporaryDirectory.appendingPathComponent("runvoice-native-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: directory) }
let source = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 48_000, channels: 2, interleaved: false)!
let target = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
let converter = AVAudioConverter(from: source, to: target)!
converter.downmix = true
var chunks = Data()
var levels: [CGFloat] = []
var failures = 0
let url = directory.appendingPathComponent("capture.wav")
let sink = try PCMSink(url: url, converter: converter, output: target,
                       onAudio: { chunks.append($0) }, onLevel: { levels.append($0) }, onFailure: { _ in failures += 1 })
var offset = 0
while offset < 96_000 {
    let count = min(1024, 96_000 - offset)
    let buffer = AVAudioPCMBuffer(pcmFormat: source, frameCapacity: AVAudioFrameCount(count))!
    buffer.frameLength = AVAudioFrameCount(count)
    for channel in 0..<2 {
        for i in 0..<count {
            buffer.floatChannelData![channel][i] = sin(Float(offset + i) * 2 * .pi * 440 / 48_000) * 0.5
        }
    }
    sink.consume(buffer)
    offset += count
}
let recording = try sink.finish()
spin()
let wav = try Data(contentsOf: url)
func u32(_ offset: Int) -> UInt32 { wav.subdata(in: offset..<(offset+4)).withUnsafeBytes { $0.loadUnaligned(as: UInt32.self).littleEndian } }
expect(abs(Int(recording.frames) - 32_000) <= 64, "Ресемплинг 48k stereo → 16k mono сохраняет длительность")
expect(u32(24) == 16_000 && u32(28) == 32_000, "Корректный WAV-формат")
expect(Int(u32(4)) + 8 == wav.count && Int(u32(40)) + 44 == wav.count, "Заголовок финализирован после stop")
expect(Data(wav.dropFirst(44)) == chunks, "ASR получает тот же PCM, что резервная запись")
expect(!levels.isEmpty && levels.allSatisfy { (0...1).contains($0) }, "Уровень из того же аудиопотока")
expect(failures == 0, "Конвертация не теряет буферы")
let permissions = try FileManager.default.attributesOfItem(atPath: url.path)[.posixPermissions] as? NSNumber
expect(permissions?.intValue == 0o600, "Приватная аудиозапись")
expect(NativeAudioRecorder.device(named: "Runvoice nonexistent device 79463") == nil, "Пропавший микрофон не заменяется системным")
let failedURL = directory.appendingPathComponent("failed.wav")
let failed = try PCMSink(url: failedURL, converter: AVAudioConverter(from: source, to: target)!, output: target,
                        onAudio: nil, onLevel: nil, onFailure: nil)
failed.fail(NativeAudioRecorder.Failure.overflow)
do { _ = try failed.finish(); fatalError("Повреждённая запись не должна передаваться ASR") } catch { checks += 1 }
expect(!FileManager.default.fileExists(atPath: failedURL.path), "Ошибка очереди удаляет повреждённый WAV")

// Отдельный настоящий процесс имитирует обрыв/задержку IPC, без модели и сети.
let helper = directory.appendingPathComponent("fake-asr")
try """
#!/usr/bin/env python3
import sys, json
def emit(value):
    print('RUNVOICE_ASR ' + json.dumps(value), flush=True)
print('SDK diagnostic line', flush=True)
emit({'event': 'ready'})
language = ''
for line in sys.stdin:
    c = json.loads(line)
    if c['action'] == 'start':
        language = c['language']
    if c['action'] == 'audio':
        if language == 'crash':
            sys.exit(2)
        emit({'event': 'partial', 'id': 'stale-generation', 'text': 'OLD'})
        emit({'event': 'partial', 'id': c['id'], 'text': 'Cypress'})
    if c['action'] == 'finish' and language != 'timeout':
        emit({'event': 'final', 'id': c['id'], 'text': 'Используй Cypress'})
    if c['action'] == 'preview':
        import time
        time.sleep(0.05)
        emit({'event': 'preview', 'id': c['id'], 'request': 'stale-request', 'text': 'OLD'})
        emit({'event': 'preview', 'id': c['id'], 'request': c['request'], 'text': 'Parakeet preview'})
    if c['action'] == 'transcribe':
        assert sys.argv[3] in ['parakeet-tdt-v3', 'parakeet-ultra', 'parakeet-redux', 'phonon-2.5']
        assert c['path'].endswith('.wav')
        emit({'event': 'final', 'id': c['id'], 'text': 'Parakeet full recording'})
""".write(to: helper, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)
var createdModels: [FluidModel] = []
let client = FluidSpeechClient(makeWorker: { model in
    createdModels.append(model)
    return ASRProcess(executable: helper, directory: directory)
}, isInstalled: { _ in true }, finishDeadline: 0.4)
func waitUntil(_ condition: () -> Bool) {
    let deadline = Date().addingTimeInterval(3)
    while !condition(), Date() < deadline { spin() }
    expect(condition(), "IPC завершает запрос вовремя")
}
var partials: [String] = []
var failureCount = 0
client.onPartial = { partials.append($0) }
client.onFailure = { failureCount += 1 }
client.start(language: "ru", vocabulary: ["Cypress"])
client.append(Data([0, 0]))
waitUntil { !partials.isEmpty }
expect(partials == ["Cypress"], "Диагностика и partial от старой сессии игнорируются")
var final: String?
client.finish { final = $0 }
waitUntil { final != nil }
expect(final == "Используй Cypress", "IPC возвращает полный финальный текст")
client.start(language: "timeout")
var timeoutReturned = false
client.finish { expect($0 == nil, "Таймаут требует полного резервного ASR"); timeoutReturned = true }
waitUntil { timeoutReturned }
expect(!client.healthy && failureCount == 1, "Таймаут выгружает зависший процесс")
client.start(language: "crash")
client.append(Data([0, 0]))
waitUntil { failureCount == 2 }
var fallbackReturned = false
client.finish { expect($0 == nil, "Падение помощника требует полного резервного ASR"); fallbackReturned = true }
expect(fallbackReturned, "Падение не задерживает финализацию")
client.start(language: "ru")
expect(client.healthy, "Следующая диктовка запускает новый процесс")
client.cancel()
client.unload()
client.start(model: .parakeet, language: "auto")
var parakeetPreview: String?
_ = client.preview(Data([1, 0])) { parakeetPreview = try? $0.get() }
waitUntil { parakeetPreview != nil }
expect(parakeetPreview == "Parakeet preview", "Parakeet принимает только ответ своего preview-запроса")
var cancelledPreview = false
let cancelPreview = client.preview(Data([1, 0])) { _ in cancelledPreview = true }
cancelPreview()
var parakeetFinal: String?
client.finish(audio: directory.appendingPathComponent("full.wav")) { parakeetFinal = $0 }
waitUntil { parakeetFinal != nil }
expect(!cancelledPreview && parakeetFinal == "Parakeet full recording", "Отменённый preview не публикуется, финальный запрос содержит путь полного WAV")
client.start(model: .nemotron, language: "ru")
expect(createdModels.suffix(2) == [.parakeet, .nemotron], "Смена модели выгружает предыдущий процесс и запускает выбранный")
for model in [FluidModel.parakeetUltra, .parakeetRedux, .phonon25] {
    client.start(model: model, language: "auto")
    var result: String?
    client.finish(audio: directory.appendingPathComponent("full.wav")) { result = $0 }
    waitUntil { result != nil }
    expect(createdModels.last == model && result == "Parakeet full recording", "Выбранный вариант TDT использует полный WAV без потокового finish")
    var selection = Settings()
    selection.recognitionTechnology = .fluidAudio
    selection.fluidModel = model
    let decoded = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(selection))
    expect(decoded.fluidModel == model, "Новая модель FluidAudio сохраняется без сброса выбора")
}
client.unload()

// Журналы: приватные права, лимит 5 МиБ, один предыдущий файл и ротация под
// конкурентной записью Swift-потоков, Swift-процессов и bash-скрипта.
func entryMode(_ url: URL) -> Int? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
    return (attrs[.posixPermissions] as? NSNumber)?.intValue
}
func entrySize(_ url: URL) -> Int? {
    guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return nil }
    return (attrs[.size] as? NSNumber)?.intValue
}
func runLogHelper(_ url: URL, count: Int, size: Int = 0, id: String) throws -> Process {
    let process = Process()
    process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    var env = ProcessInfo.processInfo.environment
    env["RUNVOICE_LOG_TEST_WRITER"] = String(count)
    env["RUNVOICE_LOG_TEST_PATH"] = url.path
    env["RUNVOICE_LOG_TEST_SIZE"] = String(size)
    env["RUNVOICE_LOG_TEST_ID"] = id
    process.environment = env
    try process.run()
    return process
}
let logDir = FileManager.default.temporaryDirectory
    .appendingPathComponent("runvoice-log-tests-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: logDir, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: logDir) }
let appLog = logDir.appendingPathComponent("app.log")
let appOld = logDir.appendingPathComponent("app.log.1")
let appLock = logDir.appendingPathComponent("app.log.lock")
let appSecondOld = logDir.appendingPathComponent("app.log.2")

try "old\n".write(to: appLog, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: appLog.path)
Log.write("app perms", to: appLog)
expect(entryMode(appLog) == 0o600 && entryMode(appLock) == 0o600,
       "app.log и lock получают приватные права")
expect(((try? String(contentsOf: appLog, encoding: .utf8)) ?? "").contains("app perms"),
       "Запись в существующий app.log сохранена")
try? FileManager.default.removeItem(at: appLog)
try? FileManager.default.removeItem(at: appOld)

let bigPayload = String(repeating: "a", count: 65_536)
for index in 0..<90 { Log.write("app-big-\(index) \(bigPayload)", to: appLog) }
let rotatedActive = (try? String(contentsOf: appLog, encoding: .utf8)) ?? ""
let rotatedOld = (try? String(contentsOf: appOld, encoding: .utf8)) ?? ""
expect((entrySize(appLog) ?? .max) <= Log.limit && (entrySize(appOld) ?? .max) <= Log.limit
       && !FileManager.default.fileExists(atPath: appSecondOld.path),
       "Переполнение app.log ротирует его в один предыдущий файл в пределах лимита")
expect(entryMode(appLog) == 0o600 && entryMode(appOld) == 0o600,
       "Активный и ротированный app.log приватные")
expect(rotatedActive.contains("app-big-89") && rotatedOld.contains("app-big-") && !rotatedOld.contains("app-big-89"),
       "Ротация app.log сохраняет свежие строки в активном файле, старые — в предыдущем")

try? FileManager.default.removeItem(at: appLog)
try? FileManager.default.removeItem(at: appOld)
let oversized = "old-start\n" + String(repeating: "z", count: Log.limit + 1024) + "\nold-end\n"
try oversized.write(to: appLog, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: appLog.path)
let oversizedSize = entrySize(appLog) ?? -1
expect(entrySize(appLog) == oversizedSize && !FileManager.default.fileExists(atPath: appOld.path),
       "Существующий app.log не сокращается и не ротируется отдельной миграцией")
Log.write("after-upgrade", to: appLog)
let trimmedOld = (try? String(contentsOf: appOld, encoding: .utf8)) ?? ""
expect((entrySize(appOld) ?? .max) <= Log.limit && (entrySize(appLog) ?? .max) <= Log.limit
       && entryMode(appOld) == 0o600 && entryMode(appLog) == 0o600,
       "Первый сверхлимитный app.log сокращается только при ротации")
expect(trimmedOld.hasSuffix("old-end\n") && !trimmedOld.contains("old-start")
       && ((try? String(contentsOf: appLog, encoding: .utf8)) ?? "").contains("after-upgrade"),
       "При ротации предыдущего сверхлимитного файла сохраняется свежий хвост")

try? FileManager.default.removeItem(at: appLog)
try? FileManager.default.removeItem(at: appOld)
DispatchQueue.concurrentPerform(iterations: 8) { worker in
    for index in 0..<40 { Log.write("thread-\(worker)-\(index)", to: appLog) }
}
let threaded = (try? String(contentsOf: appLog, encoding: .utf8)) ?? ""
expect(threaded.split(separator: "\n").count == 320
       && (0..<8).allSatisfy { worker in (0..<40).allSatisfy { index in threaded.contains("thread-\(worker)-\(index)") } },
       "Параллельные Swift-потоки не теряют и не смешивают строки app.log")

try? FileManager.default.removeItem(at: appLog)
try? FileManager.default.removeItem(at: appOld)
let processWriters = try (0..<6).map { try runLogHelper(appLog, count: 40, id: "p\($0)") }
for process in processWriters {
    process.waitUntilExit()
    expect(process.terminationStatus == 0, "Процесс-писатель app.log завершён")
}
let processText = (try? String(contentsOf: appLog, encoding: .utf8)) ?? ""
let processLines = processText.split(separator: "\n")
expect(processLines.count == 240 && (0..<6).allSatisfy { writer in
    (0..<40).allSatisfy { index in processLines.filter { $0.contains("helper-p\(writer)-\(index) ") }.count == 1 }
}, "Параллельные Swift-процессы не теряют строки app.log")

let ensureLog = logDir.appendingPathComponent("ensure.log")
let ensureLock = logDir.appendingPathComponent("ensure.log.lock")
Log.ensureFile(at: ensureLog)
expect(entryMode(ensureLog) == 0o600 && entryMode(ensureLock) == 0o600 && entrySize(ensureLog) == 0,
       "Открытие лога из UI создаёт приватный активный файл под общей блокировкой")
try Data(repeating: 0x66, count: Log.limit - 10).write(to: ensureLog)
DispatchQueue.concurrentPerform(iterations: 4) { index in
    if index == 0 { Log.ensureFile(at: ensureLog) }
    Log.write("ensure-concurrent-\(index)", to: ensureLog)
}
let ensuredText = (try? String(contentsOf: ensureLog, encoding: .utf8)) ?? ""
expect((0..<4).allSatisfy { ensuredText.contains("ensure-concurrent-\($0)") }
       && entryMode(ensureLog) == 0o600,
       "Открытие лога из UI не перезаписывает активный файл после ротации")

let blockedOldLog = logDir.appendingPathComponent("blocked.log")
let blockedPrevious = logDir.appendingPathComponent("blocked.log.1")
try? FileManager.default.removeItem(at: blockedOldLog)
try? FileManager.default.removeItem(at: blockedPrevious)
try Data(repeating: 0x61, count: Log.limit).write(to: blockedOldLog)
try Data("old-previous".utf8).write(to: blockedPrevious)
expect(chflags(blockedPrevious.path, UInt32(UF_IMMUTABLE)) == 0, "Предыдущий журнал защищён от замены")
Log.write("must-not-exceed", to: blockedOldLog)
expect(entrySize(blockedOldLog) == Log.limit
       && (try? Data(contentsOf: blockedPrevious)) == Data("old-previous".utf8),
       "Отказ переноса app.log пропускает строку и не превышает лимит")
_ = chflags(blockedPrevious.path, 0)
try? FileManager.default.removeItem(at: blockedOldLog)
try? FileManager.default.removeItem(at: blockedPrevious)

try? FileManager.default.removeItem(at: appLog)
try? FileManager.default.removeItem(at: appOld)
try String(repeating: "q", count: Log.limit - 200).write(to: appLog, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: appLog.path)
let rotatingWriters = try (0..<4).map { try runLogHelper(appLog, count: 20, size: 32_768, id: "r\($0)") }
for process in rotatingWriters {
    process.waitUntilExit()
    expect(process.terminationStatus == 0, "Процесс-писатель app.log с ротацией завершён")
}
expect((entrySize(appLog) ?? .max) <= Log.limit && (entrySize(appOld) ?? .max) <= Log.limit
       && entryMode(appLog) == 0o600 && entryMode(appOld) == 0o600
       && !FileManager.default.fileExists(atPath: appSecondOld.path),
       "Параллельная запись с ротацией сохраняет лимит, один предыдущий файл и права app.log")

let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
    .deletingLastPathComponent().deletingLastPathComponent()
let dictateScript = repo.appendingPathComponent("bin/dictate.sh")
func dictateProcess(_ state: URL) -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/bin/bash")
    process.arguments = [dictateScript.path, "warmup"]
    var env = ProcessInfo.processInfo.environment
    env["DICTATE_STATE_DIR"] = state.path
    env["WHISPER_MODEL"] = state.appendingPathComponent("missing-model.bin").path
    env["PATH"] = "/usr/bin:/bin:/usr/sbin:/sbin"
    env["DICTATE_NOTIFY"] = "0"
    process.environment = env
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    return process
}
func runDictate(_ state: URL) throws {
    let process = dictateProcess(state)
    try process.run()
    process.waitUntilExit()
    expect(process.terminationStatus == 0, "dictate.sh warmup завершён")
}
let dictateState = logDir.appendingPathComponent("dictate-state")
try FileManager.default.createDirectory(at: dictateState, withIntermediateDirectories: true)
let dictateLog = dictateState.appendingPathComponent("dictate.log")
let dictateOld = dictateState.appendingPathComponent("dictate.log.1")
let dictateLock = dictateState.appendingPathComponent("dictate.log.lock")
let dictateSecondOld = dictateState.appendingPathComponent("dictate.log.2")

try "old\n".write(to: dictateLog, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dictateLog.path)
try runDictate(dictateState)
expect(entryMode(dictateLog) == 0o600 && entryMode(dictateLock) == 0o600,
       "dictate.log и lock получают приватные права")
expect(((try? String(contentsOf: dictateLog, encoding: .utf8)) ?? "").contains("warmup: модель не найдена"),
       "dictate.sh пишет диагностическую строку")
try? FileManager.default.removeItem(at: dictateLog)
try? FileManager.default.removeItem(at: dictateOld)

let dictateOversized = "old-start\n" + String(repeating: "z", count: 5 * 1024 * 1024 + 1024) + "\nold-end\n"
try dictateOversized.write(to: dictateLog, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: dictateLog.path)
let dictateOriginalSize = entrySize(dictateLog) ?? -1
expect(entrySize(dictateLog) == dictateOriginalSize && !FileManager.default.fileExists(atPath: dictateOld.path),
       "Существующий dictate.log не сокращается отдельной миграцией")
try runDictate(dictateState)
let dictateOldText = (try? String(contentsOf: dictateOld, encoding: .utf8)) ?? ""
expect((entrySize(dictateLog) ?? .max) <= 5 * 1024 * 1024
       && (entrySize(dictateOld) ?? .max) <= 5 * 1024 * 1024
       && entryMode(dictateLog) == 0o600 && entryMode(dictateOld) == 0o600
       && !FileManager.default.fileExists(atPath: dictateSecondOld.path),
       "Переполнение dictate.log ротирует его в один предыдущий файл в пределах 5 МиБ")
expect(dictateOldText.hasSuffix("old-end\n") && !dictateOldText.contains("old-start")
       && ((try? String(contentsOf: dictateLog, encoding: .utf8)) ?? "").contains("warmup: модель не найдена"),
       "Ротация dictate.log сокращает старый сверхлимитный файл и сохраняет новую строку")

let parallelDictateState = logDir.appendingPathComponent("dictate-parallel")
try FileManager.default.createDirectory(at: parallelDictateState, withIntermediateDirectories: true)
let parallelProcesses = (0..<12).map { _ in dictateProcess(parallelDictateState) }
for process in parallelProcesses { try process.run() }
for process in parallelProcesses {
    process.waitUntilExit()
    expect(process.terminationStatus == 0, "Параллельный dictate.sh завершён")
}
let parallelDictateLog = parallelDictateState.appendingPathComponent("dictate.log")
let parallelLines = ((try? String(contentsOf: parallelDictateLog, encoding: .utf8)) ?? "")
    .split(separator: "\n")
expect(parallelLines.count == 12 && parallelLines.allSatisfy { $0.contains("warmup: модель не найдена") }
       && entryMode(parallelDictateLog) == 0o600,
       "Параллельные bash-писатели не теряют строки dictate.log")

let rotatingDictateState = logDir.appendingPathComponent("dictate-rotating")
try FileManager.default.createDirectory(at: rotatingDictateState, withIntermediateDirectories: true)
let rotatingDictateLog = rotatingDictateState.appendingPathComponent("dictate.log")
let rotatingDictateOld = rotatingDictateState.appendingPathComponent("dictate.log.1")
try String(repeating: "q", count: 5 * 1024 * 1024 + 500).write(to: rotatingDictateLog, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: rotatingDictateLog.path)
let rotatingDictate = (0..<8).map { _ in dictateProcess(rotatingDictateState) }
for process in rotatingDictate { try process.run() }
for process in rotatingDictate {
    process.waitUntilExit()
    expect(process.terminationStatus == 0, "Параллельный dictate.sh с ротацией завершён")
}
let rotatingDictionaryLines = ((try? String(contentsOf: rotatingDictateLog, encoding: .utf8)) ?? "")
    .split(separator: "\n")
expect((entrySize(rotatingDictateLog) ?? .max) <= 5 * 1024 * 1024
       && (entrySize(rotatingDictateOld) ?? .max) <= 5 * 1024 * 1024
       && entryMode(rotatingDictateLog) == 0o600 && entryMode(rotatingDictateOld) == 0o600
       && rotatingDictionaryLines.count == 8,
       "Параллельная запись с ротацией сохраняет лимит, один предыдущий файл и права dictate.log")

let raceDictateState = logDir.appendingPathComponent("dictate-open-race")
try FileManager.default.createDirectory(at: raceDictateState, withIntermediateDirectories: true)
let raceEnsure = (0..<6).map { _ -> Process in
    let process = Process()
    process.executableURL = Bundle.main.executableURL ?? URL(fileURLWithPath: CommandLine.arguments[0])
    var env = ProcessInfo.processInfo.environment
    env["RUNVOICE_LOG_TEST_ENSURE"] = "1"
    env["RUNVOICE_LOG_TEST_PATH"] = raceDictateState.appendingPathComponent("dictate.log").path
    process.environment = env
    process.standardOutput = FileHandle.nullDevice
    process.standardError = FileHandle.nullDevice
    return process
}
let raceWriters = (0..<6).map { _ in dictateProcess(raceDictateState) }
for process in raceEnsure + raceWriters { try process.run() }
for process in raceEnsure + raceWriters {
    process.waitUntilExit()
    expect(process.terminationStatus == 0, "Конкурентное открытие и запись лога завершены")
}
let raceLog = raceDictateState.appendingPathComponent("dictate.log")
let raceLines = ((try? String(contentsOf: raceLog, encoding: .utf8)) ?? "").split(separator: "\n")
expect(raceLines.count == 6 && raceLines.allSatisfy { $0.contains("warmup: модель не найдена") }
       && entryMode(raceLog) == 0o600
       && entryMode(raceDictateState.appendingPathComponent("dictate.log.lock")) == 0o600,
       "Открытие лога из UI под той же блокировкой не теряет строки после ротации")

let blockedDictateState = logDir.appendingPathComponent("dictate-blocked")
try FileManager.default.createDirectory(at: blockedDictateState, withIntermediateDirectories: true)
let blockedDictateLog = blockedDictateState.appendingPathComponent("dictate.log")
let blockedDictateOld = blockedDictateState.appendingPathComponent("dictate.log.1")
try Data(repeating: 0x71, count: 5 * 1024 * 1024).write(to: blockedDictateLog)
try Data("old-dictate\n".utf8).write(to: blockedDictateOld)
expect(chflags(blockedDictateOld.path, UInt32(UF_IMMUTABLE)) == 0, "Предыдущий dictate.log защищён от замены")
try runDictate(blockedDictateState)
expect(entrySize(blockedDictateLog) == 5 * 1024 * 1024
       && (try? Data(contentsOf: blockedDictateOld)) == Data("old-dictate\n".utf8),
       "Отказ переноса dictate.log пропускает строку и не превышает лимит")
_ = chflags(blockedDictateOld.path, 0)

print("OK: \(checks) проверок нативного аудиотракта, словаря, миграции и журналов")
