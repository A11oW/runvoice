import Foundation

// MARK: - Проверка зависимостей

enum Dependency: CaseIterable, Equatable {
    case ffmpeg, whisperServer, whisperCli, whisperModel, vadModel

    /// Что показываем в «Диагностике». Встроенные компоненты (whisper-server,
    /// whisper-cli, VAD) не выводим — они всегда часть бандла.
    static let diagnosticsCases: [Dependency] = [.whisperModel]

    /// Поиск исполняемого файла в PATH и типовых каталогах Homebrew.
    static func locateExecutable(_ name: String) -> String? {
        var directories = (ProcessInfo.processInfo.environment["PATH"] ?? "")
            .split(separator: ":")
            .map(String.init)
        directories.append(contentsOf: ["/opt/homebrew/bin", "/usr/local/bin"])
        for directory in directories where !directory.isEmpty {
            let path = URL(fileURLWithPath: directory).appendingPathComponent(name).path
            if FileManager.default.isExecutableFile(atPath: path) { return path }
        }
        return nil
    }

    var title: String {
        switch self {
        case .ffmpeg: return "ffmpeg"
        case .whisperServer: return "whisper-server"
        case .whisperCli: return "whisper-cli"
        case .whisperModel: return "Модель Whisper"
        case .vadModel: return "VAD-модель"
        }
    }

    var expected: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        switch self {
        case .ffmpeg: return Dependency.locateExecutable("ffmpeg") ?? "/opt/homebrew/bin/ffmpeg"
        case .whisperServer:
            return WhisperModelStore.bundledServer?.path ?? "/opt/homebrew/bin/whisper-server"
        case .whisperCli:
            return WhisperModelStore.bundledCLI?.path ?? "/opt/homebrew/bin/whisper-cli"
        case .whisperModel:
            return WhisperModelStore.activeModel(settings: SettingsStore.load())?.path
                ?? "не выбрана — Настройки → Распознавание"
        case .vadModel:
            return WhisperModelStore.bundledVAD?.path
                ?? home.appendingPathComponent(".local/share/whisper/ggml-silero-v5.1.2.bin").path
        }
    }

    func isOK() -> Bool {
        let fm = FileManager.default
        switch self {
        case .ffmpeg:
            return Dependency.locateExecutable("ffmpeg") != nil
        case .whisperServer:
            return fm.isExecutableFile(atPath: expected)
        case .whisperCli:
            return fm.isExecutableFile(atPath: expected)
        case .whisperModel:
            return WhisperModelStore.activeModel(settings: SettingsStore.load()) != nil
        case .vadModel:
            return fm.fileExists(atPath: expected)
        }
    }
}
