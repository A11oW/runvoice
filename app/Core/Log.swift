import Foundation
import Darwin

// MARK: - Лог приложения

enum Log {
    static let url = Paths.support.appendingPathComponent("app.log")
    static let limit = 5 * 1024 * 1024
    private static let mutex = NSLock()

    // fcntl/flock через отдельный lock-файл: тот же механизм, что zsystem flock
    // в dictate.sh; запись, проверка размера и ротация выполняются под ним.
    private static func withLock<T>(_ url: URL, _ body: () -> T) -> T? {
        let lockURL = URL(fileURLWithPath: url.path + ".lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o600)
        guard fd >= 0 else { return nil }
        defer { close(fd) }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600],
                                               ofItemAtPath: lockURL.path)
        var lock = Darwin.flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        let deadline = Date().addingTimeInterval(1)
        while fcntl(fd, F_SETLK, &lock) != 0 {
            if errno != EACCES && errno != EAGAIN { return nil }
            if Date() >= deadline { return nil }
            usleep(10_000)
        }
        return body()
    }

    private static func trimTail(_ url: URL, to limit: Int) {
        guard let handle = try? FileHandle(forUpdating: url) else { return }
        defer { try? handle.close() }
        guard let end = try? handle.seekToEnd(), end > UInt64(limit) else { return }
        try? handle.seek(toOffset: end - UInt64(limit))
        guard let tail = try? handle.read(upToCount: limit), !tail.isEmpty else { return }
        try? handle.truncate(atOffset: 0)
        try? handle.write(contentsOf: tail)
    }

    @discardableResult
    private static func rotate(_ url: URL) -> Bool {
        let fm = FileManager.default
        let previous = URL(fileURLWithPath: url.path + ".1")
        if fm.fileExists(atPath: previous.path) {
            guard (try? fm.removeItem(at: previous)) != nil else { return false }
        }
        guard fm.fileExists(atPath: url.path) else { return true }
        guard (try? fm.moveItem(at: url, to: previous)) != nil else { return false }
        if let size = ((try? fm.attributesOfItem(atPath: previous.path))?[.size] as? NSNumber)?.intValue,
           size > limit {
            trimTail(previous, to: limit)
        }
        try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: previous.path)
        return true
    }

    /// Создаёт активный журнал под той же блокировкой и с теми же правами,
    /// что и запись; нужно кнопкам «Открыть лог».
    static func ensureFile(at url: URL = Paths.log) {
        mutex.lock()
        defer { mutex.unlock() }
        _ = withLock(url) {
            let fm = FileManager.default
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: Data(),
                              attributes: [.posixPermissions: 0o600])
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }

    static func write(_ text: String, to url: URL = Log.url) {
        let line = "\(Date().timeIntervalSince1970) \(text)\n"
        guard let data = line.data(using: .utf8) else { return }
        mutex.lock()
        defer { mutex.unlock() }
        _ = withLock(url) {
            let fm = FileManager.default
            let size = ((try? fm.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.intValue ?? 0
            if size > 0 && size + data.count > limit {
                guard rotate(url) else { return }
            }
            if !fm.fileExists(atPath: url.path) {
                fm.createFile(atPath: url.path, contents: nil,
                              attributes: [.posixPermissions: 0o600])
            }
            if let handle = try? FileHandle(forWritingTo: url) {
                handle.seekToEndOfFile()
                handle.write(data)
                try? handle.close()
            } else {
                try? data.write(to: url, options: .atomic)
            }
            try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        }
    }
}
