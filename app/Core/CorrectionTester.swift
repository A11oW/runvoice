import Foundation

/// Одноразовый вызов выбранного AI-провайдера.
enum AIClient {
    enum AIError: LocalizedError {
        case noProvider
        case noBaseURL
        case invalidBaseURL(String)
        case unauthorized
        case notFound
        case serverUnavailable(Int)
        case httpStatus(Int)
        case network
        case badResponse
        case emptyAnswer

        var errorDescription: String? {
            switch self {
            case .noProvider: return "Не выбран AI-провайдер"
            case .noBaseURL: return "Не задан базовый URL для своего API"
            case .invalidBaseURL(let text): return text
            case .unauthorized: return "Ключ отклонён: проверьте API-ключ профиля."
            case .notFound: return "Модель не найдена: проверьте профиль."
            case .serverUnavailable: return "Сервис провайдера недоступен, попробуйте позже."
            case .httpStatus(let code): return "Провайдер вернул ошибку \(code)."
            case .network: return "Нет связи с провайдером: проверьте сеть."
            case .badResponse: return "Некорректный ответ провайдера."
            case .emptyAnswer: return "Модель вернула пустой ответ"
            }
        }

        /// Дополнение для журнала: код и класс ошибки без тела ответа.
        var logDetail: String {
            switch self {
            case .unauthorized: return "status=401 class=auth"
            case .notFound: return "status=404 class=notfound"
            case .serverUnavailable(let code): return "status=\(code) class=server"
            case .httpStatus(let code): return "status=\(code) class=http"
            case .network: return "class=network"
            case .badResponse: return "class=bad-response"
            case .emptyAnswer: return "class=empty-answer"
            case .noProvider, .noBaseURL, .invalidBaseURL: return "class=configuration"
            }
        }
    }

    @discardableResult
    static func generate(provider: AIProvider,
                         system: String,
                         text: String,
                         apiKey: String? = nil,
                         logDetails: Bool = true,
                         completion: @escaping (Result<String, Error>) -> Void) -> () -> Void {
        let cancellation = AIRequestCancellation()
        let started = Date()
        let kind = provider.kind.rawValue
        let timedCompletion: (Result<String, Error>) -> Void = { result in
            guard cancellation.complete() else { return }
            let elapsed = Int(Date().timeIntervalSince(started) * 1000)
            if logDetails {
                switch result {
                case .success:
                    Log.write("ai: provider=\(provider.displayTitle) kind=\(kind) model=\(provider.model) elapsed=\(elapsed)ms")
                case .failure(let error):
                    let message = error.localizedDescription
                        .replacingOccurrences(of: "\n", with: " ")
                    let detail = (error as? AIError)?.logDetail ?? "class=unknown"
                    Log.write("ai: provider=\(provider.displayTitle) kind=\(kind) model=\(provider.model) elapsed=\(elapsed)ms \(detail) error=\(message.prefix(200))")
                }
            }
            completion(result)
        }

        func launch() {
            switch provider.kind {
            case .openai:
                let base: String
                do {
                    base = try AIProviderURL.validateBase(provider.baseURL)
                } catch {
                    finish(.failure(AIError.invalidBaseURL(error.localizedDescription)), timedCompletion)
                    return
                }
                openAIRequest(provider: provider, system: system, text: text,
                              baseURL: base, apiKey: apiKey, cancellation: cancellation, completion: timedCompletion)
            case .anthropic:
                let base: String
                do {
                    base = try AIProviderURL.validateBase(provider.baseURL)
                } catch {
                    finish(.failure(AIError.invalidBaseURL(error.localizedDescription)), timedCompletion)
                    return
                }
                anthropicRequest(provider: provider, system: system, text: text,
                                 baseURL: base, apiKey: apiKey, cancellation: cancellation, completion: timedCompletion)
            }
        }
        launch()
        return { cancellation.cancel() }
    }

    private static func openAIRequest(provider: AIProvider,
                                      system: String,
                                      text: String,
                                      baseURL: String,
                                      apiKey: String?,
                                      cancellation: AIRequestCancellation,
                                      completion: @escaping (Result<String, Error>) -> Void) {
        let urlString: String
        if baseURL.hasSuffix("/chat/completions") {
            urlString = baseURL
        } else {
            urlString = baseURL.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/chat/completions"
        }
        guard let url = URL(string: urlString) else {
            finish(.failure(AIError.badResponse), completion)
            return
        }

        let payload: [String: Any] = [
            "model": provider.model.isEmpty ? "deepseek-flash" : provider.model,
            "temperature": 0,
            "messages": [
                ["role": "system", "content": system],
                ["role": "user", "content": "<text>\(text)</text>"],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            finish(.failure(AIError.badResponse), completion)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        let key = requestKey(apiKey, provider: provider)
        if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
        request.httpBody = data

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                finish(.failure(transportError(error)), completion)
                return
            }
            if let failure = httpFailure(response) {
                finish(.failure(failure), completion)
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let choices = json["choices"] as? [[String: Any]],
                  let message = choices.first?["message"] as? [String: Any],
                  let text = message["content"] as? String else {
                finish(.failure(AIError.badResponse), completion)
                return
            }
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                finish(.failure(AIError.emptyAnswer), completion)
                return
            }
            finish(.success(text), completion)
        }
        cancellation.register { task.cancel() }
        task.resume()
    }

    private static func anthropicRequest(provider: AIProvider,
                                         system: String,
                                         text: String,
                                         baseURL: String,
                                         apiKey: String?,
                                         cancellation: AIRequestCancellation,
                                         completion: @escaping (Result<String, Error>) -> Void) {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while base.hasSuffix("/") { base.removeLast() }
        let urlString: String
        if base.hasSuffix("/v1/messages") || base.hasSuffix("/messages") {
            urlString = base
        } else if base.hasSuffix("/v1") {
            urlString = base + "/messages"
        } else {
            urlString = base + "/v1/messages"
        }
        guard let url = URL(string: urlString) else {
            finish(.failure(AIError.badResponse), completion)
            return
        }

        let payload: [String: Any] = [
            "model": provider.model.isEmpty ? "claude-sonnet-4-20250514" : provider.model,
            "max_tokens": 4096,
            "temperature": 0,
            "system": system,
            "messages": [
                ["role": "user", "content": "<text>\(text)</text>"],
            ],
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: payload) else {
            finish(.failure(AIError.badResponse), completion)
            return
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 90
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        let key = requestKey(apiKey, provider: provider)
        if let key {
            request.setValue(key, forHTTPHeaderField: "x-api-key")
        }
        request.httpBody = data

        let task = session.dataTask(with: request) { data, response, error in
            if let error {
                finish(.failure(transportError(error)), completion)
                return
            }
            if let failure = httpFailure(response) {
                finish(.failure(failure), completion)
                return
            }
            guard let data,
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let blocks = json["content"] as? [[String: Any]] else {
                finish(.failure(AIError.badResponse), completion)
                return
            }
            let text = blocks.compactMap { $0["text"] as? String }.joined()
            guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                finish(.failure(AIError.emptyAnswer), completion)
                return
            }
            finish(.success(text), completion)
        }
        cancellation.register { task.cancel() }
        task.resume()
    }

    private static func transportError(_ error: Error) -> AIError {
        .network
    }

    /// Классификация HTTP-ответа без разбора тела: тело в интерфейс и лог не попадает.
    private static func httpFailure(_ response: URLResponse?) -> AIError? {
        guard let http = response as? HTTPURLResponse else { return nil }
        let code = http.statusCode
        if (200..<300).contains(code) { return nil }
        switch code {
        case 401, 403: return .unauthorized
        case 404: return .notFound
        case 500...599: return .serverUnavailable(code)
        default: return .httpStatus(code)
        }
    }

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 90
        return URLSession(configuration: configuration,
                          delegate: RedirectGuard(),
                          delegateQueue: nil)
    }()

    private static func requestKey(_ explicit: String?, provider: AIProvider) -> String? {
        if let explicit { return sanitizedKey(explicit) }
        return sanitizedKey(Keychain.value(for: provider.keychainAccount))
            ?? sanitizedKey(ProcessInfo.processInfo.environment["OC_API_KEY"])
    }

    private static func sanitizedKey(_ value: String?) -> String? {
        guard let value else { return nil }
        let key = value
            .replacingOccurrences(of: "\r", with: "")
            .replacingOccurrences(of: "\n", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return key.isEmpty ? nil : key
    }

    private static func finish(_ result: Result<String, Error>,
                               _ completion: @escaping (Result<String, Error>) -> Void) {
        DispatchQueue.main.async { completion(result) }
    }
}

/// Проверка выбранного профиля/промпта на тестовой фразе.
enum CorrectionTester {
    static let sample = "это проверка связи с моделью, проверка связи"

    static func test(provider: AIProvider,
                     prompt: String,
                     apiKey: String? = nil,
                     completion: @escaping (Result<String, Error>) -> Void) {
        let system = prompt.isEmpty ? DefaultPrompts.fix : prompt
        AIClient.generate(provider: provider, system: system, text: sample,
                          apiKey: apiKey, completion: completion)
    }
}


private final class RedirectGuard: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession,
                    task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        guard let original = task.originalRequest?.url,
              let target = request.url,
              original.scheme?.lowercased() == target.scheme?.lowercased(),
              original.host?.lowercased() == target.host?.lowercased(),
              original.port == target.port,
              (try? AIProviderURL.validateBase(target.absoluteString)) != nil else {
            completionHandler(nil)
            return
        }
        completionHandler(request)
    }
}

/// Отмена используется API; существующие вызовы GUI могут игнорировать возвращённую функцию.
private final class AIRequestCancellation {
    private let lock = NSLock()
    private var cancelled = false
    private var finished = false
    private var actions: [() -> Void] = []
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return cancelled }
    func register(_ action: @escaping () -> Void) {
        lock.lock()
        if finished { lock.unlock(); return }
        if cancelled { lock.unlock(); action(); return }
        actions.append(action); lock.unlock()
    }
    func cancel() {
        lock.lock(); cancelled = true
        let pending = actions; actions.removeAll(); lock.unlock()
        pending.forEach { $0() }
    }
    func complete() -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard !cancelled, !finished else { return false }
        finished = true; actions.removeAll()
        return true
    }
}

