import Foundation
import Security

nonisolated struct AgentAPIProfile: Sendable {
    static let defaultGeminiModel = "gemini-3.5-flash-lite"

    let provider: AgentProvider
    let endpoint: URL
    let model: String
    let keyAccount: String
    let effort: AgentEffort

    static func make(
        provider: AgentProvider, address: String, model: String, effort: AgentEffort
    ) throws -> AgentAPIProfile {
        let model = model.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !model.isEmpty, model.rangeOfCharacter(from: .controlCharacters) == nil else { throw AgentError.invalidModel }

        guard AgentModelOptions.efforts(for: provider, model: model).contains(effort) else {
            throw AgentError.invalidEffort
        }

        if provider == .gemini {
            let name = model.hasPrefix("models/") ? String(model.dropFirst("models/".count)) : model
            guard name.range(of: "\\A[A-Za-z0-9._-]+\\z", options: .regularExpression) != nil,
                  let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(name):generateContent")
            else { throw AgentError.invalidModel }
            return AgentAPIProfile(provider: provider, endpoint: url, model: name, keyAccount: "gemini", effort: effort)
        }

        guard provider == .customAPI else { throw AgentError.invalidEndpoint }
        let destination = try customDestination(address: address)
        return AgentAPIProfile(
            provider: provider, endpoint: destination.endpoint, model: model,
            keyAccount: destination.keyAccount, effort: effort
        )
    }

    static func customDestination(address: String) throws -> (endpoint: URL, keyAccount: String) {
        let address = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: address),
              let scheme = components.scheme?.lowercased(),
              let host = components.host?.lowercased(), !host.isEmpty,
              components.user == nil, components.password == nil, components.fragment == nil
        else { throw AgentError.invalidEndpoint }
        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host)
        guard scheme == "https" || (scheme == "http" && loopback) else { throw AgentError.invalidEndpoint }
        let credentialParameters: Set<String> = ["key", "api_key", "apikey", "api-key", "access_token", "token"]
        guard components.queryItems?.contains(where: { credentialParameters.contains($0.name.lowercased()) }) != true
        else { throw AgentError.invalidEndpoint }

        let path = components.percentEncodedPath.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if path.isEmpty {
            components.percentEncodedPath = "/v1/chat/completions"
        } else if path == "chat/completions" || path.hasSuffix("/chat/completions") {
            components.percentEncodedPath = "/" + path
        } else {
            components.percentEncodedPath = "/" + path + "/chat/completions"
        }
        guard let url = components.url else { throw AgentError.invalidEndpoint }
        let port = components.port ?? (scheme == "https" ? 443 : 80)
        return (url, "custom:\(scheme)://\(host):\(port)")
    }
}

nonisolated enum AgentKeychain {
    private static func query(for account: String) -> [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: "rya.FrameLens.agent-api-key",
            kSecAttrAccount as String: account,
        ]
    }

    static func key(for account: String) throws -> String? {
        var query = query(for: account)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw AgentError.keychain(status) }
        guard let data = item as? Data, let key = String(data: data, encoding: .utf8) else {
            throw AgentError.keychain(errSecDecode)
        }
        return key
    }

    static func save(_ key: String, for account: String) throws {
        let query = query(for: account)
        let data: [String: Any] = [kSecValueData as String: Data(key.utf8)]
        let status = SecItemUpdate(query as CFDictionary, data as CFDictionary)
        if status == errSecSuccess { return }
        guard status == errSecItemNotFound else { throw AgentError.keychain(status) }

        let item = query.merging(data) { _, value in value }
        let added = SecItemAdd(item as CFDictionary, nil)
        guard added == errSecSuccess else { throw AgentError.keychain(added) }
    }

    static func remove(for account: String) throws {
        let status = SecItemDelete(query(for: account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw AgentError.keychain(status) }
    }
}

nonisolated struct APIScreenshotAgent: ScreenshotAgent {
    let profile: AgentAPIProfile
    let log: DebugLog

    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 305
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration, delegate: AgentRedirectPolicy(), delegateQueue: nil)
    }()

    @concurrent
    func answer(_ screenshot: ScreenshotRequest) async throws -> ScreenshotReply {
        try Task.checkCancellation()
        let request = try makeRequest(for: screenshot)
        let agent = profile.provider.rawValue
        log.info("agent.http.start", requestID: screenshot.id, details: "agent=\(agent)")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await Self.session.data(for: request)
        } catch let error as URLError {
            switch error.code {
            case .cancelled: throw CancellationError()
            case .timedOut: throw AgentError.timedOut
            default:
                log.error(
                    "agent.http.transport_failed", requestID: screenshot.id,
                    details: "agent=\(agent) code=\(error.code.rawValue)"
                )
                throw AgentError.network
            }
        }
        try Task.checkCancellation()
        guard let http = response as? HTTPURLResponse else { throw AgentError.invalidResponse }
        log.info(
            "agent.http.response", requestID: screenshot.id,
            details: "agent=\(agent) status=\(http.statusCode) bytes=\(data.count)"
        )
        try Self.checkStatus(http.statusCode, data: data, hasEffortOverride: profile.effort != .automatic)

        let result: String?
        let decoder = JSONDecoder()
        if profile.provider == .gemini {
            guard let reply = try? decoder.decode(GeminiReply.self, from: data) else { throw AgentError.invalidResponse }
            result = reply.candidates?.first?.content?.parts?
                .filter { $0.thought != true }.compactMap(\.text).joined(separator: "\n")
        } else {
            guard let reply = try? decoder.decode(CompletionReply.self, from: data) else { throw AgentError.invalidResponse }
            result = reply.choices.first?.message?.content
        }
        guard let text = result?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw AgentError.emptyResult
        }
        return ScreenshotReply(text: text)
    }

    private func makeRequest(for screenshot: ScreenshotRequest) throws -> URLRequest {
        var request = URLRequest(url: profile.endpoint, timeoutInterval: TimeInterval(profile.effort.timeoutSeconds))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        try Self.authorize(&request, provider: profile.provider, account: profile.keyAccount)
        var body: [String: Any]

        if profile.provider == .gemini {
            var contents: [[String: Any]] = []
            for turn in screenshot.history {
                try Task.checkCancellation()
                contents.append(try geminiMessage(turn.input))
                contents.append(["role": "model", "parts": [["text": turn.answer]]])
            }
            contents.append(try geminiMessage(screenshot.input))
            body = ["contents": contents]
            if profile.effort != .automatic {
                guard let thinking = GeminiThinking(model: profile.model.lowercased()) else { throw AgentError.invalidEffort }
                body["generationConfig"] = ["thinkingConfig": try thinking.configuration(for: profile.effort)]
            }
        } else {
            var messages: [[String: Any]] = []
            for turn in screenshot.history {
                try Task.checkCancellation()
                messages.append(try completionMessage(turn.input))
                messages.append(["role": "assistant", "content": turn.answer])
            }
            messages.append(try completionMessage(screenshot.input))
            body = ["model": profile.model, "stream": false, "messages": messages]
            if profile.effort != .automatic { body["reasoning_effort"] = profile.effort.rawValue }
        }
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    @concurrent
    static func listModels(provider: AgentProvider, address: String, key: String) async throws -> [AgentModelOption] {
        if provider == .gemini {
            var components = URLComponents(string: "https://generativelanguage.googleapis.com/v1beta/models")!
            var options: [AgentModelOption] = []
            var nextPage: String?
            var seenPages: Set<String> = []
            repeat {
                try Task.checkCancellation()
                components.queryItems = [URLQueryItem(name: "pageSize", value: "100")]
                if let nextPage { components.queryItems?.append(URLQueryItem(name: "pageToken", value: nextPage)) }
                guard let url = components.url else { throw AgentError.invalidEndpoint }
                let data = try await modelIndex(at: url, provider: provider, account: "gemini", key: key)
                let page = try JSONDecoder().decode(GeminiModelIndex.self, from: data)
                for entry in page.models ?? [] {
                    let id = entry.name.hasPrefix("models/") ? String(entry.name.dropFirst(7)) : entry.name
                    guard id.hasPrefix("gemini-"), entry.supportedGenerationMethods?.contains("generateContent") == true,
                          !["-image", "-tts", "-live", "-audio"].contains(where: { id.contains($0) }) else { continue }
                    options.append(AgentModelOption(id: id, title: entry.displayName ?? id))
                }
                nextPage = page.nextPageToken.flatMap { $0.isEmpty ? nil : $0 }
                if let nextPage, !seenPages.insert(nextPage).inserted { throw AgentError.invalidResponse }
            } while nextPage != nil
            return uniqueModels(options)
        }

        guard provider == .customAPI else { throw AgentError.invalidEndpoint }
        let destination = try AgentAPIProfile.customDestination(address: address)
        guard var components = URLComponents(url: destination.endpoint, resolvingAgainstBaseURL: false) else {
            throw AgentError.invalidEndpoint
        }
        components.percentEncodedPath = String(components.percentEncodedPath.dropLast("chat/completions".count)) + "models"
        guard let url = components.url else { throw AgentError.invalidEndpoint }
        let data = try await modelIndex(at: url, provider: provider, account: destination.keyAccount, key: key)
        let page = try JSONDecoder().decode(CompletionModelIndex.self, from: data)
        return uniqueModels(page.data.map { AgentModelOption(id: $0.id, title: $0.id) })
    }

    private static func uniqueModels(_ options: [AgentModelOption]) -> [AgentModelOption] {
        var seen: Set<String> = []
        return options.filter { !$0.id.isEmpty && seen.insert($0.id).inserted }
            .sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending }
    }

    private static func modelIndex(at url: URL, provider: AgentProvider, account: String, key: String) async throws -> Data {
        var request = URLRequest(url: url, timeoutInterval: 15)
        try authorize(&request, provider: provider, account: account, enteredKey: key)
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw AgentError.invalidResponse }
        try checkStatus(http.statusCode, data: data)
        return data
    }

    private static func authorize(
        _ request: inout URLRequest, provider: AgentProvider, account: String, enteredKey: String = ""
    ) throws {
        let entered = enteredKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard entered.rangeOfCharacter(from: .controlCharacters) == nil else { throw AgentError.apiKeyRejected }
        let key: String? = entered.isEmpty ? try AgentKeychain.key(for: account) : entered
        if provider == .gemini {
            guard let key else { throw AgentError.apiKeyRequired }
            request.setValue(key, forHTTPHeaderField: "x-goog-api-key")
        } else if let key {
            request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
        }
    }

    private static func checkStatus(_ status: Int, data: Data, hasEffortOverride: Bool = false) throws {
        switch status {
        case 200...299: return
        case 401, 403: throw AgentError.apiKeyRejected
        case 413: throw AgentError.payloadTooLarge
        case 429: throw AgentError.rateLimited
        default:
            if hasEffortOverride, [400, 422].contains(status),
               let detail = try? JSONDecoder().decode(AgentAPIErrorReply.self, from: data).error {
                let text = [detail.param, detail.message].compactMap { $0?.lowercased() }.joined(separator: " ")
                if ["reasoning_effort", "thinkingconfig", "thinking level", "thinking budget"].contains(where: { text.contains($0) }) {
                    throw AgentError.invalidEffort
                }
            }
            throw AgentError.httpStatus(status)
        }
    }

    private func geminiMessage(_ input: ChatInput) throws -> [String: Any] {
        var parts: [[String: Any]] = [["text": input.prompt]]
        for image in try input.preparedImages() {
            try Task.checkCancellation()
            parts.append(["inlineData": ["mimeType": image.mimeType, "data": image.data.base64EncodedString()]])
        }
        return ["role": "user", "parts": parts]
    }

    private func completionMessage(_ input: ChatInput) throws -> [String: Any] {
        var parts: [[String: Any]] = [["type": "text", "text": input.prompt]]
        for image in try input.preparedImages() {
            try Task.checkCancellation()
            parts.append(["type": "image_url", "image_url": ["url": image.dataURL]])
        }
        return ["role": "user", "content": parts]
    }
}

private nonisolated final class AgentRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}

private nonisolated struct AgentAPIErrorReply: Decodable {
    struct Detail: Decodable {
        let param: String?
        let message: String?
    }

    let error: Detail
}

private nonisolated struct GeminiModelIndex: Decodable {
    struct Model: Decodable {
        let name: String
        let displayName: String?
        let supportedGenerationMethods: [String]?
    }

    let models: [Model]?
    let nextPageToken: String?
}

private nonisolated struct CompletionModelIndex: Decodable {
    struct Model: Decodable {
        let id: String
    }

    let data: [Model]
}

private nonisolated struct CompletionReply: Decodable {
    struct Choice: Decodable {
        struct Message: Decodable {
            let content: String?
        }

        let message: Message?
    }

    let choices: [Choice]
}

private nonisolated struct GeminiReply: Decodable {
    struct Candidate: Decodable {
        struct Content: Decodable {
            struct Part: Decodable {
                let text: String?
                let thought: Bool?
            }

            let parts: [Part]?
        }

        let content: Content?
    }

    let candidates: [Candidate]?
}
