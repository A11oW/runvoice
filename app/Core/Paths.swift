import Foundation
import Darwin

// MARK: - Пути

enum Paths {
    struct OwnedSessionDirectory {
        let directory: URL
        let lease: FileLease
    }

    static let support: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
#if RUNVOICE_TEST_BUILD
        let dir = base.appendingPathComponent("Runvoice-Test", isDirectory: true)
#else
        let dir = base.appendingPathComponent("Runvoice", isDirectory: true)
#endif
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: dir.path)
        return dir
    }()

    static let state: URL = {
        let dir = support.appendingPathComponent("state", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? FileManager.default.setAttributes([.posixPermissions: 0o700],
                                               ofItemAtPath: dir.path)
        return dir
    }()

    static let sessions: URL = {
        let fm = FileManager.default
        let dir = state.appendingPathComponent("sessions", isDirectory: true)
        if !fm.fileExists(atPath: dir.path) {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: false)
        }
        if isRealDirectory(dir) {
            try? fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        }
        return dir
    }()

    static var status: URL { state.appendingPathComponent("status") }
    static var guiStatus: URL { state.appendingPathComponent("status.gui") }
    static var log: URL { state.appendingPathComponent("dictate.log") }
    static var lastResult: URL { state.appendingPathComponent("last_result.json") }
    static var history: URL { support.appendingPathComponent("history.json") }

    static var script: URL? {
        Bundle.main.resourceURL?.appendingPathComponent("dictate.sh")
    }

    private static let sessionFileNames: Set<String> = [
        "capture.wav", "capture.txt", "transcript.txt",
        "out", "out.txt", "out.json", "out.stt", "out.stt.txt",
        "result.json", "result.json.tmp", "status.tmp",
    ]
    private static let sessionLockNames = ["owner.lock", "handler.lock", "writer.lock"]

    static func sessionDirectory(_ id: UUID) -> URL {
        sessions.appendingPathComponent(id.uuidString.lowercased(), isDirectory: true)
    }

    static func resultFile(in session: URL) -> URL {
        session.appendingPathComponent("result.json")
    }

    /// Подтверждённый shell безопасный сервер: модель и endpoint совпадают,
    /// есть подтверждение безопасного вывода и PID ещё существует.
    static func whisperServerSafePID(modelPath: String, serverURL: URL,
                                     directory: URL = Paths.state) -> Int32? {
        guard let marker = try? String(contentsOf: directory.appendingPathComponent("whisper-server.model"),
                                       encoding: .utf8),
              marker.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|").first == modelPath,
              let safe = try? String(contentsOf: directory.appendingPathComponent("whisper-server.safe"),
                                      encoding: .utf8),
              let host = serverURL.host, let port = serverURL.port else { return nil }
        let parts = safe.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
        guard parts.count == 3, parts[0] == modelPath, parts[2] == "\(host):\(port)",
              let pid = Int32(parts[1]), pid > 0,
              kill(pid, 0) == 0 || errno == EPERM else { return nil }
        return pid
    }

    static func whisperServerSafe(modelPath: String, serverURL: URL, directory: URL = Paths.state) -> Bool {
        whisperServerSafePID(modelPath: modelPath, serverURL: serverURL, directory: directory) != nil
    }

#if RUNVOICE_TEST_BUILD
    static var testListenerMatches: ((URL, Int32) -> Bool)?
#endif

    /// PID из safe-маркера должен прямо сейчас слушать тот же loopback endpoint.
    static func whisperServerListenerMatches(serverURL: URL, pid: Int32) -> Bool {
#if RUNVOICE_TEST_BUILD
        if let testListenerMatches { return testListenerMatches(serverURL, pid) }
#endif
        guard let host = serverURL.host, let port = serverURL.port, pid > 0 else { return false }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/sbin/lsof")
        process.arguments = ["-nP", "-a", "-p", "\(pid)", "-iTCP:\(port)", "-sTCP:LISTEN", "-Fn"]
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = FileHandle.nullDevice
        do { try process.run() } catch { return false }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0,
              let text = String(data: data, encoding: .utf8) else { return false }
        var targets: Set<String> = ["\(host):\(port)"]
        if host == "localhost" {
            targets.insert("127.0.0.1:\(port)")
            targets.insert("[::1]:\(port)")
        }
        for line in text.split(whereSeparator: \.isNewline) where line.hasPrefix("n") {
            if targets.contains(String(line.dropFirst())) { return true }
        }
        return false
    }

    static func createSessionDirectory(_ id: UUID) -> OwnedSessionDirectory? {
        let fm = FileManager.default
        guard let rootLease = rootLease() else { return nil }
        defer { rootLease.release() }
        let root = sessions
        guard isRealDirectory(root) else { return nil }
        let directory = sessionDirectory(id)
        guard !fm.fileExists(atPath: directory.path) else { return nil }
        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: false)
            guard isRealDirectory(directory) else { throw CocoaError(.fileWriteUnknown) }
            try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
            for name in sessionLockNames {
                let lock = directory.appendingPathComponent(name)
                guard fm.createFile(atPath: lock.path, contents: Data(),
                                    attributes: [.posixPermissions: 0o600]) else {
                    throw CocoaError(.fileWriteUnknown)
                }
            }
            guard let lease = FileLease(url: directory.appendingPathComponent("owner.lock"), timeout: 0) else {
                throw CocoaError(.fileWriteUnknown)
            }
            return OwnedSessionDirectory(directory: directory, lease: lease)
        } catch {
            try? fm.removeItem(at: directory)
            return nil
        }
    }

    /// Удаляет только каталог подтверждённой собственной сессии с известными
    /// обычными файлами. Занятые блокировки, ссылки и неизвестные объекты
    /// означают, что каталог трогать нельзя.
    @discardableResult
    static func removeSessionDirectory(_ directory: URL) -> Bool {
        let fm = FileManager.default
        let root = sessions.standardizedFileURL
        let dir = directory.standardizedFileURL
        guard dir.deletingLastPathComponent() == root,
              let id = UUID(uuidString: dir.lastPathComponent),
              id.uuidString.lowercased() == dir.lastPathComponent,
              isRealDirectory(dir) else { return false }
        guard let owner = FileLease(url: dir.appendingPathComponent("owner.lock"), timeout: 0),
              let handler = FileLease(url: dir.appendingPathComponent("handler.lock"), timeout: 0),
              let writer = FileLease(url: dir.appendingPathComponent("writer.lock"), timeout: 0) else {
            return false
        }
        defer {
            owner.release()
            handler.release()
            writer.release()
        }
        guard isRealDirectory(dir) else { return false }
        let entries = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
        let allowed = sessionFileNames.union(sessionLockNames)
        for name in entries {
            guard allowed.contains(name) else { return false }
            let attrs = try? fm.attributesOfItem(atPath: dir.appendingPathComponent(name).path)
            guard (attrs?[.type] as? FileAttributeType) == .typeRegular else { return false }
        }
        for name in entries {
            try? fm.removeItem(at: dir.appendingPathComponent(name))
        }
        guard ((try? fm.contentsOfDirectory(atPath: dir.path)) ?? []).isEmpty else { return false }
        try? fm.removeItem(at: dir)
        return !fm.fileExists(atPath: dir.path) && isRealDirectory(root)
    }

    /// Уборка при запуске: подтверждённые остатки завершённых GUI-сессий.
    /// Активные обработчики и Swift-сессии удерживают lock-файлы и сохраняются;
    /// старые общие файлы вне `sessions/` не затрагиваются.
    private static func workerLease() -> FileLease? {
        let lock = state.appendingPathComponent("fluid-worker.lock")
        let fd = open(lock.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        close(fd)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: lock.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lock.path)
        return FileLease(url: lock, timeout: 0)
    }

    static func sessionHasActiveLocks(_ directory: URL) -> Bool {
        let fm = FileManager.default
        guard isRealDirectory(directory) else { return false }
        for name in sessionLockNames {
            let lock = directory.appendingPathComponent(name)
            guard fm.fileExists(atPath: lock.path) else { continue }
            if FileLease(url: lock, timeout: 0) == nil { return true }
        }
        return false
    }

#if RUNVOICE_TEST_BUILD
    static var testCleanupAfterAdmission: (() -> Void)?
#endif

    @discardableResult
    static func cleanupAbandonedSessions() -> Int {
        let fm = FileManager.default
        guard let workerLease = workerLease() else { return 0 }
        defer { workerLease.release() }
        guard let rootLease = rootLease() else { return 0 }
        defer { rootLease.release() }
#if RUNVOICE_TEST_BUILD
        testCleanupAfterAdmission?()
#endif
        let root = sessions
        guard isRealDirectory(root),
              let names = try? fm.contentsOfDirectory(atPath: root.path) else { return 0 }
        var removed = 0
        for name in names {
            guard let id = UUID(uuidString: name), id.uuidString.lowercased() == name else { continue }
            if removeSessionDirectory(root.appendingPathComponent(name, isDirectory: true)) {
                removed += 1
            }
        }
        return removed
    }

    private static func rootLease() -> FileLease? {
        let root = sessions
        guard isRealDirectory(root) else { return nil }
        let lockURL = root.appendingPathComponent(".lock")
        let fd = open(lockURL.path, O_CREAT | O_RDWR | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { return nil }
        close(fd)
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: lockURL.path),
              (attrs[.type] as? FileAttributeType) == .typeRegular else { return nil }
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: lockURL.path)
        return FileLease(url: lockURL, timeout: 2)
    }

    private static func isRealDirectory(_ url: URL) -> Bool {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path) else { return false }
        return (attrs[.type] as? FileAttributeType) == .typeDirectory
    }
}

/// Блокировка обработчика через flock: наследуется дочерними процессами
/// через stdin и переживает аварийный выход Swift/Bash до закрытия последним
/// писателем.
final class HandlerLease {
    private var fd: Int32 = -1

    init?(url: URL) {
        let descriptor = open(url.path, O_RDWR | O_NOFOLLOW)
        guard descriptor >= 0 else { return nil }
        let deadline = Date().addingTimeInterval(1)
        while flock(descriptor, LOCK_EX | LOCK_NB) != 0 {
            if errno != EWOULDBLOCK && errno != EAGAIN {
                close(descriptor)
                return nil
            }
            if Date() >= deadline {
                close(descriptor)
                return nil
            }
            usleep(10_000)
        }
        fd = descriptor
    }

    var fileHandle: FileHandle {
        FileHandle(fileDescriptor: fd, closeOnDealloc: false)
    }

    func release() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    deinit { release() }
}

/// Процесс-владелец каталога сессии держит fcntl-блокировку на время работы.
final class FileLease {
    private var fd: Int32 = -1

    init?(url: URL, timeout: TimeInterval = 1) {
        fd = open(url.path, O_RDWR | O_NOFOLLOW)
        guard fd >= 0 else { return nil }
        var lock = Darwin.flock()
        lock.l_type = Int16(F_WRLCK)
        lock.l_whence = Int16(SEEK_SET)
        lock.l_start = 0
        lock.l_len = 0
        let deadline = Date().addingTimeInterval(timeout)
        while fcntl(fd, F_SETLK, &lock) != 0 {
            if errno != EACCES && errno != EAGAIN {
                close(fd)
                fd = -1
                return nil
            }
            if Date() >= deadline {
                close(fd)
                fd = -1
                return nil
            }
            usleep(10_000)
        }
    }

    func release() {
        guard fd >= 0 else { return }
        close(fd)
        fd = -1
    }

    deinit { release() }
}
