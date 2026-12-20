import Foundation
import Network
import Darwin

private var checks = 0
private func expect(_ value: @autoclosure () -> Bool, _ message: String) {
    checks += 1
    if !value() { FileHandle.standardError.write(Data(("FAIL: " + message + "\n").utf8)); exit(1) }
}
private func spin(_ seconds: TimeInterval = 0.02) { RunLoop.main.run(until: Date().addingTimeInterval(seconds)) }
private func wait(_ message: String, _ condition: () -> Bool) {
    let end = Date().addingTimeInterval(8)
    while !condition(), Date() < end { spin() }
    expect(condition(), message)
}
private func port() -> Int {
    let descriptor = socket(AF_INET, SOCK_STREAM, 0)
    defer { close(descriptor) }
    var address = sockaddr_in()
    address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size); address.sin_family = sa_family_t(AF_INET)
    address.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
    var count = socklen_t(MemoryLayout<sockaddr_in>.size)
    withUnsafeMutablePointer(to: &address) { pointer in
        pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) { value in
            precondition(bind(descriptor, value, count) == 0)
            precondition(getsockname(descriptor, value, &count) == 0)
        }
    }
    return Int(UInt16(bigEndian: address.sin_port))
}
private func apiFixtureSettings() -> Settings {
    var settings = Settings()
    let provider = AIProvider(name: "API fixture", kind: .openai,
                              model: "fixture", baseURL: "https://api.example.com/v1")
    settings.providers = [provider]
    settings.dictationProviderID = provider.id
    settings.improveProviderID = provider.id
    return settings
}
private func body(pcm: Data = Data(repeating: 1, count: 3200), model: String = "runvoice-active") -> Data {
    var data = Data()
    for (key,value) in [("model",model),("response_format","json")] {
        data.append(Data("--fixture\r\nContent-Disposition: form-data; name=\"\(key)\"\r\n\r\n\(value)\r\n".utf8))
    }
    data.append(Data("--fixture\r\nContent-Disposition: form-data; name=\"file\"; filename=\"audio.wav\"\r\nContent-Type: audio/wav\r\n\r\n".utf8))
    data.append(LiveTranscriber.wav(pcm: pcm)); data.append(Data("\r\n--fixture--\r\n".utf8))
    return data
}
private func request(_ port: Int, path: String = LocalAPIWire.transcriptionPath, method: String = "POST", data: Data? = body()) -> URLRequest {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
    request.httpMethod = method; request.httpBody = data
    if data != nil { request.setValue("multipart/form-data; boundary=fixture", forHTTPHeaderField: "Content-Type") }
    request.timeoutInterval = 10
    return request
}
private let session: URLSession = {
    let config = URLSessionConfiguration.ephemeral; config.httpMaximumConnectionsPerHost = 32
    return URLSession(configuration: config)
}()
private func fetch(_ request: URLRequest) -> (Int, [String: Any]) {
    var answer: (Int, [String: Any])?
    session.dataTask(with: request) { data, response, _ in
        let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } ?? [:]
        DispatchQueue.main.async { answer = ((response as? HTTPURLResponse)?.statusCode ?? 0, json) }
    }.resume()
    wait("HTTP-запрос завершился") { answer != nil }
    return answer!
}
private func checkConnection(_ service: LocalAPIService) -> LocalAPIService.ConnectionCheck {
    var result: LocalAPIService.ConnectionCheck?
    _ = service.checkConnection { result = $0 }
    wait("Проверка соединения завершилась") { result != nil }
    return result!
}
private final class Backend: APIRecognitionBackend {
    var isReady = false
    var delay: TimeInterval = 0.05
    var calls: [Settings] = []
    var shutdowns = 0
    var fail = false
    private var generation = UUID()
    func prepare(settings: Settings, completion: @escaping (Result<Void, Error>) -> Void) {
        isReady = !fail
        completion(fail ? .failure(LocalAPIError(503,"fixture")) : .success(()))
    }
    func transcribe(pcm: Data, settings: Settings, completion: @escaping (Result<String, Error>) -> Void) {
        calls.append(settings)
        let token = generation
        DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard self?.generation == token else { return }
            completion(.success("raw:\(settings.recognitionTechnology.rawValue):\(settings.language):\(settings.speechVocabulary.joined(separator: ","))"))
        }
    }
    func shutdown() { isReady = false; shutdowns += 1; generation = UUID() }
}

private final class FilterFixture: APIAudioFiltering {
    var ready = false
    var fail = false
    func prepare(_ completion: @escaping (Result<Void, Error>) -> Void) { ready = true; completion(.success(())) }
    func apply(_ pcm: Data, settings: Settings, completion: @escaping (Result<Data, Error>) -> Void) {
        completion(fail ? .failure(LocalAPIError(503,"fixture")) : .success(Data()))
    }
    func stop() { ready = false }
}

private func testProfileKeyTransactions() throws {
    let first = AIProvider(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
                           name: "Первый", kind: .openai, model: "fixture", baseURL: "http://127.0.0.1:10101")
    let second = AIProvider(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
                            name: "Второй", kind: .anthropic, model: "fixture", baseURL: "http://127.0.0.1:10102")
    let unrelated = apiFixtureSettings().providers[0]
    let original = SettingsStore.load()
    defer {
        Keychain.testFailure = nil
#if RUNVOICE_TEST_BUILD
        SettingsStore.testMarkerFailure = nil
#endif
        _ = chflags(SettingsStore.url.path, 0)
        try? FileManager.default.removeItem(at: SettingsStore.keyWriteMarkerURL)
        for profile in [first, second, unrelated] { Keychain.delete(account: profile.keychainAccount) }
        try? SettingsStore.save(original)
    }

    var before = Settings()
    before.providers = [first, second, unrelated]
    try SettingsStore.save(before, profileKeys: [first.id: "test-first", second.id: "test-second", unrelated.id: "test-untouched"])
    let beforeJSON = try Data(contentsOf: SettingsStore.url)
    var proposed = before
    proposed.language = "en"

    func fails(_ state: Settings, _ keys: [UUID: String], with failure: SettingsStore.Failure) {
        do {
            try SettingsStore.save(state, profileKeys: keys)
            expect(false, "Сбой сохранения должен возвращаться вызывающему")
        } catch {
            expect(error as? SettingsStore.Failure == failure, "Возвращается ожидаемый класс ошибки сохранения")
        }
    }

    func expectOriginal() throws {
        Keychain.testFailure = nil
        let current = try Data(contentsOf: SettingsStore.url)
        expect(current == beforeJSON &&
               Keychain.value(for: first.keychainAccount) == "test-first" &&
               Keychain.value(for: second.keychainAccount) == "test-second" &&
               !FileManager.default.fileExists(atPath: SettingsStore.keyWriteMarkerURL.path),
               "Откат сохраняет прежний JSON и ключи, маркер завершённой операции снят")
    }

    let bothEdits = [first.id: "test-new-first", second.id: "test-new-second"]
    Keychain.testFailure = { operation, account in operation == .read && account == first.keychainAccount }
    fails(proposed, bothEdits, with: .keychain)
    try expectOriginal()

    Keychain.testFailure = { operation, account in operation == .set && account == second.keychainAccount }
    fails(proposed, bothEdits, with: .keychain)
    try expectOriginal()

    var alsoDeletesSecond = proposed
    alsoDeletesSecond.providers.removeAll { $0.id == second.id }
    Keychain.testFailure = { operation, account in operation == .delete && account == second.keychainAccount }
    fails(alsoDeletesSecond, [first.id: "test-new-first"], with: .keychain)
    try expectOriginal()

    let newProfile = apiFixtureSettings().providers[0]
    var alsoAddsThird = proposed
    alsoAddsThird.providers.append(newProfile)
    Keychain.testFailure = { operation, account in operation == .set && account == newProfile.keychainAccount }
    fails(alsoAddsThird, [first.id: "test-new-first", newProfile.id: "test-new-third"], with: .keychain)
    try expectOriginal()

    expect(chflags(SettingsStore.url.path, UInt32(UF_IMMUTABLE)) == 0, "JSON можно прочитать, но нельзя атомарно заменить")
    fails(proposed, bothEdits, with: .write)
    expect(chflags(SettingsStore.url.path, 0) == 0, "Ограничение записи снято")
    try expectOriginal()

    var firstWrites = 0
    Keychain.testFailure = { operation, account in
        guard operation == .set else { return false }
        if account == second.keychainAccount { return true }
        if account == first.keychainAccount { firstWrites += 1; return firstWrites == 2 }
        return false
    }
    fails(proposed, bothEdits, with: .inconsistent)
    Keychain.testFailure = nil
    let marker = try String(contentsOf: SettingsStore.keyWriteMarkerURL, encoding: .utf8)
    let stillOriginal = try Data(contentsOf: SettingsStore.url)
    expect(stillOriginal == beforeJSON && !marker.contains("test-"), "Неполный откат оставляет прежний JSON и маркер без секретов")
    expect((try? SettingsStore.readProviderKey(account: first.keychainAccount)) == nil &&
           (try? SettingsStore.readProviderKey(account: second.keychainAccount, explicit: "")) == nil &&
           (try? SettingsStore.readProviderKey(account: unrelated.keychainAccount)) == "test-untouched",
           "Постоянный маркер блокирует затронутые профили, включая явный ключ, но не остальные")

    try SettingsStore.save(proposed, profileKeys: [first.id: "test-recovered"])
    expect((try? SettingsStore.readProviderKey(account: first.keychainAccount)) == "test-recovered" &&
           (try? SettingsStore.readProviderKey(account: second.keychainAccount, explicit: "")) == nil,
           "Повторная запись разблокирует только явно восстановленный профиль")
    try SettingsStore.save(proposed, profileKeys: [second.id: ""])
    let anonymous = try SettingsStore.readProviderKey(account: second.keychainAccount)
    expect(anonymous == nil && !FileManager.default.fileExists(atPath: SettingsStore.keyWriteMarkerURL.path),
           "Явное сохранение без ключа снимает оставшуюся блокировку")
}

private func testFinalMarkerFailureRollback() throws {
    let first = AIProvider(id: UUID(uuidString: "00000000-0000-0000-0000-000000000011")!,
                           name: "Первый", kind: .openai, model: "fixture", baseURL: "http://127.0.0.1:10111")
    let second = AIProvider(id: UUID(uuidString: "00000000-0000-0000-0000-000000000012")!,
                            name: "Второй", kind: .anthropic, model: "fixture", baseURL: "http://127.0.0.1:10112")
    let unrelated = apiFixtureSettings().providers[0]
    let original = SettingsStore.load()
    defer {
        Keychain.testFailure = nil
#if RUNVOICE_TEST_BUILD
        SettingsStore.testMarkerFailure = nil
#endif
        _ = chflags(SettingsStore.url.path, 0)
        try? FileManager.default.removeItem(at: SettingsStore.keyWriteMarkerURL)
        for profile in [first, second, unrelated] { Keychain.delete(account: profile.keychainAccount) }
        try? SettingsStore.save(original)
    }
    var before = Settings()
    before.providers = [first, second, unrelated]
    try SettingsStore.save(before, profileKeys: [first.id: "old-first", second.id: "old-second", unrelated.id: "old-unrelated"])
    let beforeJSON = try Data(contentsOf: SettingsStore.url)
    var proposed = before
    proposed.language = "en"

#if RUNVOICE_TEST_BUILD
    var markerCalls = 0
    SettingsStore.testMarkerFailure = { markerCalls += 1; return markerCalls == 2 }
    do {
        try SettingsStore.save(proposed, profileKeys: [first.id: "new-first", second.id: "new-second"])
        expect(false, "Отказ финального снятия маркера должен вернуть ошибку")
    } catch {
        expect(error as? SettingsStore.Failure == .write, "Отказ снятия маркера имеет однозначный исход")
    }
    SettingsStore.testMarkerFailure = nil
    let afterMarkerFailureJSON = try Data(contentsOf: SettingsStore.url)
    expect(afterMarkerFailureJSON == beforeJSON
           && Keychain.value(for: first.keychainAccount) == "old-first"
           && Keychain.value(for: second.keychainAccount) == "old-second"
           && Keychain.value(for: unrelated.keychainAccount) == "old-unrelated"
           && !FileManager.default.fileExists(atPath: SettingsStore.keyWriteMarkerURL.path)
           && SettingsStore.load() == before,
           "При отказе финального маркера JSON и ключи возвращаются к прежним")
#endif

    var firstWrites = 0
    Keychain.testFailure = { operation, account in
        guard operation == .set else { return false }
        if account == second.keychainAccount { return true }
        if account == first.keychainAccount { firstWrites += 1; return firstWrites == 2 }
        return false
    }
    do {
        try SettingsStore.save(proposed, profileKeys: [first.id: "new-first", second.id: "new-second"])
        expect(false, "Сбой отката должен вернуть inconsistent")
    } catch {
        expect(error as? SettingsStore.Failure == .inconsistent, "Неудачный откат сообщает inconsistent")
    }
    Keychain.testFailure = nil
    let blockedJSON = try Data(contentsOf: SettingsStore.url)
    let blockedMarker = try Data(contentsOf: SettingsStore.keyWriteMarkerURL)
    let blockedFirst = Keychain.value(for: first.keychainAccount)
    let blockedSecond = Keychain.value(for: second.keychainAccount)
    expect((try? SettingsStore.readProviderKey(account: first.keychainAccount, explicit: "")) == nil
           && (try? SettingsStore.readProviderKey(account: second.keychainAccount, explicit: "")) == nil,
           "Маркер блокирует оба затронутых профиля до восстановления")

#if RUNVOICE_TEST_BUILD
    var rewriteCalls = 0
    SettingsStore.testMarkerFailure = { rewriteCalls += 1; return rewriteCalls == 2 }
    do {
        try SettingsStore.save(proposed, profileKeys: [first.id: "recovered-first"])
        expect(false, "Отказ перезаписи маркера должен вернуть ошибку")
    } catch {
        expect(error as? SettingsStore.Failure == .write, "Отказ перезаписи маркера на восстановлении имеет однозначный исход")
    }
    SettingsStore.testMarkerFailure = nil
    let afterRewriteJSON = try Data(contentsOf: SettingsStore.url)
    let afterRewriteMarker = try Data(contentsOf: SettingsStore.keyWriteMarkerURL)
    expect(afterRewriteJSON == blockedJSON && afterRewriteMarker == blockedMarker
           && Keychain.value(for: first.keychainAccount) == blockedFirst
           && Keychain.value(for: second.keychainAccount) == blockedSecond,
           "Отказ перезаписи маркера откатывает JSON, ключ и сохраняет прежний маркер")
#endif

    try SettingsStore.save(proposed, profileKeys: [first.id: "recovered-first"])
    expect((try? SettingsStore.readProviderKey(account: first.keychainAccount)) == "recovered-first"
           && (try? SettingsStore.readProviderKey(account: second.keychainAccount, explicit: "")) == nil,
           "Повтор после отказа маркера разблокирует только восстановленный профиль")
    try SettingsStore.save(proposed, profileKeys: [second.id: ""])
    expect(!FileManager.default.fileExists(atPath: SettingsStore.keyWriteMarkerURL.path),
           "Явное сохранение второго профиля снимает оставшуюся блокировку")

    // Частичный откат при отказе финального маркера: маркер блокирует
    // затронутый профиль, даже если JSON уже восстановлен, а ключ — нет.
    try SettingsStore.save(before, profileKeys: [first.id: "old-first", second.id: "old-second",
                                                 unrelated.id: "old-unrelated"])
    let cleanupJSON = try Data(contentsOf: SettingsStore.url)
    var finalMarkerCalls = 0
    var firstSets = 0
    SettingsStore.testMarkerFailure = { finalMarkerCalls += 1; return finalMarkerCalls == 2 }
    Keychain.testFailure = { operation, account in
        guard operation == .set, account == first.keychainAccount else { return false }
        firstSets += 1
        return firstSets >= 2
    }
    do {
        try SettingsStore.save(proposed, profileKeys: [first.id: "new-first"])
        expect(false, "Отказ маркера и обратной записи ключа должен вернуть inconsistent")
    } catch {
        expect(error as? SettingsStore.Failure == .inconsistent, "Частичный откат сообщает inconsistent")
    }
    SettingsStore.testMarkerFailure = nil
    Keychain.testFailure = nil
    let partialRollbackJSON = try Data(contentsOf: SettingsStore.url)
    expect(FileManager.default.fileExists(atPath: SettingsStore.keyWriteMarkerURL.path)
           && partialRollbackJSON == cleanupJSON,
           "При частичном отказе JSON восстановлен, а маркер не снят")
    var firstBlocked = false
    do { _ = try SettingsStore.readProviderKey(account: first.keychainAccount, explicit: "") }
    catch Keychain.ReadError.blockedProfile { firstBlocked = true }
    catch {}
    expect(firstBlocked && (try? SettingsStore.readProviderKey(account: unrelated.keychainAccount)) == "old-unrelated",
           "Затронутый профиль остаётся заблокированным, незатронутый доступен")
    _ = SettingsStore.load()
    expect(Keychain.value(for: first.keychainAccount) == "new-first",
           "После перезагрузки заблокированный ключ не подменяется старым")
    try SettingsStore.save(before, profileKeys: [first.id: "old-first", second.id: "old-second",
                                                 unrelated.id: "old-unrelated"])
    expect(!FileManager.default.fileExists(atPath: SettingsStore.keyWriteMarkerURL.path),
           "Явное повторное сохранение снимает блокировку после частичного отката")
}

private func testLegacyKeyMigration() throws {
    let url = SettingsStore.url
    let direct = Keychain.directAPIKeyAccount
    let legacy = Data(#"{"baseURL":"http://127.0.0.1:10103","model":"legacy-fixture","language":"en"}"#.utf8)
    var destinations: Set<String> = []
    defer {
        Keychain.testFailure = nil
        _ = chflags(url.path, 0)
        try? FileManager.default.removeItem(at: SettingsStore.keyWriteMarkerURL)
        try? FileManager.default.removeItem(at: url)
        Keychain.delete(account: direct)
        for account in destinations { Keychain.delete(account: account) }
    }

    func expectOriginal(_ message: String) throws {
        let current = try Data(contentsOf: url)
        expect(current == legacy && Keychain.value(for: direct) == "test-legacy", message)
    }

    try legacy.write(to: url)
    Keychain.set("test-legacy", for: direct)
    Keychain.testFailure = { operation, account in operation == .read && account == direct }
    let pending = SettingsStore.load()
    let target = pending.providers[0]
    destinations.insert(target.keychainAccount)
    expect(SettingsStore.lastMigrationFailure == .migration &&
           (try? SettingsStore.readProviderKey(account: target.keychainAccount, explicit: "")) == nil,
           "Пока старый ключ не прочитан, профиль недоступен даже для запроса без авторизации")
    Keychain.testFailure = nil
    try expectOriginal("Сбой чтения старого ключа не публикует мигрированный JSON")

    Keychain.set("test-existing", for: target.keychainAccount)
    Keychain.testFailure = { operation, account in operation == .read && account == target.keychainAccount }
    expect(SettingsStore.load().providers.first?.id == target.id, "Повтор использует ту же цель миграции")
    Keychain.testFailure = nil
    try expectOriginal("Сбой чтения цели не публикует мигрированный JSON")
    expect(Keychain.value(for: target.keychainAccount) == "test-existing", "Ошибка чтения цели не перезаписывает существующий ключ")
    let alreadySet = SettingsStore.load()
    let preservedKey = try SettingsStore.readProviderKey(account: alreadySet.providers[0].keychainAccount)
    expect(preservedKey == "test-existing" && Keychain.value(for: direct) == "test-legacy",
           "Успешная миграция сохраняет имеющийся ключ цели и прежний аккаунт")

    try legacy.write(to: url, options: .atomic)
    Keychain.testFailure = { operation, _ in operation == .set }
    let copyTarget = SettingsStore.load().providers[0]
    destinations.insert(copyTarget.keychainAccount)
    Keychain.testFailure = nil
    try expectOriginal("Ошибка копирования ключа оставляет старые настройки")
    expect(Keychain.value(for: copyTarget.keychainAccount) == nil, "При ошибке не остаётся нового ключа")

    expect(chflags(url.path, UInt32(UF_IMMUTABLE)) == 0, "Старый файл можно читать, но нельзя заменить")
    _ = SettingsStore.load()
    try expectOriginal("При отказе публикации JSON миграция сохраняет прежний файл")
    expect(Keychain.value(for: copyTarget.keychainAccount) == nil, "Неуспешная запись JSON откатывает копирование")

    Keychain.testFailure = { operation, account in operation == .delete && account == copyTarget.keychainAccount }
    _ = SettingsStore.load()
    Keychain.testFailure = nil
    expect(SettingsStore.lastMigrationFailure == .inconsistent, "Сбой отката миграции фиксируется отдельно")
    expect(chflags(url.path, 0) == 0, "Файл снова можно заменить")
    let blocked = SettingsStore.load()
    expect(blocked.providers[0].id == copyTarget.id &&
           (try? SettingsStore.readProviderKey(account: copyTarget.keychainAccount, explicit: "")) == nil,
           "Повтор не создаёт профиль в обход сохранённой блокировки миграции")
    try expectOriginal("Неоднозначная миграция ждёт явного восстановления")
    try SettingsStore.save(blocked, profileKeys: [copyTarget.id: "test-restored"])
    let restoredKey = try SettingsStore.readProviderKey(account: copyTarget.keychainAccount)
    expect(restoredKey == "test-restored" && SettingsStore.lastMigrationFailure == nil,
           "Явное сохранение ключа завершает прерванную миграцию")

    try legacy.write(to: url, options: .atomic)
    let migrated = SettingsStore.load()
    let migratedAccount = migrated.providers[0].keychainAccount
    destinations.insert(migratedAccount)
    let migratedKey = try SettingsStore.readProviderKey(account: migratedAccount)
    expect(migratedKey == "test-legacy" && Keychain.value(for: direct) == "test-legacy" &&
           SettingsStore.load() == migrated, "Штатное копирование сохраняет старый аккаунт и не повторяется")
}

@main struct Tests {
    static func main() throws {
        let defaults = try JSONDecoder().decode(Settings.self, from: Data("{\"providers\":[]}".utf8))
        expect(!defaults.apiEnabled && !defaults.apiImproveText && defaults.apiPort == 8790, "Совместимые настройки API по умолчанию")
        expect(defaults.apiRecognitionModel == .application, "Старые настройки наследуют модель приложения")
        try testProfileKeyTransactions()
        try testFinalMarkerFailureRollback()

        try testLegacyKeyMigration()

        let damaged = Data("{\"providers\":[],".utf8)
        try damaged.write(to: SettingsStore.url)
        _ = SettingsStore.load()
        expect(SettingsStore.isUnreadable, "Повреждённые настройки отличаются от отсутствующего файла")
        do {
            try SettingsStore.save(Settings())
            expect(false, "Сохранение должно сообщить об ошибке чтения")
        } catch {
            expect(error as? SettingsStore.Failure == .unreadable, "Сохранение сообщает об ошибке чтения")
        }
        let afterAttempt = try Data(contentsOf: SettingsStore.url)
        expect(afterAttempt == damaged, "Нечитаемый файл настроек нельзя перезаписать значениями по умолчанию")
        try FileManager.default.removeItem(at: SettingsStore.url)
        expect(!SettingsStore.isUnreadable, "При отсутствующем файле доступны настройки по умолчанию")
        try SettingsStore.update { $0.apiPort = 9011 }
        expect(SettingsStore.load().apiPort == 9011, "Отсутствующий файл создаётся при успешном сохранении")

        // Миграция: профили OpenCode удаляются вместе с ключами Keychain.
        let removedID = UUID()
        let keptID = UUID()
        let legacyJSON: [String: Any] = [
            "providers": [
                ["id": removedID.uuidString, "name": "Старый OpenCode", "kind": "opencode",
                 "providerID": "deepseek", "model": "deepseek-flash", "baseURL": ""],
                ["id": keptID.uuidString, "name": "Свой API", "kind": "openai",
                 "model": "fixture", "baseURL": "https://api.example.com/v1"]
            ],
            "dictationProviderID": removedID.uuidString,
            "improveProviderID": keptID.uuidString
        ]
        Keychain.set("removed-secret", for: AIProvider.keychainAccount(for: removedID))
        Keychain.set("kept-secret", for: AIProvider.keychainAccount(for: keptID))
        var damagedLegacy = legacyJSON
        damagedLegacy["language"] = 42
        let legacyBytes = try JSONSerialization.data(withJSONObject: damagedLegacy)
        try legacyBytes.write(to: SettingsStore.url)
        _ = SettingsStore.load()
        let legacyAfterLoad = try Data(contentsOf: SettingsStore.url)
        expect(legacyAfterLoad == legacyBytes &&
               Keychain.value(for: AIProvider.keychainAccount(for: removedID)) == "removed-secret",
               "Нечитаемый прежний JSON не запускает миграцию и не удаляет ключ")
        let oldProviders = try JSONSerialization.data(withJSONObject: legacyJSON)
        try oldProviders.write(to: SettingsStore.url)
        Keychain.testFailure = { operation, account in
            operation == .delete && account == AIProvider.keychainAccount(for: removedID)
        }
        _ = SettingsStore.load()
        Keychain.testFailure = nil
        let oldProvidersAfterFailure = try Data(contentsOf: SettingsStore.url)
        expect(oldProvidersAfterFailure == oldProviders &&
               Keychain.value(for: AIProvider.keychainAccount(for: removedID)) == "removed-secret" &&
               Keychain.value(for: AIProvider.keychainAccount(for: keptID)) == "kept-secret",
               "Сбой удаления старого профиля сохраняет JSON и ключи обоих профилей")
        let migrated = SettingsStore.load()
        expect(migrated.providers.count == 1 && migrated.providers.first?.id == keptID,
               "Профиль OpenCode удалён, профиль API сохранён")
        expect(migrated.dictationProviderID == nil, "Выбор удалённого профиля сброшен")
        expect(migrated.improveProviderID == keptID, "Выбор профиля API сохранён")
        expect(Keychain.value(for: AIProvider.keychainAccount(for: removedID)) == nil,
               "Ключ удалённого профиля удалён из Keychain")
        expect(Keychain.value(for: AIProvider.keychainAccount(for: keptID)) == "kept-secret",
               "Ключ профиля API сохранён")
        let rewritten = (try? JSONSerialization.jsonObject(with: Data(contentsOf: SettingsStore.url))) as? [String: Any]
        expect((rewritten?["providers"] as? [[String: Any]])?.count == 1,
               "settings.json перезаписан без OpenCode-профиля")
        let secondLoad = SettingsStore.load()
        expect(secondLoad.providers.map(\.id) == [keptID], "Повторная загрузка идемпотентна")
        try? FileManager.default.removeItem(at: SettingsStore.url)
        let fixtureDir = Paths.support.appendingPathComponent("api-model-fixtures")
        try FileManager.default.createDirectory(at: fixtureDir, withIntermediateDirectories: true)
        let q5 = fixtureDir.appendingPathComponent("ggml-large-v3-turbo-q5_0.bin")
        let q8 = fixtureDir.appendingPathComponent("ggml-large-v3-turbo-q8_0.bin")
        let weights = Data("lmgg".utf8) + Data(count: 1_000_001)
        try weights.write(to: q5); try weights.write(to: q8)
        try Data("not a model".utf8).write(to: fixtureDir.appendingPathComponent("ggml-incomplete.bin"))
        try weights.write(to: fixtureDir.appendingPathComponent("ggml-incomplete.bin.download"))
        var selectionSettings = Settings()
        selectionSettings.whisperExternalModelPaths = [q8.path]
        expect(APIRecognitionModel.choices(settings: selectionSettings).contains { $0.model == .whisper(q8.path) }
               && !APIRecognitionModel.choices(settings: selectionSettings).contains { $0.model == .whisper(q5.path) },
               "Явно добавленный внешний файл виден без регистрации соседних моделей")
        selectionSettings.whisperExternalModelPaths = []
        selectionSettings.whisperModelDirs = [fixtureDir.path]
        selectionSettings.whisperModelPath = q5.path
        let choices = APIRecognitionModel.choices(settings: selectionSettings)
        expect(choices.first?.model == .application && choices.contains { $0.model == .whisper(q8.path) }, "Список включает наследование и скачанный Q8")
        expect(!choices.contains { $0.title.contains("incomplete") }, "Незагруженные и повреждённые модели не предлагаются")
        selectionSettings.hiddenModelPaths = [q8.path]
        expect(!APIRecognitionModel.choices(settings: selectionSettings).contains { $0.model == .whisper(q8.path) }, "Скрытые в распознавании модели не предлагаются")
        selectionSettings.hiddenModelPaths = []
        for model in [APIRecognitionModel.application, .whisper(q8.path), .fluidAudio(.nemotron)] {
            selectionSettings.apiRecognitionModel = model
            let restored = try JSONDecoder().decode(Settings.self, from: JSONEncoder().encode(selectionSettings))
            expect(restored.apiRecognitionModel == model, "Независимый выбор API сохраняется в настройках")
        }
        selectionSettings.apiRecognitionModel = .whisper(q8.path)
        expect(selectionSettings.apiRecognitionSettings.whisperModelPath == q8.path && selectionSettings.whisperModelPath == q5.path,
               "Q8 API не изменяет Q5 диктовки")
        let fluidDir = FluidModelStore.directory(for: .nemotron)
        try FileManager.default.createDirectory(at: fluidDir, withIntermediateDirectories: true)
        try fluidDir.path.write(to: fluidDir.appendingPathComponent("installed-model"), atomically: true, encoding: .utf8)
        let fluidAvailable = APIRecognitionModel.choices(settings: selectionSettings).contains { $0.model == .fluidAudio(.nemotron) }
        expect(fluidAvailable == FluidModelStore.supported, "Скачанная FluidAudio предлагается только на совместимой архитектуре")
        expect(defaults.apiAudioFilterEnabled && defaults.apiUseVocabulary && defaults.apiMinimumSpeechDbfs == -55, "Новые настройки фильтра и словаря включены по умолчанию")
        var isolated = defaults; isolated.speechVocabulary = ["Keycloak"]
        isolated.apiUseVocabulary = false
        expect(isolated.apiRecognitionSettings.speechVocabulary.isEmpty && isolated.speechVocabulary == ["Keycloak"], "Словарь очищается только в копии API")
        expect(!isolated.apiRecognitionSettings.dictationFixPrompt.contains("Keycloak") && isolated.dictationFixPrompt.contains("Keycloak"), "Словарь AI API изолирован от AI диктовки")
        var original = isolated; original.apiUseVocabulary = true
        expect(!isolated.differsOutsideAPI(from: original), "Изменения API отделены от остальных настроек")
        original.language = "en"
        expect(isolated.differsOutsideAPI(from: original), "Изменения языка не считаются API-only")
        expect(!LocalAPIService.validPort(0) && !LocalAPIService.validPort(8798) && !LocalAPIService.validPort(8799), "Внутренние и некорректные порты запрещены")
        let zeroPCM = Data(count: 32000)
        let voicedPCM = Data(repeating: 64, count: 3200)
        expect(APIAudioFilter.retainedRange(pcm: zeroPCM, segments: [[0,16000]], threshold: -55) == nil, "Нулевая громкость отсекается даже при ложном VAD")
        expect(APIAudioFilter.retainedRange(pcm: voicedPCM, segments: [], threshold: -55) == nil, "Громкий звук без VAD-речи отсекается")
        expect(APIAudioFilter.retainedRange(pcm: voicedPCM, segments: [[0,1600]], threshold: -55) == 0..<3200, "Короткая речь сохраняется без изменения отсчётов")
        expect(APIAudioFilter.retainedRange(pcm: voicedPCM, segments: [[0,320]], threshold: -55) == nil, "Один короткий всплеск отсекается")
        let surrounded = Data(count: 16000) + voicedPCM + Data(count: 16000)
        expect(APIAudioFilter.retainedRange(pcm: surrounded, segments: [[8000,9600]], threshold: -55) == 9600..<25600, "Запас по краям ровно 200 мс, индексы в байтах")
        var lowPCM = Data()
        for _ in 0..<1600 { lowPCM.append(contentsOf: [32,0]) }
        expect(APIAudioFilter.retainedRange(pcm: lowPCM, segments: [[0,1600]], threshold: -55) == nil, "Тихая речь ниже порога отсекается")
        expect(APIAudioFilter.retainedRange(pcm: lowPCM, segments: [[0,1600]], threshold: -65) != nil, "Понижение порога сохраняет тихую речь")
        var filterSettings = apiFixtureSettings(); filterSettings.apiEnabled = true; filterSettings.apiPort = port(); filterSettings.apiImproveText = true
        let filteringBackend = Backend(), fixture = FilterFixture()
        var filteredAI = 0
        let filteringService = LocalAPIService(engine: filteringBackend, audioFilter: fixture, loadSettings: { filterSettings }, correct: { _,_,_,done in filteredAI += 1; done(.success("unexpected")); return {} })
        filteringService.configure(filterSettings)
        wait("API с фильтром готов") { filteringService.health()["status"] as? String == "ready" }
        let dropped = fetch(request(filterSettings.apiPort))
        expect(dropped.0 == 200 && dropped.1["text"] as? String == "" && filteringBackend.calls.isEmpty && filteredAI == 0,
               "Отсев VAD возвращает пустой 200 без ASR и AI")
        fixture.fail = true
        expect(fetch(request(filterSettings.apiPort)).0 == 503, "Сбой VAD возвращает 503, а не пустой текст")
        filteringService.stop()
        let binary = body()
        let wire = Data("POST \(LocalAPIWire.transcriptionPath) HTTP/1.1\r\nContent-Type: multipart/form-data; boundary=fixture\r\nContent-Length: \(binary.count)\r\n\r\n".utf8) + binary
        let incomplete = try LocalAPIWire.request(wire.prefix(20), receivedAt: 0)
        expect(incomplete == nil, "Неполный заголовок ожидает продолжения")
        let parsed = try LocalAPIWire.request(wire, receivedAt: 0)!
        let decoded = try LocalAPIWire.audio(parsed)
        expect(decoded == Data(repeating: 1, count: 3200), "Multipart сохраняет бинарный PCM без строковых преобразований")
        let badWires = [
            "POST / HTTP/1.1\r\nContent-Length: 1\r\nContent-Length: 1\r\n\r\nx",
            "POST / HTTP/1.1\r\nContent-Length: 1048577\r\n\r\n",
            "POST / HTTP/1.1\r\nTransfer-Encoding: chunked\r\n\r\n",
            "GET / HTTP/1.1\r\nOrigin: https://example.test\r\n\r\n"
        ]
        for wire in badWires {
            do { _ = try LocalAPIWire.request(Data(wire.utf8), receivedAt: 0); expect(false,"Некорректный HTTP отклоняется") }
            catch { expect(true,"HTTP-валидация") }
        }
        var stereo = LiveTranscriber.wav(pcm: Data(repeating: 0, count: 3200)); stereo[22] = 2
        do { _ = try LocalAPIWire.pcm(from: stereo); expect(false,"Стерео отклоняется") } catch { expect(true,"WAV-валидация") }

        var settings = apiFixtureSettings(); settings.apiAudioFilterEnabled = false; settings.apiEnabled = true; settings.apiPort = port(); settings.language = "ru"
        let backend = Backend()
        var aiCalls = 0
        let service = LocalAPIService(engine: backend, loadSettings: { settings }, correct: { text, profile, key, completion in
            aiCalls += 1; completion(.success("AI:"+text)); return {}
        })
        service.configure(settings)
        wait("API слушает loopback") { service.listening }
        let apiPort = settings.apiPort
        expect(fetch(request(apiPort, path: LocalAPIWire.healthPath, method: "GET", data: nil)).0 == 200, "Health готов")
        let raw = fetch(request(apiPort))
        expect(raw.0 == 200 && (raw.1["text"] as? String)?.hasPrefix("raw:whisper:ru:") == true && aiCalls == 0, "Raw API не вызывает AI")
        let silence = fetch(request(apiPort, data: body(pcm: Data(count: 32000))))
        expect(silence.0 == 200 && silence.1["text"] as? String == "", "Проверка ktalk на тишине возвращает пустой текст")
        expect(fetch(request(apiPort, data: body(model: "other-model"))).0 == 400, "Клиент не подменяет активную модель")
        expect(fetch(request(apiPort, path: "/missing", method: "GET", data: nil)).0 == 404, "Неизвестный путь отклоняется")
        expect(fetch(request(apiPort, method: "GET", data: nil)).0 == 405, "Неверный метод отклоняется")

        settings.whisperModelDirs = [fixtureDir.path]; settings.whisperModelPath = q5.path
        settings.apiRecognitionModel = .whisper(q8.path)
        service.configure(settings)
        expect(fetch(request(apiPort)).0 == 200 && backend.calls.last?.whisperModelPath == q8.path,
               "API использует Q8 при Q5 в приложении")
        let healthQ8 = fetch(request(apiPort, path: LocalAPIWire.healthPath, method: "GET", data: nil))
        expect(healthQ8.0 == 200 && healthQ8.1["model"] as? String == LocalAPIService.modelName(settings), "Health показывает выбранную модель API")
        let stopsBeforeAppChange = backend.shutdowns
        settings.recognitionTechnology = .fluidAudio; settings.fluidModel = .parakeet
        service.configure(settings)
        expect(fetch(request(apiPort)).0 == 200 && backend.calls.last?.recognitionTechnology == .whisper
               && backend.shutdowns == stopsBeforeAppChange, "Смена технологии диктовки не перезапускает фиксированную модель API")

        backend.delay = 0.2
        let beforeSwitch = backend.calls.count
        var oldModelRequestFinished = false
        session.dataTask(with: request(apiPort)) { _, response, _ in
            DispatchQueue.main.async { oldModelRequestFinished = (response as? HTTPURLResponse)?.statusCode == 200 }
        }.resume()
        wait("Запрос на Q8 начал работу") { backend.calls.count > beforeSwitch }
        settings.apiRecognitionModel = .whisper(q5.path)
        let stopsBeforeSave = backend.shutdowns
        service.configure(settings)
        var oldModelSettings = settings; oldModelSettings.apiRecognitionModel = .whisper(q8.path)
        expect(service.loadedModelDescription?.contains(LocalAPIService.modelName(oldModelSettings)) == true,
               "Во время запроса показана загруженная прежняя модель, а не новый сохранённый выбор")
        expect(fetch(request(apiPort)).0 == 200 && oldModelRequestFinished
               && backend.calls[beforeSwitch].whisperModelPath == q8.path && backend.calls.last?.whisperModelPath == q5.path,
               "Текущий запрос сохраняет Q8, следующий использует сохранённый Q5")
        expect(backend.shutdowns == stopsBeforeSave, "Сохранение модели во время запроса не отменяет текущую работу")
        backend.delay = 0.01
        settings.apiRecognitionModel = .whisper(q8.path); service.configure(settings)
        try FileManager.default.removeItem(at: q8)
        let beforeMissing = backend.calls.count
        let missing = fetch(request(apiPort))
        expect(missing.0 == 503 && backend.calls.count == beforeMissing && service.status.contains("недоступна"),
               "Удалённая модель даёт понятный 503 без подмены или ASR")
        expect(fetch(request(apiPort, path: LocalAPIWire.healthPath, method: "GET", data: nil)).0 == 503,
               "Health недоступной модели не сообщает ready")
        try weights.write(to: q8)
        expect(fetch(request(apiPort)).0 == 200 && backend.calls.last?.whisperModelPath == q8.path,
               "Возвращённая модель снова работает без смены выбора")
        if FluidModelStore.supported {
            settings.recognitionTechnology = .whisper; settings.apiRecognitionModel = .fluidAudio(.nemotron)
            service.configure(settings)
            expect(fetch(request(apiPort)).0 == 200 && backend.calls.last?.recognitionTechnology == .fluidAudio
                   && backend.calls.last?.fluidModel == .nemotron && settings.recognitionTechnology == .whisper,
                   "FluidAudio API работает независимо от Whisper диктовки")
        }
        settings.apiRecognitionModel = .application; settings.recognitionTechnology = .whisper
        service.configure(settings)
        expect(fetch(request(apiPort)).0 == 200 && backend.calls.last?.whisperModelPath == q5.path,
               "Как в приложении возвращает наследование модели")

        backend.delay = 0.15
        var first: String?
        session.dataTask(with: request(apiPort)) { data, _, _ in
            let text = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }?["text"] as? String
            DispatchQueue.main.async { first = text }
        }.resume()
        let previous = backend.calls.count
        wait("Первый запрос начал ASR") { backend.calls.count > previous }
        settings.language = "en"; settings.speechVocabulary = ["Runvoice"]; settings.apiImproveText = true
        settings.recognitionTechnology = .fluidAudio; settings.fluidModel = .parakeet
        let next = fetch(request(apiPort))
        expect(first?.hasPrefix("raw:whisper:ru:") == true, "Текущий запрос сохраняет исходный профиль")
        expect(next.1["text"] as? String == "AI:raw:fluidaudio:en:Runvoice" && aiCalls == 1, "Следующий запрос использует новый движок, язык, словарь и флаг AI")
        expect(settings.dictationProviderID != nil, "API не изменяет настройку AI обычной диктовки")
        Keychain.testFailure = { operation, _ in operation == .read }
        let failedAIKey = fetch(request(apiPort))
        let silentWithFailedAIKey = fetch(request(apiPort, data: body(pcm: Data(count: 32000))))
        Keychain.testFailure = nil
        expect(failedAIKey.0 == 502 && aiCalls == 1 && silentWithFailedAIKey.0 == 200,
               "Ошибка Keychain не запускает AI-правку API и не ломает проверку на тишине")
        settings.apiImproveText = false

        backend.delay = 1
        let oldCalls = backend.calls.count
        let oldStops = backend.shutdowns
        let cancelled = session.dataTask(with: request(apiPort)) { _,_,_ in }
        cancelled.resume()
        wait("Отменяемый запрос начал ASR") { backend.calls.count > oldCalls }
        cancelled.cancel()
        wait("Отмена HTTP останавливает только API-движок") { backend.shutdowns > oldStops }
        backend.delay = 0.01
        expect(fetch(request(apiPort)).0 == 200, "Следующий запрос работает после отмены")

        backend.delay = 1
        var statuses: [Int] = []
        let tasks = (0..<12).map { _ -> URLSessionDataTask in
            let task = session.dataTask(with: request(apiPort)) { _, response, _ in
                DispatchQueue.main.async { statuses.append((response as? HTTPURLResponse)?.statusCode ?? 0) }
            }; task.resume(); return task
        }
        wait("Переполнение очереди возвращает 429") { statuses.contains(429) }
        tasks.forEach { $0.cancel() }
        spin(0.3)
        service.stop(); spin(0.1)

        let deadlineBackend = Backend(); deadlineBackend.delay = 1
        settings.apiPort = port()
        let deadlineService = LocalAPIService(engine: deadlineBackend, loadSettings: { settings }, requestDeadline: 0.10)
        deadlineService.configure(settings)
        wait("API для проверки deadline запущен") { deadlineService.listening }
        expect(fetch(request(settings.apiPort)).0 == 504 && deadlineBackend.shutdowns > 0, "Общий deadline отменяет запрос и возвращает 504")
        deadlineService.stop(); spin(0.1)

        // Запрос настоящей клиентской функции из соседнего проекта, без его изменения.
        settings.apiPort = apiPort; settings.recognitionTechnology = .whisper; settings.language = "ru"; settings.speechVocabulary = []
        backend.delay = 0.01
        service.configure(settings)
        wait("API для реального Node-клиента готов") { service.listening }
        let source = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("ktalk-assist/src/speech-service.mjs")
        if FileManager.default.fileExists(atPath: source.path) {
            let script = Paths.state.appendingPathComponent("ktalk-client.mjs")
            let js = "import {transcribeService} from \(String(data: try JSONEncoder().encode(source.absoluteString), encoding: .utf8)!);\nconst text=await transcribeService(Buffer.alloc(3200,1),{endpoint:'http://127.0.0.1:\(apiPort)\(LocalAPIWire.transcriptionPath)',model:'runvoice-active'});if(!text.startsWith('raw:whisper:ru:'))throw Error('Unexpected response');console.log('OK: ktalk-assist transcribeService');"
            try js.write(to: script, atomically: true, encoding: .utf8)
            var finished: Int32?
            DispatchQueue.global().async {
                let child = Process(); child.executableURL = URL(fileURLWithPath: "/usr/bin/env"); child.arguments = ["node",script.path]
                do { try child.run(); child.waitUntilExit(); DispatchQueue.main.async { finished = child.terminationStatus } }
                catch { DispatchQueue.main.async { finished = -1 } }
            }
            wait("Node-клиент завершился") { finished != nil }
            expect(finished == 0, "Настоящая функция ktalk-assist совместима с API")
        } else { print("SKIP: соседний ktalk-assist недоступен") }
        // Занятый публичный порт не останавливает действующий сервис.
        let competitor = LocalAPIService(engine: Backend(), loadSettings: { settings })
        competitor.configure(settings)
        wait("Конфликт порта виден в состоянии") { competitor.status.hasPrefix("Ошибка") }
        expect(fetch(request(apiPort)).0 == 200, "Чужой listener при конфликте порта не затрагивается")
        competitor.stop()

        // Перезапуск заменяет listener на том же порту и завершает старую очередь.
        var restartSettings = settings
        restartSettings.apiPort = port()
        restartSettings.apiImproveText = false
        let restartBackend = Backend()
        let restarting = LocalAPIService(engine: restartBackend, loadSettings: { restartSettings })
        restarting.configure(restartSettings)
        wait("API для перезапуска слушает") { restarting.listening }
        expect(checkConnection(restarting) == .ready, "Проверка соединения получает готовность через HTTP")
        restartBackend.delay = 4
        var interrupted: [Int] = []
        for _ in 0..<2 {
            session.dataTask(with: request(restartSettings.apiPort)) { _, response, _ in
                DispatchQueue.main.async { interrupted.append((response as? HTTPURLResponse)?.statusCode ?? 0) }
            }.resume()
        }
        wait("Есть активный и ожидающий запросы") { restarting.health()["queued"] as? Int == 1 }
        let previousConnection = restarting.connectionID
        restarting.restart()
        expect(restarting.isRestarting && !restarting.listening && restarting.connectionID != previousConnection,
               "Перезапуск инвалидирует старое соединение до повторного открытия порта")
        wait("Оба запроса завершены при остановке") { interrupted.count == 2 }
        expect(interrupted.allSatisfy { $0 == 503 || $0 == 0 } && restartBackend.calls.count == 1,
               "Активный запрос прерван, очередь не поступила в ASR")
        wait("API снова слушает тот же порт") { restarting.listening }
        restartBackend.delay = 0.01
        expect(checkConnection(restarting) == .ready && fetch(request(restartSettings.apiPort)).0 == 200,
               "После прогрева проверка и распознавание снова работают")
        restartBackend.fail = true
        restarting.restart()
        wait("Прогрев после перезапуска завершился ошибкой") { restarting.status.hasPrefix("Ошибка прогрева") }
        expect(checkConnection(restarting) == .unavailable, "Проверка различает ответ API 503 и отсутствие соединения")

        restarting.restart()
        restartSettings.apiEnabled = false
        restarting.configure(restartSettings)
        expect(checkConnection(restarting) == .unreachable && restarting.status == "Выключен",
               "Выключение отменяет повторный запуск listener")

        let blockedPort = port()
        let blocker = LocalAPIHTTPServer()
        var blocked = false
        blocker.onState = { blocked = $0 == "listening" }
        try blocker.start(port: UInt16(blockedPort))
        wait("Тестовый listener занял порт") { blocked }
        restartSettings.apiEnabled = true
        restartSettings.apiPort = blockedPort
        restartBackend.fail = false
        restarting.configure(restartSettings)
        wait("API сообщает о занятом порте") { restarting.status.hasPrefix("Ошибка запуска") }
        expect(checkConnection(restarting) == .unreachable, "Проверка не использует чужой listener")
        var released = false
        blocker.stop { released = true }
        wait("Тестовый listener освободил порт") { released }
        restarting.restart()
        wait("Повторный запуск занимает освобождённый порт") { restarting.listening }
        expect(checkConnection(restarting) == .ready, "API восстановился после ошибки занятого порта")
        restarting.stop()

        // Ошибки AI не записывают тело ответа, отмена закрывает его HTTP-запрос.
        let aiServer = LocalAPIHTTPServer()
        let aiPort = port()
        var aiListening = false
        var holdAI = false
        var aiStatus = 200
        var validAIReply = false
        var aiDisconnected = false
        var aiReceived = false
        aiServer.onState = { state in aiListening = state == "listening" }
        aiServer.onRequest = { _, reply in
            DispatchQueue.main.async {
                aiReceived = true
                if !holdAI {
                    if validAIReply {
                        reply(aiStatus, ["choices": [["message": ["content": "PRIVATE_AI_RESULT"]]]])
                    } else {
                        reply(aiStatus, ["private": "PRIVATE_API_ERROR_BODY"])
                    }
                }
            }
            return { DispatchQueue.main.async { aiDisconnected = true } }
        }
        try aiServer.start(port: UInt16(aiPort))
        wait("Тестовый AI endpoint запущен") { aiListening }
        let provider = AIProvider(name: "PRIVATE_PROFILE_NAME", kind: .openai, model: "PRIVATE_MODEL_NAME", baseURL: "http://127.0.0.1:\(aiPort)/v1")
        var aiResult: Result<String, Error>?
        AIClient.generate(provider: provider, system: "PRIVATE_API_PROMPT", text: "PRIVATE_API_TRANSCRIPT",
                          apiKey: "fixture-only", logDetails: true) { aiResult = $0 }
        wait("Ошибка AI разобрана") { aiResult != nil }
        wait("Журнал получил запись AI") {
            ((try? String(contentsOf: Log.url, encoding: .utf8)) ?? "").contains("class=bad-response")
        }
        let log = (try? String(contentsOf: Log.url, encoding: .utf8)) ?? ""
        expect(log.contains("class=bad-response"), "Журнал содержит класс ошибки AI")
        expect(!["PRIVATE_API_ERROR_BODY", "PRIVATE_API_PROMPT", "PRIVATE_API_TRANSCRIPT",
                  "PRIVATE_PROFILE_NAME", "PRIVATE_MODEL_NAME", "fixture-only"].contains { log.contains($0) },
               "В журнал не попадают тело ответа, данные запроса и название профиля")
        validAIReply = true
        var success: String?
        AIClient.generate(provider: provider, system: "PRIVATE_API_PROMPT", text: "PRIVATE_API_TRANSCRIPT",
                          apiKey: "fixture-only", logDetails: true) { success = try? $0.get() }
        wait("Успешная AI-правка завершена") { success != nil }
        let successLog = try String(contentsOf: Log.url, encoding: .utf8)
        expect(success == "PRIVATE_AI_RESULT" && !successLog.contains("PRIVATE_AI_RESULT") &&
               successLog.contains("ai: kind=openai elapsed="),
               "Результат остаётся у вызывающего кода, журнал содержит только метрики")
        validAIReply = false
        aiReceived = false
        Keychain.testFailure = { operation, account in operation == .read && account == provider.keychainAccount }
        var noKeyError: String?
        AIClient.generate(provider: provider, system: "fixture", text: "fixture", logDetails: false) {
            if case .failure(let error) = $0 { noKeyError = error.localizedDescription }
        }
        wait("Ошибка получения ключа разобрана") { noKeyError != nil }
        Keychain.testFailure = nil
        expect(noKeyError == "Не удалось прочитать ключ из Связки ключей." && !aiReceived,
               "Ошибка чтения ключа не отправляет HTTP-запрос без авторизации")

        let expectedErrors: [(Int, String)] = [
            (401, "Ключ отклонён: проверьте API-ключ профиля."),
            (403, "Ключ отклонён: проверьте API-ключ профиля."),
            (404, "Модель не найдена: проверьте профиль."),
            (500, "Сервис провайдера недоступен, попробуйте позже."),
            (418, "Провайдер вернул ошибку 418.")
        ]
        for (status, expected) in expectedErrors {
            aiStatus = status
            var message: String?
            AIClient.generate(provider: provider, system: "fixture", text: "fixture",
                              apiKey: "fixture-only", logDetails: false) { result in
                if case .failure(let error) = result { message = error.localizedDescription }
            }
            wait("Ошибка \(status) разобрана") { message != nil }
            expect(message == expected, "HTTP \(status) даёт понятный текст")
        }
        aiStatus = 200
        var networkMessage: String?
        let offlineProvider = AIProvider(name: "Offline", kind: .openai, model: "fixture",
                                         baseURL: "http://127.0.0.1:1/v1")
        AIClient.generate(provider: offlineProvider, system: "fixture", text: "fixture",
                          apiKey: "fixture-only", logDetails: false) { result in
            if case .failure(let error) = result { networkMessage = error.localizedDescription }
        }
        wait("Сетевая ошибка разобрана") { networkMessage != nil }
        expect(networkMessage == "Нет связи с провайдером: проверьте сеть.",
               "Недоступная сеть даёт понятный текст")
        aiStatus = 404
        var loggedResult: Result<String, Error>?
        AIClient.generate(provider: provider, system: "PRIVATE_API_PROMPT", text: "PRIVATE_API_TRANSCRIPT",
                          apiKey: "fixture-only", logDetails: true) { loggedResult = $0 }
        wait("Ошибка 404 записана в журнал") {
            ((try? String(contentsOf: Log.url, encoding: .utf8)) ?? "").contains("status=404 class=notfound")
        }
        let logged = (try? String(contentsOf: Log.url, encoding: .utf8)) ?? ""
        expect(logged.contains("status=404 class=notfound"), "Журнал содержит код и класс 404")
        expect(!logged.contains("PRIVATE_API_ERROR_BODY"), "Тело ответа провайдера не пишется в журнал")
        expect(!logged.contains("PRIVATE_API_PROMPT") && !logged.contains("PRIVATE_API_TRANSCRIPT"),
               "Текст запроса не пишется в журнал")
        expect(loggedResult != nil, "Ошибка 404 разобрана")

        // API-правка возвращает классифицированную причину внешнему клиенту.
        var improveSettings = apiFixtureSettings()
        improveSettings.apiEnabled = true
        improveSettings.apiPort = port()
        improveSettings.apiImproveText = true
        improveSettings.apiAudioFilterEnabled = false
        improveSettings.providers[0].baseURL = "http://127.0.0.1:\(aiPort)/v1"
        let improveBackend = Backend()
        let improveService = LocalAPIService(engine: improveBackend, loadSettings: { improveSettings })
        improveService.configure(improveSettings)
        wait("API с AI слушает") { improveService.listening }
        wait("API с AI готов") { improveService.health()["status"] as? String == "ready" }
        aiStatus = 404
        let aiHTTP = fetch(request(improveSettings.apiPort))
        let aiMessage = (aiHTTP.1["error"] as? [String: Any])?["message"] as? String
        expect(aiHTTP.0 == 502 && aiMessage == "Модель не найдена: проверьте профиль.",
               "API-правка возвращает причину ошибки AI")
        improveService.stop()
        aiStatus = 200

        holdAI = true; aiReceived = false; aiDisconnected = false
        let abortAI = AIClient.generate(provider: provider, system: "fixture", text: "fixture", apiKey: "fixture-only", logDetails: false) { _ in }
        wait("Отменяемый AI запрос принят") { aiReceived }
        abortAI()
        wait("Отмена AI закрывает HTTP-запрос") { aiDisconnected }
        aiServer.stop()
        service.stop(); session.invalidateAndCancel()
        print("OK: \(checks) проверок локального API, multipart, профилей, AI, очереди, отмены и deadline")
    }
}
