import Foundation

/// Модель и язык фиксируются на всю диктовку. Файл WAV сохраняется
/// до окончания конвейера; частичные гипотезы никогда не вставляются в поле.
final class DictationSession {
    var onTranscript: ((String) -> Void)?
    var onSpectrum: (([CGFloat]) -> Void)?
    var onResultReady: (() -> Void)?
    private let spectrum = AudioSpectrumAnalyzer()
    private let recorder: DictationAudioRecording
    private let fluid: FluidSpeechClient
    private let runner: DictationPipeline
    private let live: LiveTranscriber
    private let loadSettings: () -> Settings
    private let readKey: (String) throws -> String?
    private var settings = Settings()
    private var ai = DictationAI.disabled
    private(set) var finishedWithoutAI = false
    private var generation = UUID()
    private final class SessionFiles {
        let id: UUID
        let directory: URL
        let lease: FileLease
        var pipelineFinished = false
        var deliveryFinished = false
        var audioURL: URL { directory.appendingPathComponent("capture.wav") }
        init(id: UUID, directory: URL, lease: FileLease) {
            self.id = id; self.directory = directory; self.lease = lease
        }
    }
    private var sessionFiles: SessionFiles?
    private var lastSessionID: UUID?
    private var phase = "idle"
    private var pauseRequested = false
    private var transition = UUID()
    private var previewNeedsRestart = false
    private var latestFluidPartial = ""
    private var warmGeneration = UUID()
    private var warmTask: URLSessionDataTask?
    private var warmedModel = ""
    private var session: URLSession
    var isBusy: Bool { phase != "idle" }
    var recordingSessionID: UUID? {
        ["recording", "pausing", "paused", "resuming"].contains(phase) ? generation : nil
    }
    var pausedSessionID: UUID? { pauseRequested ? recordingSessionID : nil }
    var isRecording: Bool { phase == "recording" && !pauseRequested }
    var statusSessionID: UUID? { sessionFiles?.id ?? lastSessionID }
    var previewText: String { latestFluidPartial }
    var resultFileURL: URL? { sessionFiles.map { Paths.resultFile(in: $0.directory) } }
    var hasPendingResult: Bool {
        guard let files = sessionFiles, files.pipelineFinished, !files.deliveryFinished else { return false }
        return DictationResultFile.read(Paths.resultFile(in: files.directory)) != nil
    }

    init(runner: DictationPipeline, recorder: DictationAudioRecording = NativeAudioRecorder(),
         fluid: FluidSpeechClient = FluidSpeechClient(), live: LiveTranscriber? = nil,
         loadSettings: @escaping () -> Settings = SettingsStore.load,
         readKey: @escaping (String) throws -> String? = { try SettingsStore.readProviderKey(account: $0) }) {
        self.runner = runner
        self.recorder = recorder
        self.fluid = fluid
        self.loadSettings = loadSettings
        self.readKey = readKey
        let configured = Int(ProcessInfo.processInfo.environment["WHISPER_SERVER_PORT"] ?? "") ?? 8799
        let port = (1...65535).contains(configured) ? configured : 8799
        self.live = live ?? LiveTranscriber(directory: Paths.state, serverURL: URL(string: "http://127.0.0.1:\(port)")!)
        session = URLSession(configuration: .ephemeral)
        self.live.onUpdate = { [weak self] text in
            guard let self, self.recordingSessionID != nil, self.settings.showsRecognitionPreview else { return }
            self.onTranscript?(text)
        }
        self.live.onNeedsServer = { [weak self] in
            guard let self else { return }
            self.runner.warmUp(settings: self.settings, completion: nil)
        }
        self.live.onTiming = { timing in
            Log.write("performance: preview_request_ms=\(timing.requestMS) preview_stabilize_ms=\(timing.stabilizationMS) preview_gap_ms=\(timing.updateGapMS.map(String.init) ?? "-") preview_result=\(timing.outcome.rawValue)")
        }
        fluid.onPartial = { [weak self] text in
            guard let self, self.recordingSessionID != nil else { return }
            self.latestFluidPartial = text
            guard self.settings.showsRecognitionPreview else { return }
            self.onTranscript?(text)
        }
        fluid.onFailure = { [weak self] in
            guard let self, self.settings.recognitionTechnology == .fluidAudio,
                  self.recordingSessionID != nil else { return }
            self.cancel(message: Failure.fluidRecognitionFailed.localizedDescription, error: true)
        }
    }

    func toggle() throws {
        if recordingSessionID != nil { stop(); return }
        guard phase == "idle" else { return }
        if let previous = sessionFiles { cleanupFiles(previous) }
        let settings = loadSettings()
        let useFluid = settings.recognitionTechnology == .fluidAudio
        if useFluid {
            guard FluidModelStore.supported else { throw Failure.unsupportedFluidAudio }
            guard FluidModelStore.installed(settings.fluidModel) else { throw Failure.missingFluidModel(settings.fluidModel) }
        } else if WhisperModelStore.activeModel(settings: settings) == nil {
            throw DictationRunner.Failure.missingModel(path: settings.whisperModelPath.isEmpty ? nil : settings.whisperModelPath)
        }
        self.settings = settings
        ai = DictationAI(settings: settings, readKey: readKey)
        finishedWithoutAI = false
        pauseRequested = false; transition = UUID(); previewNeedsRestart = false; latestFluidPartial = ""
        spectrum.reset()
        warmGeneration = UUID(); warmTask?.cancel(); warmTask = nil
        generation = UUID()
        let token = generation
        lastSessionID = token
        guard let owned = Paths.createSessionDirectory(token) else {
            throw Failure.sessionStorage
        }
        let files = SessionFiles(id: token, directory: owned.directory, lease: owned.lease)
        sessionFiles = files
        let url = files.audioURL
        phase = "preparing"
        status("preparing")
        if useFluid {
            fluid.start(model: settings.fluidModel, language: settings.language, vocabulary: settings.speechVocabulary)
            guard fluid.healthy else { fail(Failure.fluidRecognitionFailed); return }
        }
        recorder.onAudio = { [weak self] pcm in
            guard let self, self.generation == token,
                  self.phase != "idle" else { return }
            if useFluid, self.fluid.healthy, self.settings.fluidModel == .nemotron { self.fluid.append(pcm) }
            else { self.live.append(pcm) }
            if self.isRecording, let levels = self.spectrum.consume(pcm) {
                self.onSpectrum?(levels)
            }
        }
        recorder.onFailure = { [weak self] error in
            guard let self, self.generation == token, self.phase != "idle" else { return }
            self.cancel(message: error.localizedDescription, error: true)
        }
        if useFluid, fluid.healthy, settings.fluidModel.usesWindowedRecognition { startParakeetPreview() }
        else if !useFluid { startWhisperPreview() }
        recorder.start(microphone: settings.microphone, deviceUID: settings.microphoneUID, url: url) { [weak self] result in
            guard let self, self.generation == token else { return }
            switch result {
            case .success:
                if useFluid, !self.fluid.healthy {
                    self.cancel(message: Failure.fluidRecognitionFailed.localizedDescription, error: true)
                    return
                }
                self.phase = "recording"
                self.status("recording")
                Log.write("capture: native PCM16/16000 started technology=\(settings.recognitionTechnology.rawValue) model=\(useFluid ? settings.fluidModel.rawValue : "whisper")")
            case .failure(let error): self.fail(error)
            }
        }
    }

    private func startWhisperPreview() {
        guard settings.recognitionTechnology == .whisper, settings.showsRecognitionPreview,
              let model = WhisperModelStore.activeModel(settings: settings) else { return }
        live.start(modelPath: model.path, language: settings.language,
                   vocabulary: settings.speechVocabulary, inMemory: true)
        previewNeedsRestart = false
    }

    private func startParakeetPreview() {
        guard settings.showsRecognitionPreview else { return }
        live.start(modelPath: settings.fluidModel.rawValue, language: settings.language, inMemory: true,
                   recognizer: { [weak self] pcm, completion in
                       guard let self else { completion(.failure(URLError(.cancelled))); return {} }
                       return self.fluid.preview(pcm, completion: completion)
                   })
        previewNeedsRestart = false
    }

    /// Настройки интерфейса применяются после сохранения, без смены модели
    /// или языка уже начатой диктовки. Поток Nemotron нужен и для финального ASR.
    func updatePreviewSettings(_ saved: Settings) {
        let wasVisible = settings.showsRecognitionPreview
        settings.previewEnabled = saved.previewEnabled
        settings.previewLineCount = saved.previewLineCount
        guard recordingSessionID != nil || phase == "preparing" else { return }
        if !settings.showsRecognitionPreview { live.stop() }
        else if !wasVisible {
            guard phase == "recording" || phase == "preparing" else { previewNeedsRestart = true; return }
            if settings.recognitionTechnology == .fluidAudio, fluid.healthy {
                if settings.fluidModel.usesWindowedRecognition { startParakeetPreview() }
            } else { startWhisperPreview() }
        }
    }

    /// Физические нажатия меняют желаемое состояние; переходы I/O идут по одному.
    @discardableResult
    func togglePause(expectedSessionID: UUID) -> Bool {
        guard recordingSessionID == expectedSessionID else { return false }
        pauseRequested.toggle()
        reconcilePause()
        return true
    }

    private func reconcilePause() {
        let token = generation
        let operation = UUID()
        if phase == "recording", pauseRequested {
            phase = "pausing"; transition = operation
            live.pause()
            recorder.pause { [weak self] result in
                guard let self, self.generation == token, self.transition == operation,
                      self.phase == "pausing" else { return }
                switch result {
                case .failure(let error): self.cancel(message: error.localizedDescription, error: true)
                case .success:
                    self.phase = "paused"
                    self.spectrum.reset()
                    self.status("paused")
                    if self.settings.recognitionTechnology == .fluidAudio, self.fluid.healthy,
                       self.settings.fluidModel == .nemotron {
                        self.fluid.finishPausedAudio()
                    } else if self.settings.showsRecognitionPreview {
                        self.live.finishPausedAudio(audioURL: self.sessionFiles?.audioURL)
                    }
                    self.reconcilePause()
                }
            }
        } else if phase == "paused", !pauseRequested {
            phase = "resuming"; transition = operation
            recorder.resume { [weak self] result in
                guard let self, self.generation == token, self.transition == operation,
                      self.phase == "resuming" else { return }
                switch result {
                case .failure(let error): self.cancel(message: error.localizedDescription, error: true)
                case .success:
                    self.phase = "recording"
                    self.spectrum.reset()
                    if self.pauseRequested { self.reconcilePause(); return }
                    if self.previewNeedsRestart {
                        if self.settings.recognitionTechnology == .fluidAudio, self.fluid.healthy {
                            if self.settings.fluidModel.usesWindowedRecognition { self.startParakeetPreview() }
                        } else { self.startWhisperPreview() }
                    } else { self.live.resume() }
                    self.status("recording")
                    if self.settings.showsRecognitionPreview, self.fluid.healthy, !self.latestFluidPartial.isEmpty {
                        self.onTranscript?(self.latestFluidPartial)
                    }
                }
            }
        }
    }

    /// Enter завершает только ту запись, для которой было перехвачено нажатие.
    @discardableResult
    func finishRecording(expectedSessionID: UUID) -> Bool {
        guard recordingSessionID == expectedSessionID else { return false }
        stop()
        return true
    }

    /// Отложенный Esc не может отменить уже начатую обработку или новую запись.
    @discardableResult
    func cancelRecording(expectedSessionID: UUID) -> Bool {
        guard recordingSessionID == expectedSessionID else { return false }
        cancel()
        return true
    }

    private func stop() {
        transition = UUID(); pauseRequested = false
        phase = "transcribing"
        live.stop()
        status("transcribing")
        let token = generation
        let start = Date()
        recorder.stop(discard: false) { [weak self] result in
            guard let self, self.generation == token else { return }
            switch result {
            case .failure(let error): self.fail(error)
            case .success(let recording):
                Log.write("performance: capture_stop_ms=\(Int(Date().timeIntervalSince(start) * 1000)) frames=\(recording.frames)")
                if self.settings.recognitionTechnology == .fluidAudio {
                    guard self.fluid.healthy else { self.fail(Failure.fluidRecognitionFailed); return }
                    self.fluid.finish(audio: recording.url) { [weak self] text in
                        guard let self, self.generation == token else { return }
                        guard let text, !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                            self.fail(Failure.fluidRecognitionFailed); return
                        }
                        self.process(recording.url, transcript: text, token: token)
                    }
                } else { self.process(recording.url, transcript: nil, token: token) }
            }
        }
    }

    private func process(_ audio: URL, transcript: String?, token: UUID) {
        guard let files = sessionFiles, files.id == token else { return }
        do {
            try runner.finish(audio: audio, transcript: transcript, session: files.directory,
                              settings: settings, ai: ai) { [weak self] exitStatus in
                files.pipelineFinished = true
                let raw = try? String(contentsOf: Paths.guiStatus, encoding: .utf8)
                let status = raw.flatMap(DictationStatus.init(raw:))
                let done = exitStatus == 0 && status?.state.key == "done" && status?.sessionID == files.id
                let resultReady = DictationResultFile.read(Paths.resultFile(in: files.directory)) != nil
                let fallbackDelivery = !done && resultReady
                // Shell обязан опубликовать done/error. Защита от аварийного выхода:
                // при готовом результате не теряем его из-за сбоя публикации статуса.
                let unfinished = exitStatus != 0
                    || ["transcribing", "fixing"].contains(status?.state.key ?? "")
                if !done, !resultReady, unfinished, self?.generation == token {
                    self?.status("error", "Распознавание завершилось без результата")
                }
                if !fallbackDelivery, !done || files.deliveryFinished {
                    if let self { self.cleanupFiles(files) } else { Self.cleanup(files) }
                }
                guard let self, self.generation == token else { return }
                self.phase = "idle"
                if fallbackDelivery { self.onResultReady?() }
            }
            finishedWithoutAI = ai == .unavailable
            ai = .disabled
        } catch DictationRunner.Failure.missingModel(_) {
            fail(Failure.missingWhisperModel)
        } catch { fail(error) }
    }

    func deliveryDidComplete() {
        latestFluidPartial = ""
        lastSessionID = nil
        guard let files = sessionFiles else { return }
        files.deliveryFinished = true
        if files.pipelineFinished { cleanupFiles(files) }
    }

    func cancel(message: String = "Запись отменена", error: Bool = false) {
        guard phase == "preparing" || recordingSessionID != nil || error else { return }
        generation = UUID()
        ai = .disabled
        finishedWithoutAI = false
        transition = UUID(); pauseRequested = false
        live.stop(); fluid.cancel()
        phase = "idle"
        latestFluidPartial = ""
        let files = sessionFiles
        let sessionID = files?.id
        sessionFiles = nil
        recorder.stop(discard: true) { _ in
            if let files { Self.cleanup(files) }
        }
        spectrum.reset()
        onSpectrum?([CGFloat](repeating: 0, count: AudioSpectrumAnalyzer.bandCount))
        status(error ? "error" : "info", message, sessionID: sessionID)
    }

    func prewarm() {
        guard !isBusy else { return }
        let saved = SettingsStore.load()
        if saved.recognitionTechnology == .fluidAudio {
            if FluidModelStore.supported, FluidModelStore.installed(saved.fluidModel) {
                fluid.warmUp(model: saved.fluidModel)
            }
            return
        }
        fluid.unload()
        let configured = Int(ProcessInfo.processInfo.environment["WHISPER_SERVER_PORT"] ?? "") ?? 8799
        let port = (1...65535).contains(configured) ? configured : 8799
        let serverURL = URL(string: "http://127.0.0.1:\(port)")!
        let token = UUID(); warmGeneration = token
        runner.warmUp(settings: saved) { [weak self] in
            guard let self, self.warmGeneration == token, !self.isBusy,
                  let model = WhisperModelStore.activeModel(settings: saved),
                  self.warmedModel != model.path,
                  let pid = Paths.whisperServerSafePID(modelPath: model.path, serverURL: serverURL),
                  Paths.whisperServerListenerMatches(serverURL: serverURL, pid: pid),
                  let sample = Bundle.main.resourceURL?.appendingPathComponent("warmup.wav"),
                  let wav = try? Data(contentsOf: sample) else { return }
            let boundary = "Runvoice-" + UUID().uuidString
            var body = Data()
            for (key, value) in [("response_format", "json"), ("language", saved.language), ("no_timestamps", "true")] {
                body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
            }
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"file\"; filename=\"warmup.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
            body.append(wav); body.append(Data("\r\n--\(boundary)--\r\n".utf8))
            var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)/inference")!)
            request.httpMethod = "POST"; request.httpBody = body; request.timeoutInterval = 30
            request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
            request.setValue("close", forHTTPHeaderField: "Connection")
            let task = self.session.dataTask(with: request) { [weak self] _, response, error in
                DispatchQueue.main.async {
                    guard let self, self.warmGeneration == token else { return }
                    self.warmTask = nil
                    if error == nil, (response as? HTTPURLResponse)?.statusCode == 200 {
                        self.warmedModel = model.path
                        Log.write("warmup: inference ready")
                    }
                }
            }
            self.warmTask = task; task.resume()
        }
    }

    func wake() {
        warmedModel = ""
        guard !isBusy else { return }
        fluid.unload(); prewarm()
    }
    func shutdown() {
        if phase == "preparing" || recordingSessionID != nil { cancel() }
        generation = UUID(); transition = UUID()
        ai = .disabled
        finishedWithoutAI = false
        latestFluidPartial = ""
        warmTask?.cancel(); live.stop(); fluid.unload()
        runner.stopProcessing()
        if let files = sessionFiles, files.pipelineFinished { cleanupFiles(files) }
    }
    private func fail(_ error: Error) {
        ai = .disabled
        finishedWithoutAI = false
        latestFluidPartial = ""
        live.stop(); fluid.cancel(); phase = "idle"
        let sessionID = sessionFiles?.id
        if let files = sessionFiles { cleanupFiles(files) }
        status("error", error.localizedDescription, sessionID: sessionID)
    }
    private func cleanupFiles(_ files: SessionFiles) {
        if sessionFiles === files { sessionFiles = nil }
        Self.cleanup(files)
    }
    private static func cleanup(_ files: SessionFiles) {
        files.lease.release()
        _ = Paths.removeSessionDirectory(files.directory)
    }
    private func status(_ state: String, _ message: String = "", sessionID: UUID? = nil) {
        let id = sessionID ?? sessionFiles?.id
        let raw = DictationStatusFile.encode(state, sessionID: id, message: message)
        DictationStatusFile.write(raw, to: Paths.guiStatus)
    }
    enum Failure: LocalizedError {
        case missingFluidModel(FluidModel)
        case missingWhisperModel
        case unsupportedFluidAudio
        case fluidRecognitionFailed
        case sessionStorage
        var errorDescription: String? {
            switch self {
            case .missingFluidModel(let model): return "Скачайте \(model.title) в «Настройки» → «Распознавание» → FluidAudio"
            case .missingWhisperModel:
                return "Модель Whisper недоступна. Выберите её в «Распознавании»"
            case .unsupportedFluidAudio:
                return "FluidAudio недоступен на этом Mac. Выберите whisper.cpp в «Распознавании»"
            case .fluidRecognitionFailed:
                return "FluidAudio не распознал запись. Проверьте модель в «Распознавании»"
            case .sessionStorage:
                return "Не удалось создать временный каталог сессии"
            }
        }
    }
}
