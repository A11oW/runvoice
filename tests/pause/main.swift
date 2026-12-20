import AVFoundation
import Foundation
import Darwin

private var checks = 0
private var diagnostic = ""
private func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    precondition(value(), message)
}
private func spin(_ duration: TimeInterval = 0.03) {
    let end = Date().addingTimeInterval(duration)
    while Date() < end { RunLoop.main.run(until: min(end, Date().addingTimeInterval(0.01))) }
}
private func wait(_ message: String, _ condition: () -> Bool) {
    let end = Date().addingTimeInterval(4)
    while !condition(), Date() < end { spin() }
    if !condition(), !diagnostic.isEmpty { FileHandle.standardError.write(Data((diagnostic + "\n").utf8)) }
    expect(condition(), message)
}
private func status() -> String {
    ((try? String(contentsOf: Paths.guiStatus, encoding: .utf8)) ?? "").components(separatedBy: "|")[0]
}
private func samples(_ pcm: Data) -> [Int16] {
    stride(from: 0, to: pcm.count - pcm.count % 2, by: 2).map {
        Int16(bitPattern: UInt16(pcm[$0]) | UInt16(pcm[$0 + 1]) << 8)
    }
}

/// Управляемый источник вместо AUHAL; ресемплинг, запись WAV и доставка PCM
/// выполняются настоящим PCMSink. Пауза выключает источник до drain очереди.
private final class TestRecorder: DictationAudioRecording {
    var onAudio: ((Data) -> Void)?
    var onFailure: ((Error) -> Void)?
    private let queue = DispatchQueue(label: "Runvoice.pause-tests.pcm")
    private let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000, channels: 1, interleaved: false)!
    private var sink: PCMSink?
    private(set) var sourceRunning = false
    private(set) var pauseCalls = 0
    private(set) var resumeCalls = 0
    private(set) var stopCalls = 0
    private(set) var stopsCompleted = 0
    private(set) var url: URL?
    private(set) var delivered = Data()
    var holdPause = false
    var holdResume = false
    var holdStart = false
    var resumeError: Error?
    var pendingStart: (() -> Void)?
    var pendingPause: (() -> Void)?
    var pendingResume: (() -> Void)?

    func start(microphone: String, deviceUID: String, url: URL, completion: @escaping (Result<Void, Error>) -> Void) {
        do {
            let converter = AVAudioConverter(from: format, to: format)!
            self.url = url
            delivered.removeAll()
            sink = try PCMSink(url: url, converter: converter, output: format,
                onAudio: { [weak self] pcm in
                    self?.delivered.append(pcm)
                    self?.onAudio?(pcm)
                }, onLevel: nil, onFailure: onFailure)
            let callback = { [weak self] in
                if self?.sink != nil { self?.sourceRunning = true }
                completion(.success(()))
            }
            if holdStart { pendingStart = callback }
            else { callback() }
        } catch { completion(.failure(error)) }
    }

    func emit(_ value: Int16, frames: Int = 6400) {
        guard sourceRunning, let sink else { return }
        let input = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames))!
        input.frameLength = AVAudioFrameCount(frames)
        for index in 0..<frames { input.floatChannelData![0][index] = Float(value) / 32768 }
        queue.async { sink.consume(input) }
    }

    func pause(completion: @escaping (Result<Void, Error>) -> Void) {
        pauseCalls += 1
        sourceRunning = false
        queue.async { [weak self] in
            DispatchQueue.main.async {
                guard let self else { return }
                let callback = { completion(.success(())) }
                if self.holdPause { self.pendingPause = callback }
                else { callback() }
            }
        }
    }

    func resume(completion: @escaping (Result<Void, Error>) -> Void) {
        resumeCalls += 1
        let callback = { [weak self] in
            guard let self else { return }
            if let error = self.resumeError { completion(.failure(error)) }
            else {
                // Поздний mock callback сообщает успех, но остановленный источник
                // не запускает. Контроллер также обязан отклонить этот callback.
                if self.sink != nil { self.sourceRunning = true }
                completion(.success(()))
            }
        }
        if holdResume { pendingResume = callback }
        else { callback() }
    }

    func stop(discard: Bool, completion: @escaping (Result<NativeAudioRecorder.Recording, Error>) -> Void) {
        stopCalls += 1
        sourceRunning = false
        let sink = self.sink
        self.sink = nil
        queue.async {
            let result: Result<NativeAudioRecorder.Recording, Error>
            do {
                guard let sink else { throw NativeAudioRecorder.Failure.empty }
                let recording = try sink.finish()
                if discard { try? FileManager.default.removeItem(at: recording.url) }
                result = .success(recording)
            } catch { result = .failure(error) }
            DispatchQueue.main.async { [self] in
                stopsCompleted += 1
                completion(result)
            }
        }
    }

    func releasePause() { let callback = pendingPause; pendingPause = nil; callback?() }
    func releaseResume() { let callback = pendingResume; pendingResume = nil; callback?() }
    func releaseStart() { let callback = pendingStart; pendingStart = nil; callback?() }
}

private final class TestPipeline: DictationPipeline {
    private(set) var wavs: [Data] = []
    private(set) var transcripts: [String?] = []
    private(set) var sessions: [URL] = []
    private(set) var warmups = 0
    private(set) var stops = 0
    private(set) var finalSettings: Settings?
    private(set) var finalAI: DictationAI?
    var writeResult: ((URL) -> Void)?
    var statusOutput = "done|Готово"
    var writeStatus = true
    var exitStatus: Int32 = 0
    func finish(audio: URL, transcript: String?, session: URL, settings: Settings, ai: DictationAI,
                completion: @escaping (Int32) -> Void) throws {
        wavs.append(try Data(contentsOf: audio))
        transcripts.append(transcript)
        sessions.append(session)
        finalSettings = settings
        finalAI = ai
        writeResult?(session)
        if writeStatus {
            let parts = statusOutput.split(separator: "|", maxSplits: 1, omittingEmptySubsequences: false)
            let state = String(parts[0])
            let message = parts.count > 1 ? String(parts[1]) : ""
            let encoded = DictationStatusFile.encode(state, sessionID: UUID(uuidString: session.lastPathComponent),
                                                     message: message)
            DictationStatusFile.write(encoded, to: Paths.guiStatus)
        }
        DispatchQueue.main.async { completion(self.exitStatus) }
    }
    func warmUp(settings: Settings?, completion: (() -> Void)?) { warmups += 1; completion?() }
    func stopProcessing() { stops += 1 }
}

private let fixture = Paths.support.appendingPathComponent("fixture-tiny.bin")
try (Data("lmgg".utf8) + Data(count: 1_000_001)).write(to: fixture)
private func settings(_ model: FluidModel? = nil, preview: Bool = false) -> Settings {
    var settings = Settings()
    settings.whisperModelPath = fixture.path
    settings.providers = []
    settings.dictationProviderID = nil
    settings.improveProviderID = nil
    settings.previewEnabled = preview
    if let model { settings.recognitionTechnology = .fluidAudio; settings.fluidModel = model }
    return settings
}
private func start(_ recorder: TestRecorder, _ pipeline: TestPipeline) throws -> (DictationSession, UUID) {
    let saved = settings()
    let session = DictationSession(runner: pipeline, recorder: recorder, loadSettings: { saved })
    try session.toggle()
    expect(session.isRecording && recorder.sourceRunning, "Начата одна активная запись")
    return (session, session.recordingSessionID!)
}
private func pause(_ session: DictationSession, _ id: UUID) {
    expect(session.togglePause(expectedSessionID: id), "Пауза относится к текущему UUID")
    wait("Пауза подтверждена после drain") { status() == "paused" }
    expect(session.isBusy && !session.isRecording && session.pausedSessionID == id, "Пауза сохраняет занятую сессию и её UUID")
}
private func finish(_ session: DictationSession, _ id: UUID, _ pipeline: TestPipeline) {
    expect(session.finishRecording(expectedSessionID: id), "Enter завершает текущую запись")
    wait("Финальный конвейер завершён") { !session.isBusy }
    expect(pipeline.wavs.count == 1, "Одна финализация без повторного результата")
    session.deliveryDidComplete()
}
private func checkWAV(_ wav: Data, _ expected: [Int16]) {
    if wav.count != expected.count * 2 + 44 {
        let counts = Dictionary(grouping: samples(Data(wav.dropFirst(44))), by: { $0 }).mapValues(\.count)
        FileHandle.standardError.write(Data("WAV diagnostic: got=\(wav.count) expected=\(expected.count * 2 + 44) values=\(counts)\n".utf8))
    }
    expect(wav.prefix(4) == Data("RIFF".utf8) && wav.count == expected.count * 2 + 44, "Финальный WAV имеет корректную длину")
    expect(samples(Data(wav.dropFirst(44))) == expected, "WAV содержит весь A+C и не содержит разговор B")
    let length = wav[40..<44].enumerated().reduce(UInt32(0)) { $0 | UInt32($1.element) << ($1.offset * 8) }
    expect(length == UInt32(expected.count * 2), "Заголовок WAV финализирован один раз с полной длиной")
}

// Редактирование того же профиля между горячими клавишами не смешивает его URL и ключ.
do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let provider = AIProvider(name: "Тест", kind: .openai, model: "first", baseURL: "http://127.0.0.1:10001")
    var saved = settings()
    saved.providers = [provider]
    saved.dictationProviderID = provider.id
    saved.promptFix = "Первый промпт"
    Keychain.set("test-first", for: provider.keychainAccount)
    defer { Keychain.delete(account: provider.keychainAccount) }
    let session = DictationSession(runner: pipeline, recorder: recorder, loadSettings: { saved })
    try session.toggle()
    recorder.emit(2000)
    saved.providers[0].baseURL = "http://127.0.0.1:10002"
    saved.providers[0].model = "second"
    saved.promptFix = "Второй промпт"
    Keychain.set("test-second", for: provider.keychainAccount)
    try session.toggle()
    wait("Первая диктовка завершена") { !session.isBusy }
    expect(pipeline.finalSettings?.dictationProvider == provider &&
           pipeline.finalSettings?.dictationFixPrompt == "Первый промпт" &&
           pipeline.finalAI == .available(key: "test-first"), "Первая запись использует целый исходный снимок")

    try session.toggle()
    recorder.emit(2000)
    saved.providers.removeAll()
    Keychain.delete(account: provider.keychainAccount)
    try session.toggle()
    wait("Вторая диктовка завершена") { !session.isBusy }
    expect(pipeline.finalSettings?.dictationProvider?.model == "second" &&
           pipeline.finalSettings?.dictationFixPrompt == "Второй промпт" &&
           pipeline.finalAI == .available(key: "test-second"), "Удаление профиля не влияет на уже начатую запись")
}

// Изолированный каталог GUI-сессии, очистка после доставки, повреждённый
// результат, резервный текст и сбой запуска обработчика.
do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    pipeline.writeResult = { session in
        try! Data("{\"raw\":\"raw\",\"fixed\":\"Corrected\",\"model\":\"m\",\"timestamp\":1,\"readyAtMilliseconds\":1000}".utf8)
            .write(to: Paths.resultFile(in: session))
        try! "intermediate".write(to: session.appendingPathComponent("out.txt"), atomically: true, encoding: .utf8)
    }
    let (session, id) = try start(recorder, pipeline)
    let dir = recorder.url!.deletingLastPathComponent()
    expect(dir.deletingLastPathComponent().path == Paths.sessions.path
           && UUID(uuidString: dir.lastPathComponent) != nil && recorder.url!.lastPathComponent == "capture.wav",
           "GUI-сессия пишет WAV в отдельный каталог приватного корня")
    let dirMode = (try? FileManager.default.attributesOfItem(atPath: dir.path)[.posixPermissions] as? NSNumber)?.intValue
    let lockMode = (try? FileManager.default.attributesOfItem(
        atPath: dir.appendingPathComponent("owner.lock").path)[.posixPermissions] as? NSNumber)?.intValue
    expect(dirMode == 0o700 && lockMode == 0o600, "Каталог сессии и lock-файлы приватные")
    expect(!FileManager.default.fileExists(atPath: Paths.state.appendingPathComponent("capture.wav").path),
           "WAV не остаётся в общем каталоге state")
    recorder.emit(2000)
    expect(session.finishRecording(expectedSessionID: id), "Enter завершает запись с каталогом сессии")
    wait("Конвейер сессии завершён") { !session.isBusy }
    expect(FileManager.default.fileExists(atPath: dir.path), "Каталог сессии жив до доставки результата")
    let resultURL = session.resultFileURL!
    let result = DictationResultFile.read(resultURL)
    expect(result?.fixed == "Corrected"
           && DictationResultFile.resolvedText(result: result, fallback: "Резерв") == "Corrected",
           "Результат читается из каталога сессии до очистки")
    DictationResultFile.remove(resultURL)
    session.deliveryDidComplete()
    expect(!FileManager.default.fileExists(atPath: dir.path)
           && !FileManager.default.fileExists(atPath: recorder.url!.path),
           "После доставки удалены результат, WAV, промежуточный текст и каталог сессии")
}

for corrupt in [true, false] {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    if corrupt {
        pipeline.writeResult = { session in
            try! Data("{PRIVATE_BROKEN_RESULT".utf8).write(to: Paths.resultFile(in: session))
            try! "intermediate".write(to: session.appendingPathComponent("out.txt"), atomically: true, encoding: .utf8)
        }
    }
    let (session, id) = try start(recorder, pipeline)
    let dir = recorder.url!.deletingLastPathComponent()
    recorder.emit(2000)
    expect(session.finishRecording(expectedSessionID: id), "Enter завершает запись с повреждённым или отсутствующим результатом")
    wait("Конвейер с резервным результатом завершён") { !session.isBusy }
    let result = DictationResultFile.read(session.resultFileURL!)
    expect(result == nil, "Повреждённый или отсутствующий результат не декодируется")
    let fallback = "Резервный текст"
    expect(DictationResultFile.resolvedText(result: result, fallback: fallback) == fallback,
           "Резервный done из status доставляется вместо результата")
    DictationResultFile.remove(session.resultFileURL!)
    DictationStatusFile.clearDeliveredText(at: Paths.guiStatus)
    session.deliveryDidComplete()
    expect((try? String(contentsOf: Paths.guiStatus, encoding: .utf8)) == "done"
           && !FileManager.default.fileExists(atPath: dir.path),
           "После резервной доставки status без текста, каталог и результат удалены")
}

// CLI done с UUID| и многострочным текстом не смешивается с GUI-статусом:
// запуск, новый tick и завершение GUI-сессии сохраняют его байт-в-байт.
do {
    let cliStatus = Data("done|\(UUID().uuidString.lowercased())|first line\nsecond | line".utf8)
    try cliStatus.write(to: Paths.status)
    try Data("recording".utf8).write(to: Paths.guiStatus)
    expect(DictationStatusFile.resetAtLaunch(at: Paths.guiStatus)
           && (try? Data(contentsOf: Paths.guiStatus)) == Data("idle".utf8)
           && (try? Data(contentsOf: Paths.status)) == cliStatus,
           "Запуск сбрасывает GUI-статус и сохраняет CLI done с UUID| и многострочным текстом")
    try Data("done".utf8).write(to: Paths.guiStatus)
    expect(chflags(Paths.guiStatus.path, UInt32(UF_IMMUTABLE)) == 0,
           "GUI-статус защищён от публикации своей сессии")
    defer {
        _ = chflags(Paths.guiStatus.path, 0)
        try? FileManager.default.removeItem(at: Paths.guiStatus)
        try? FileManager.default.removeItem(at: Paths.status)
    }
    let recorder = TestRecorder(), pipeline = TestPipeline()
    pipeline.exitStatus = 1
    pipeline.writeStatus = false
    pipeline.writeResult = { session in
        try! Data("{\"raw\":\"RAW\",\"fixed\":\"Corrected\",\"model\":\"m\",\"timestamp\":1,\"readyAtMilliseconds\":1000}".utf8)
            .write(to: Paths.resultFile(in: session))
    }
    let (session, id) = try start(recorder, pipeline)
    let dir = recorder.url!.deletingLastPathComponent()
    var deliveries: [String] = []
    session.onResultReady = { [weak session] in
        guard let session, session.hasPendingResult, let url = session.resultFileURL,
              let result = DictationResultFile.read(url) else { return }
        let sessionID = session.statusSessionID
        deliveries.append(result.fixed)
        DictationResultFile.remove(url)
        DictationStatusFile.clearSessionText(at: Paths.guiStatus, sessionID: sessionID)
        session.deliveryDidComplete()
    }
    recorder.emit(2000)
    expect(session.finishRecording(expectedSessionID: id), "Enter завершает запись")
    wait("Готовый результат доставлен после сбоя публикации done") { !session.isBusy }
    expect(deliveries == ["Corrected"] && !FileManager.default.fileExists(atPath: dir.path),
           "Отказ публикации GUI done: резервная доставка ровно один раз и очистка")
    expect((try? Data(contentsOf: Paths.status)) == cliStatus,
           "CLI done с UUID| и многострочным текстом сохраняется при завершении GUI-сессии")
    let nextTick = DictationStatusFile.readStatus(at: Paths.guiStatus, currentSessionID: nil,
                                                   lastState: .done(message: ""), lastSessionID: nil)
    expect(nextTick == nil && deliveries == ["Corrected"]
           && (try? Data(contentsOf: Paths.status)) == cliStatus,
           "Новый tick не доставляет результат повторно и не трогает CLI-статус")
}

// Реальный shell-обработчик + CLI done с UUID| и многострочным текстом +
// отказ публикации GUI done: готовый result.json доставляется ровно один раз.
do {
    let cliStatus = Data("done|\(UUID().uuidString.lowercased())|line one\nline | two".utf8)
    try cliStatus.write(to: Paths.status)
    try Data("done".utf8).write(to: Paths.guiStatus)
    expect(chflags(Paths.guiStatus.path, UInt32(UF_IMMUTABLE)) == 0,
           "GUI-статус защищён от публикации реального обработчика")
    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let dictateScript = repo.appendingPathComponent("bin/dictate.sh")
    guard let bundledCLI = WhisperModelStore.bundledCLI else {
        fatalError("Не определён путь встроенного whisper-cli")
    }
    let whisperResources = bundledCLI.deletingLastPathComponent().deletingLastPathComponent()
    let hadWhisperResources = FileManager.default.fileExists(atPath: whisperResources.path)
    try FileManager.default.createDirectory(at: bundledCLI.deletingLastPathComponent(),
                                            withIntermediateDirectories: true)
    try """
    #!/bin/sh
    out=""
    while [ $# -gt 0 ]; do
      if [ "$1" = "-of" ]; then shift; out="$1"; fi
      shift
    done
    printf '%s' "Fallback text" > "${out}.txt"
    """.write(to: bundledCLI, atomically: true, encoding: .utf8)
    try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: bundledCLI.path)
    defer {
        _ = chflags(Paths.guiStatus.path, 0)
        try? FileManager.default.removeItem(at: Paths.guiStatus)
        try? FileManager.default.removeItem(at: Paths.status)
        try? FileManager.default.removeItem(at: bundledCLI)
        if !hadWhisperResources { try? FileManager.default.removeItem(at: whisperResources) }
        for name in ["WHISPER_SERVER_PORT", "WHISPER_SERVER_BIN", "WHISPER_VAD_MODEL",
                     "WHISPER_SERVER_PID", "WHISPER_SERVER_MODEL", "WHISPER_SERVER_SAFE"] {
            unsetenv(name)
        }
    }
    for name in ["whisper-server.pid", "whisper-server.model", "whisper-server.safe"] {
        try? FileManager.default.removeItem(at: Paths.state.appendingPathComponent(name))
    }
    setenv("WHISPER_SERVER_PORT", "1", 1)
    setenv("WHISPER_SERVER_BIN", "/nonexistent", 1)
    setenv("WHISPER_VAD_MODEL", dictateScript.path, 1)
    let recorder = TestRecorder()
    let saved = settings()
    let session = DictationSession(runner: DictationRunner(script: dictateScript), recorder: recorder,
                                   loadSettings: { saved })
    var deliveries: [String] = []
    session.onResultReady = { [weak session] in
        guard let session, session.hasPendingResult, let url = session.resultFileURL,
              let result = DictationResultFile.read(url) else { return }
        let sessionID = session.statusSessionID
        deliveries.append(result.fixed)
        DictationResultFile.remove(url)
        DictationStatusFile.clearSessionText(at: Paths.guiStatus, sessionID: sessionID)
        session.deliveryDidComplete()
    }
    try session.toggle()
    let id = session.recordingSessionID!
    let dir = recorder.url!.deletingLastPathComponent()
    recorder.emit(2000)
    expect(session.finishRecording(expectedSessionID: id), "Enter запускает реальный обработчик")
    wait("Реальный обработчик и резервная доставка завершены") { !session.isBusy }
    expect(deliveries == ["Fallback text"] && !FileManager.default.fileExists(atPath: dir.path),
           "Отказ публикации GUI done: реальный результат доставлен один раз и очищен")
    expect((try? Data(contentsOf: Paths.status)) == cliStatus,
           "CLI done с UUID| и многострочным текстом реального сценария остаётся байт-в-байт")
    let nextTick = DictationStatusFile.readStatus(at: Paths.guiStatus, currentSessionID: nil,
                                                   lastState: .done(message: ""), lastSessionID: nil)
    expect(nextTick == nil && deliveries == ["Fallback text"]
           && (try? Data(contentsOf: Paths.status)) == cliStatus,
           "Последующий tick не повторяет реальную доставку и не трогает CLI-статус")
}

do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    pipeline.statusOutput = "error|Речь не распознана"
    pipeline.writeResult = { session in
        try! "intermediate".write(to: session.appendingPathComponent("out.txt"), atomically: true, encoding: .utf8)
    }
    let (session, id) = try start(recorder, pipeline)
    let dir = recorder.url!.deletingLastPathComponent()
    recorder.emit(2000)
    expect(session.finishRecording(expectedSessionID: id), "Enter завершает запись")
    wait("Сбой ASR завершён") { !session.isBusy }
    expect(status() == "error" && !FileManager.default.fileExists(atPath: dir.path),
           "При сбое ASR без результата каталог сессии и промежуточные файлы удалены")
}

do {
    let sentinel = Data("{\"cli\":\"keep\"}".utf8)
    try sentinel.write(to: Paths.lastResult)
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let (session, id) = try start(recorder, pipeline)
    recorder.emit(2000)
    finish(session, id, pipeline)
    let preservedCLI = try Data(contentsOf: Paths.lastResult)
    expect(preservedCLI == sentinel, "GUI-сессия не удаляет общий CLI last_result.json")
    try? FileManager.default.removeItem(at: Paths.lastResult)
}

do {
    let recorder = TestRecorder()
    let saved = settings()
    let session = DictationSession(runner: DictationRunner(script: nil), recorder: recorder,
                                   loadSettings: { saved })
    try session.toggle()
    let dir = recorder.url!.deletingLastPathComponent()
    let id = session.recordingSessionID!
    recorder.emit(2000)
    expect(session.finishRecording(expectedSessionID: id), "Enter запускает обработчик")
    wait("Сбой запуска обработчика завершён") { !session.isBusy }
    expect(status() == "error" && !FileManager.default.fileExists(atPath: dir.path)
           && !FileManager.default.fileExists(atPath: recorder.url!.path),
           "При сбое запуска обработчика каталог сессии и WAV удалены")
}

// Настоящие DictationRunner и dictate.sh, но сеть — только loopback и ключи фиктивные.
do {
    let server = Process()
    server.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    let directory = Paths.support
    let portFile = directory.appendingPathComponent("ai-test-port")
    let requestsFile = directory.appendingPathComponent("ai-test-requests.jsonl")
    server.arguments = ["python3", "-c", """
        import http.server, json, pathlib, sys
        class Handler(http.server.BaseHTTPRequestHandler):
            def do_POST(self):
                payload = json.loads(self.rfile.read(int(self.headers['Content-Length'])))
                with open(sys.argv[2], 'a') as log:
                    log.write(json.dumps([self.path, self.headers.get('Authorization'),
                                          payload['model'], payload['messages'][0]['content']]) + '\\n')
                if self.path.startswith('/offline/'):
                    self.close_connection = True
                    return
                self.send_response(200)
                self.end_headers()
                if self.path.startswith('/malformed/'):
                    self.wfile.write(b'{PRIVATE_REJECTED_BODY')
                    return
                self.wfile.write(b'{"choices":[{"message":{"content":"Corrected text"}}]}')
            def log_message(self, *_): pass
        listener = http.server.HTTPServer(('127.0.0.1', 0), Handler)
        pathlib.Path(sys.argv[1]).write_text(str(listener.server_port))
        listener.serve_forever()
        """, portFile.path, requestsFile.path]
    try server.run()
    defer { server.terminate(); server.waitUntilExit() }
    var readyPort: Int?
    wait("HTTP-заглушка готова") {
        readyPort = (try? String(contentsOf: portFile, encoding: .utf8)).flatMap(Int.init)
        return readyPort != nil
    }
    guard let port = readyPort else { fatalError("HTTP-заглушка не сообщила порт") }

    let repo = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
        .deletingLastPathComponent().deletingLastPathComponent()
    let runner = DictationRunner(script: repo.appendingPathComponent("bin/dictate.sh"))
    var saved = settings()
    saved.historyEnabled = false
    let profile = AIProvider(name: "Первый", kind: .openai, model: "model-first",
                             baseURL: "http://127.0.0.1:\(port)/first")
    saved.providers = [profile]
    saved.dictationProviderID = profile.id
    saved.promptFix = "Prompt first"
    var reads = 0
    let pipeline = TestPipeline()
    let recorder = TestRecorder()
    var shouldFail = true
    let session = DictationSession(runner: pipeline, recorder: recorder, loadSettings: { saved },
                                   readKey: { _ in
        reads += 1
        if shouldFail { throw Keychain.ReadError.invalidData }
        return "test-snapshot"
    })
    session.prewarm()
    expect(reads == 0, "Прогрев не читает ключ профиля")
    try session.toggle()
    recorder.emit(2000)
    try session.toggle()
    wait("Диктовка без Keychain завершена") { !session.isBusy }
    expect(pipeline.finalAI == .unavailable && session.finishedWithoutAI && reads == 1,
           "Ошибка чтения фиксируется один раз и включает предупреждение для результата")
    let unavailable = pipeline.finalAI!
    shouldFail = false
    try session.toggle()
    recorder.emit(2000)
    try session.toggle()
    wait("Ключ следующей диктовки прочитан заново") { !session.isBusy }
    expect(pipeline.finalAI == .available(key: "test-snapshot") && !session.finishedWithoutAI && reads == 2,
           "После восстановления Keychain предупреждение предыдущей сессии не наследуется")

    func runScript(_ snapshot: Settings, ai: DictationAI, text: String = "Original text") throws -> String? {
        guard let owned = Paths.createSessionDirectory(UUID()) else {
            fatalError("Не создан каталог тестовой сессии")
        }
        let sessionDir = owned.directory
        defer {
            owned.lease.release()
            _ = Paths.removeSessionDirectory(sessionDir)
        }
        let audio = sessionDir.appendingPathComponent("capture.wav")
        try Data().write(to: audio)
        try? FileManager.default.removeItem(at: Paths.lastResult)
        var finished = false
        try runner.finish(audio: audio, transcript: text, session: sessionDir,
                          settings: snapshot, ai: ai) { _ in finished = true }
        wait("Shell-конвейер завершился") { finished }
        let resultURL = Paths.resultFile(in: sessionDir)
        let result = HistoryStore.consumeLastResult(from: resultURL)
        if result != nil {
            expect(!FileManager.default.fileExists(atPath: Paths.lastResult.path),
                   "GUI finish пишет результат только в каталог сессии")
            expect(!FileManager.default.fileExists(atPath: resultURL.path),
                   "Результат удалён после импорта в память")
        }
        return result?.fixed
    }

    let first = try runScript(saved, ai: pipeline.finalAI!)
    expect(first == "Corrected text", "Штатная правка использует сохранённый ключ")
    saved.providers[0].baseURL = "http://127.0.0.1:\(port)/second"
    saved.providers[0].model = "model-second"
    saved.promptFix = "Prompt second"
    let anonymous = try runScript(saved, ai: .available(key: nil))
    expect(anonymous == "Corrected text", "Отсутствие ключа разрешает запрос без авторизации")
    let fallback = try runScript(saved, ai: unavailable)
    expect(fallback == "Original text", "При ошибке Keychain shell возвращает исходный текст")
    saved.dictationProviderID = nil
    try session.toggle()
    expect(reads == 2, "Режим без правки не читает ключ")
    session.cancel()
    wait("Отменённая сессия закрыла WAV") { recorder.stopsCompleted == 3 }
    let raw = try runScript(saved, ai: .disabled)
    expect(raw == "Original text", "Режим без правки доставляет исходный текст")
    saved.dictationProviderID = profile.id
    let empty = try runScript(saved, ai: .available(key: "test-snapshot"), text: " ")
    expect(empty == nil && status() == "error", "Пустой результат не даёт текста для вставки")
    saved.providers[0].baseURL = "http://127.0.0.1:\(port)/offline"
    let offline = try runScript(saved, ai: .available(key: nil))
    expect(offline == "Original text", "Обрыв сети сохраняет исходный текст")
    saved.providers[0].baseURL = "http://127.0.0.1:\(port)/malformed"
    let malformed = try runScript(saved, ai: .available(key: nil))
    expect(malformed == "Original text", "Некорректный ответ сохраняет исходный текст")
    let diagnosticLog = try String(contentsOf: Paths.log, encoding: .utf8)
    expect(!["Original text", "Corrected text", "Prompt first", "test-snapshot", "PRIVATE_REJECTED_BODY", "model-first"]
        .contains { diagnosticLog.contains($0) }, "Журнал диктовки не записывает речь, ответ, промпт и ключ")
    expect(diagnosticLog.contains("status=200 class=ok") && diagnosticLog.contains("status=network class=network") &&
           diagnosticLog.contains("prepare_ms=") && diagnosticLog.contains("ai_ms="),
           "Журнал сохраняет HTTP-классы, сетевую ошибку и метрики")
    let appLog = try String(contentsOf: Log.url, encoding: .utf8)
    expect(!["Original text", "Corrected text", "Prompt first", "test-snapshot", "model-first"]
        .contains { appLog.contains($0) } && !FileManager.default.fileExists(atPath: Paths.history.path),
           "При отключённой истории журнал Swift не заменяет её содержимым диктовки")
    let requests = try String(contentsOf: requestsFile, encoding: .utf8).split(separator: "\n").map {
        try JSONDecoder().decode([String?].self, from: Data($0.utf8))
    }
    expect(requests == [
        ["/first/chat/completions", "Bearer test-snapshot", "model-first", "Prompt first"],
        ["/second/chat/completions", nil, "model-second", "Prompt second"],
        ["/offline/chat/completions", nil, "model-second", "Prompt second"],
        ["/malformed/chat/completions", nil, "model-second", "Prompt second"],
    ], "HTTP-заглушка видит только ожидаемые запросы и учётные данные")
    expect(HUDContent.completedWithoutAI(pasted: true).text == "AI недоступен — вставлен исходный текст"
           && HUDContent.completedWithoutAI(pasted: false).text == "AI недоступен — исходный текст в буфере",
           "Предупреждение различает вставку и доставку в буфер")
}

// Сегмент перед Space специально оставлен в processing: drain должен доставить
// его в потоковый ASR и WAV до подтверждения паузы. B в источник не принимается.
do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let (session, id) = try start(recorder, pipeline)
    recorder.emit(2000)
    pause(session, id)
    let before = recorder.delivered
    recorder.emit(18_000)
    spin(0.12)
    expect(recorder.delivered == before && !recorder.sourceRunning, "На паузе источник выключен и PCM не растёт")
    expect(pipeline.wavs.isEmpty && pipeline.warmups == 0, "Пауза не финализирует и не прогревает ASR")
    session.prewarm()
    expect(pipeline.warmups == 0, "Фоновый прогрев не меняет backend занятой сессии на паузе")
    expect(session.togglePause(expectedSessionID: id), "Space продолжает тот же UUID")
    wait("Продолжение записи") { session.isRecording }
    recorder.emit(-4000)
    finish(session, id, pipeline)
    checkWAV(pipeline.wavs[0], Array(repeating: 2000, count: 6400) + Array(repeating: -4000, count: 6400))
    expect(recorder.delivered == Data(pipeline.wavs[0].dropFirst(44)), "Финальный WAV и доставленный PCM совпадают, включая drain")
    expect(!FileManager.default.fileExists(atPath: recorder.url!.path), "Временный WAV удалён после конвейера")
}

// Enter и основной хоткей завершают прямо из паузы, не включая микрофон.
for primaryHotkey in [false, true] {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let (session, id) = try start(recorder, pipeline)
    recorder.emit(2000)
    pause(session, id)
    if primaryHotkey {
        try session.toggle()
        wait("Основной хоткей завершил паузу") { !session.isBusy }
        session.deliveryDidComplete()
    } else { finish(session, id, pipeline) }
    expect(pipeline.wavs.count == 1 && recorder.resumeCalls == 0, "Завершение паузы не возобновляет вход")
    checkWAV(pipeline.wavs[0], Array(repeating: 2000, count: 6400))
}

// Esc и завершение приложения удаляют WAV, не запуская ASR/AI/вставку.
for shutdown in [false, true] {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let (session, id) = try start(recorder, pipeline)
    recorder.emit(2000); pause(session, id)
    if shutdown { session.shutdown() }
    else { expect(session.cancelRecording(expectedSessionID: id), "Esc отменяет паузу") }
    wait("Отменённый recorder дренирован") { recorder.stopsCompleted == 1 }
    expect(!session.isBusy && !recorder.sourceRunning && pipeline.wavs.isEmpty, "Отмена не запускает финальный конвейер")
    let cancelledDirectory = recorder.url!.deletingLastPathComponent()
    expect(!FileManager.default.fileExists(atPath: recorder.url!.path)
           && !FileManager.default.fileExists(atPath: cancelledDirectory.path),
           "Отменённый WAV и каталог сессии удалены")
}

do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    recorder.holdStart = true
    let saved = settings()
    let session = DictationSession(runner: pipeline, recorder: recorder, loadSettings: { saved })
    try session.toggle()
    expect(session.isBusy && session.recordingSessionID == nil && !recorder.sourceRunning,
           "Preparing не открывает Space/Enter до завершённого старта")
    session.cancel()
    wait("Отмена preparing закрыла recorder") { recorder.stopsCompleted == 1 }
    recorder.releaseStart(); spin()
    expect(!session.isBusy && !recorder.sourceRunning && pipeline.wavs.isEmpty,
           "Поздний start callback после отмены preparing не запускает запись")
    expect(!FileManager.default.fileExists(atPath: recorder.url!.path)
           && !FileManager.default.fileExists(atPath: recorder.url!.deletingLastPathComponent().path),
           "WAV и каталог отменённой подготовки удалены")
}

// Два физических Space во время паузы I/O сериализуются в pause→resume.
do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    recorder.holdPause = true; recorder.holdResume = true
    let (session, id) = try start(recorder, pipeline)
    recorder.emit(2000)
    expect(session.togglePause(expectedSessionID: id), "Первый быстрый Space принят")
    expect(session.togglePause(expectedSessionID: id), "Второй быстрый Space принят до pause callback")
    wait("Mock pause готов к drain") { recorder.pendingPause != nil }
    expect(recorder.pauseCalls == 1 && recorder.resumeCalls == 0, "Одновременно выполняется один переход I/O")
    recorder.releasePause()
    expect(recorder.resumeCalls == 1 && !session.isRecording, "Resume следует только после завершённого pause")
    recorder.releaseResume()
    expect(session.isRecording && session.recordingSessionID == id, "Быстрое двойное нажатие сохраняет активную сессию")
    finish(session, id, pipeline)
}

// Завершение/отмена имеют приоритет и над pause, и над resume callbacks.
for resuming in [false, true] {
    for cancel in [false, true] {
        let recorder = TestRecorder(), pipeline = TestPipeline()
        let (session, id) = try start(recorder, pipeline)
        recorder.emit(2000)
        if resuming {
            pause(session, id); recorder.holdResume = true
            _ = session.togglePause(expectedSessionID: id)
            expect(recorder.pendingResume != nil, "Resume callback удерживается")
        } else {
            recorder.holdPause = true
            _ = session.togglePause(expectedSessionID: id)
            wait("Pause callback удерживается") { recorder.pendingPause != nil }
        }
        if cancel { expect(session.cancelRecording(expectedSessionID: id), "Esc действует во время перехода") }
        else { expect(session.finishRecording(expectedSessionID: id), "Enter действует во время перехода") }
        wait("Terminal stop завершён") { recorder.stopsCompleted == 1 }
        if !cancel { wait("Terminal pipeline завершён") { !session.isBusy } }
        recorder.releasePause(); recorder.releaseResume(); spin()
        expect(!session.isBusy && !recorder.sourceRunning, "Поздний callback не возвращает сессию к записи")
        expect(pipeline.wavs.count == (cancel ? 0 : 1), "Поздний callback не финализирует запись второй раз")
        expect(recorder.resumeCalls == (resuming ? 1 : 0), "Поздний pause не вызывает новый resume после Enter/Esc")
    }
}

do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let (session, oldID) = try start(recorder, pipeline)
    recorder.emit(2000); pause(session, oldID)
    _ = session.cancelRecording(expectedSessionID: oldID)
    wait("Старая запись закрыта") { recorder.stopsCompleted == 1 }
    try session.toggle()
    let newID = session.recordingSessionID!
    expect(newID != oldID, "Новая диктовка получает новый UUID")
    expect(!session.togglePause(expectedSessionID: oldID) && !session.finishRecording(expectedSessionID: oldID)
        && !session.cancelRecording(expectedSessionID: oldID), "Устаревшие Space/Enter/Esc не затрагивают новую запись")
    expect(session.isRecording, "Новая запись осталась активной после устаревших действий")
    session.cancel(); wait("Новая запись очищена") { recorder.stopsCompleted == 2 }
}

do {
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let (session, id) = try start(recorder, pipeline)
    recorder.emit(2000); pause(session, id)
    recorder.resumeError = NativeAudioRecorder.Failure.configuration
    _ = session.togglePause(expectedSessionID: id)
    wait("Ошибка возобновления закрыла вход") { recorder.stopsCompleted == 1 }
    expect(status() == "error" && !session.isBusy && pipeline.wavs.isEmpty, "Ошибка устройства использует путь ошибки без автоматического ASR")
    expect(!FileManager.default.fileExists(atPath: recorder.url!.path)
           && !FileManager.default.fileExists(atPath: recorder.url!.deletingLastPathComponent().path),
           "После ошибки устройства выполнена очистка WAV и каталога сессии")
}

// Неравные размеры входных блоков должны полностью пройти AVAudioConverter
// и без паузы: её граница не может скрывать потерянный короткий пакет.
do {
    let recorder = TestRecorder()
    let url = Paths.state.appendingPathComponent("uneven-packets.wav")
    recorder.start(microphone: "", deviceUID: "", url: url) { result in try! result.get() }
    recorder.emit(2000); recorder.emit(3000, frames: 800); recorder.emit(-4000)
    var wav: Data?
    recorder.stop(discard: false) { result in wav = try! Data(contentsOf: result.get().url) }
    wait("Контроль неравных PCM-блоков завершён") { wav != nil }
    checkWAV(wav!, Array(repeating: Int16(2000), count: 6400)
        + Array(repeating: Int16(3000), count: 800) + Array(repeating: Int16(-4000), count: 6400))
    try FileManager.default.removeItem(at: url)
}

// Настоящий JSONL transport и FluidSpeechClient, без Core ML-весов. Worker
// сохраняет весь полученный PCM, поэтому исключение B проверяется на обеих
// границах: в файле и в фактически отправленных дочернему процессу данных.
private let helper = Paths.support.appendingPathComponent("fake-asr.py")
try #"""
#!/usr/bin/env python3
import base64, json, pathlib, struct, sys, wave
directory = pathlib.Path(sys.argv[2])
directory.mkdir(parents=True, exist_ok=True)
active = None
pcm = bytearray()
def emit(event):
    print('RUNVOICE_ASR ' + json.dumps(event, ensure_ascii=False), flush=True)
emit({'event': 'ready'})
for line in sys.stdin:
    command = json.loads(line)
    action = command['action']
    if action == 'transcribe':
        with wave.open(command['path'], 'rb') as audio:
            command['wav_pcm'] = base64.b64encode(audio.readframes(audio.getnframes())).decode()
    if action == 'finish':
        command['stream_pcm'] = base64.b64encode(pcm).decode()
    with (directory / 'commands.jsonl').open('a') as log:
        log.write(json.dumps(command) + '\n')
    if action == 'start':
        active = command['id']
        pcm.clear()
    elif action == 'audio':
        pcm.extend(base64.b64decode(command['pcm']))
        emit({'event':'partial', 'id':active, 'text':'Начало' if len(pcm) < 20000 else 'Начало продолжение'})
    elif action in ['finish', 'transcribe']:
        emit({'event':'final', 'id':command['id'], 'text':'Начало продолжение'})
    elif action == 'testPartial':
        emit({'event':'partial', 'id':command['id'], 'text':'Начало (поздний ответ)'})
    elif action == 'die':
        sys.exit(0)
    elif action == 'cancel':
        active = None
        pcm.clear()
"""#.write(to: helper, atomically: true, encoding: .utf8)
try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: helper.path)

private func fluidScenario(_ model: FluidModel, failOnPause: Bool = false) throws {
    let directory = Paths.support.appendingPathComponent("worker-\(UUID().uuidString)")
    let installation = FluidModelStore.directory(for: model)
    try FileManager.default.createDirectory(at: installation, withIntermediateDirectories: true)
    try installation.path.write(to: installation.appendingPathComponent("installed-model"), atomically: true, encoding: .utf8)
    var worker: ASRProcess?
    let client = FluidSpeechClient(makeWorker: { _ in
        let process = ASRProcess(executable: helper, directory: directory)
        worker = process
        return process
    }, isInstalled: { _ in true })
    let recorder = TestRecorder(), pipeline = TestPipeline()
    let saved = settings(model, preview: model == .nemotron)
    let session = DictationSession(runner: pipeline, recorder: recorder, fluid: client, loadSettings: { saved })
    var visible: [String] = []
    session.onTranscript = { visible.append($0) }
    func commands() -> [[String: Any]] {
        guard let text = try? String(contentsOf: directory.appendingPathComponent("commands.jsonl"), encoding: .utf8) else { return [] }
        return text.split(separator: "\n").compactMap {
            (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
        }
    }
    func pcmSent() -> Data {
        commands().filter { $0["action"] as? String == "audio" }.reduce(into: Data()) { data, row in
            if let value = row["pcm"] as? String, let decoded = Data(base64Encoded: value) { data.append(decoded) }
        }
    }
    try session.toggle()
    let id = session.recordingSessionID!
    wait("Fluid worker готов") { client.ready && !commands().isEmpty }
    recorder.emit(2000)
    if model == .nemotron {
        wait("Потоковая модель получила доступный PCM A и опубликовала первый текст") {
            diagnostic = "Fluid diagnostic: actions=\(commands().map { $0["action"] ?? "?" }) sent=\(pcmSent().count) delivered=\(recorder.delivered.count) healthy=\(client.healthy) visible=\(visible) recording=\(session.isRecording)"
            return !pcmSent().isEmpty && pcmSent().count == recorder.delivered.count && !visible.isEmpty
        }
        diagnostic = ""
    }
    // Этот хвост ещё стоит в processing при нажатии Space.
    recorder.emit(3000, frames: 800)
    pause(session, id)
    if model == .nemotron { wait("Доступный после drain PCM до Space дошёл до Nemotron") { pcmSent().count == recorder.delivered.count } }
    // AVAudioConverter сохраняет недовыданный хвост до следующего input/EOS;
    // после паузы не дописываем тишину и не завершаем его ради этого хвоста.
    let pausedBytes = recorder.delivered.count
    recorder.emit(18_000)
    spin(0.1)
    let forbidden = ["finish", "cancel", "transcribe", "reset"]
    expect(!commands().contains { forbidden.contains($0["action"] as? String ?? "") }, "Пауза не завершает всю Fluid-сессию и не запускает итоговый ASR")
    expect(recorder.delivered.count == pausedBytes, "Разговор B отсутствует в PCM после паузы")
    if failOnPause {
        _ = worker?.send(["action": "die", "id": "test"])
        wait("Сбой FluidAudio обнаружен во время паузы") { !client.healthy }
        expect(!session.isBusy && status() == "error" && pipeline.wavs.isEmpty,
               "Сбой FluidAudio завершает запись ошибкой без перехода на Whisper")
        expect(!session.finishRecording(expectedSessionID: id), "После сбоя завершение старой записи игнорируется")
        session.shutdown()
        return
    } else if model == .nemotron {
        let frozen = visible
        let wireID = commands().first { $0["action"] as? String == "start" }!["id"] as! String
        _ = worker?.send(["action": "testPartial", "id": wireID])
        spin(0.12)
        expect(visible.count > frozen.count && visible.last == "Начало (поздний ответ)", "Дораспознанный partial Nemotron дополняет текст на паузе")
    }
    _ = session.togglePause(expectedSessionID: id)
    wait("Fluid-сессия продолжена") { session.isRecording }
    if model == .nemotron && !failOnPause {
        expect(visible.last == "Начало (поздний ответ)", "После продолжения сохранённый partial возвращается без сброса сессии")
    }
    recorder.emit(-4000)
    finish(session, id, pipeline)
    expect(session.previewText.isEmpty, "Текст предпросмотра очищен после доставки")
    let expected = Array(repeating: Int16(2000), count: 6400)
        + Array(repeating: Int16(3000), count: 800) + Array(repeating: Int16(-4000), count: 6400)
    checkWAV(pipeline.wavs[0], expected)
    expect(pipeline.transcripts[0] == "Начало продолжение", "Используется финал выбранного FluidAudio")
    if !failOnPause {
        let action = model == .nemotron ? "finish" : "transcribe"
        let terminals = commands().filter { $0["action"] as? String == action }
        expect(terminals.count == 1, "FluidAudio получает ровно одну команду финального ASR")
        let key = model == .nemotron ? "stream_pcm" : "wav_pcm"
        let received = Data(base64Encoded: terminals[0][key] as! String)!
        expect(samples(received) == expected, "FluidAudio получил A+хвост+C без разговора B")
        expect(commands().filter { $0["action"] as? String == "start" }.count == 1, "Pause/resume не начинает новую сессию модели")
    }
    session.shutdown()
}

if FluidModelStore.supported {
    try fluidScenario(.nemotron)
    try fluidScenario(.parakeet)
    try fluidScenario(.parakeet, failOnPause: true)
}

print("OK: \(checks) проверок паузы диктовки, WAV, переходов и завершения")
