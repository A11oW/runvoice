import Foundation

/// Одна запись истории распознавания.
struct HistoryEntry: Codable, Identifiable, Equatable {
    let id: UUID
    let date: Date
    let text: String
    let raw: String?
    let model: String?
}

final class HistoryStore {
    static let shared = HistoryStore()
    static let didChange = Notification.Name("RunvoiceHistoryDidChange")
    static let didFail = Notification.Name("RunvoiceHistoryDidFail")

    private(set) var entries: [HistoryEntry] = []
    private(set) var isUnreadable = false
    private var hasWriteFailure = false
    private let url = Paths.history

    private init() {
        load()
    }

    func load() {
        do {
            entries = try read()
            isUnreadable = false
        } catch {
            entries = []
            isUnreadable = true
        }
    }

    private func read() throws -> [HistoryEntry] {
        let data: Data
        do {
            data = try Data(contentsOf: url)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile || error.code == .fileNoSuchFile {
            // Не подменяем сломанную ссылку пустой историей.
            guard (try? FileManager.default.destinationOfSymbolicLink(atPath: url.path)) == nil else { throw error }
            return []
        }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let stored = try decoder.decode([HistoryEntry].self, from: data)
        if (try? url.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink) == false {
            try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
        return stored.sorted { $0.date > $1.date }
    }

    func add(text: String, raw: String?, model: String?, date: Date = Date()) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, let settings = SettingsStore.loadReadable(), settings.historyEnabled else { return }
        let entry = HistoryEntry(id: UUID(), date: date, text: trimmed, raw: raw, model: model)
        update { stored in
            let recent = Self.pruned(stored, settings: settings)
            return Array(([entry] + recent).prefix(settings.historyMaxItems))
        }
    }

    func prune() {
        guard let settings = SettingsStore.loadReadable() else { return }
        update { Self.pruned($0, settings: settings) }
    }

    private static func pruned(_ entries: [HistoryEntry], settings: Settings) -> [HistoryEntry] {
        let cutoff = Calendar.current.date(byAdding: .day, value: -settings.historyMaxDays, to: Date()) ?? .distantPast
        return Array(entries.filter { $0.date >= cutoff }.prefix(settings.historyMaxItems))
    }

    func delete(id: UUID) {
        update { $0.filter { $0.id != id } }
    }

    func clear() {
        update { _ in [] }
    }

    func takeWriteFailure() -> Bool {
        let failed = hasWriteFailure
        hasWriteFailure = false
        return failed
    }

    /// Забирает last_result.json после успешной диктовки.
    static func consumeLastResult(from url: URL = Paths.lastResult) -> LastDictationResult? {
        let result = DictationResultFile.read(url)
        DictationResultFile.remove(url)
        return result
    }

    private func update(_ change: ([HistoryEntry]) -> [HistoryEntry]) {
        // Между показом списка и действием файл мог стать нечитаемым.
        load()
        guard !isUnreadable else {
            NotificationCenter.default.post(name: Self.didFail, object: nil)
            return
        }
        let updated = change(entries)
        guard updated != entries else { return }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        do {
            let data = try encoder.encode(updated)
            try data.write(to: url, options: .atomic)
            try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                                   ofItemAtPath: url.path)
        } catch {
            hasWriteFailure = true
            Log.write("history: ошибка сохранения")
            NotificationCenter.default.post(name: Self.didFail, object: nil)
            return
        }
        entries = updated
        Log.write("history: запись завершена, всего \(entries.count)")
        NotificationCenter.default.post(name: Self.didChange, object: nil)
    }
}
