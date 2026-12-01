import Darwin
import Foundation

nonisolated enum CodexChat {
    static let desktopURL = URL(string: "codex://new")!
    private static let support = URL.applicationSupportDirectory.appendingPathComponent("FrameLens", isDirectory: true)

    static func workspace(for conversationID: UUID) throws -> URL {
        let directory = support
            .appendingPathComponent("CodexChats", isDirectory: true)
            .appendingPathComponent(conversationID.uuidString, isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    static func recordingFrames(for requestID: UUID) -> URL {
        support.appendingPathComponent("CodexRecordingFrames", isDirectory: true)
            .appendingPathComponent(requestID.uuidString, isDirectory: true)
    }

    static func openURL(for threadID: String) -> URL? {
        guard UUID(uuidString: threadID) != nil else { return nil }
        return URL(string: "codex://threads/\(threadID)")
    }

    @concurrent
    static func importTranscript(_ turns: [ChatTurn], conversationID: UUID, using cli: AgentCLI) async throws -> String {
        let title = "\(L10n.appName) · \(turns.first?.input.action.resultTitle ?? L10n.chatTitle)"
        return try await withConnection(timeout: 30) { connection in
            let directory = try workspace(for: conversationID)
            let items = try turns.flatMap { turn -> [[String: Any]] in
                if let reason = connection.stopReason { throw reason }
                let text = turn.input.transcriptText + turn.input.frameTimeline
                var input: [[String: String]] = [["type": "input_text", "text": text]]
                for image in try turn.input.preparedImages() {
                    if let reason = connection.stopReason { throw reason }
                    input.append(["type": "input_image", "image_url": image.dataURL])
                }
                return [
                    ["type": "message", "role": "user", "content": input],
                    ["type": "message", "role": "assistant", "content": [["type": "output_text", "text": turn.answer]]],
                ]
            }
            return try connection.run(cli: cli, directory: directory) {
                let created = try connection.call("thread/start", id: 2, params: [
                    "cwd": directory.path, "sandbox": "read-only", "approvalPolicy": "never", "ephemeral": false,
                ])
                guard let thread = created["thread"] as? [String: Any], let threadID = thread["id"] as? String,
                      openURL(for: threadID) != nil else { throw CodexServerError.malformedResponse }
                _ = try connection.call("thread/inject_items", id: 3, params: ["threadId": threadID, "items": items])

                // Injection is durable before local cleanup and the optional title update.
                try? connection.send(["method": "thread/name/set", "id": 4, "params": ["threadId": threadID, "name": title]])
                return threadID
            }
        }
    }

    @concurrent
    static func listModels(using cli: AgentCLI) async throws -> [AgentModelOption] {
        try await withConnection(timeout: 15) { connection in
            let directory = try cli.temporaryDirectory()
            defer { cli.remove(directory, requestID: nil) }
            return try connection.run(cli: cli, directory: directory) {
                var cursor: String?
                var requestID = 2
                var seenCursors: Set<String> = []
                var seenModels: Set<String> = []
                var models: [AgentModelOption] = []
                repeat {
                    var params: [String: Any] = ["includeHidden": false, "modelProvider": "openai", "limit": 100]
                    if let cursor { params["cursor"] = cursor }
                    let result = try connection.call("model/list", id: requestID, params: params)
                    guard let list = result["data"] as? [[String: Any]] else { throw CodexServerError.malformedResponse }
                    for row in list {
                        guard let model = (row["model"] ?? row["id"]) as? String, !model.isEmpty else { continue }
                        if let modalities = row["inputModalities"] as? [String], !modalities.contains("image") { continue }
                        guard seenModels.insert(model).inserted else { continue }
                        let efforts = (row["supportedReasoningEfforts"] as? [[String: Any]])?.compactMap { option in
                            (option["reasoningEffort"] as? String).flatMap(AgentEffort.init(rawValue:))
                        }
                        models.append(AgentModelOption(
                            id: model,
                            title: row["displayName"] as? String ?? model,
                            efforts: efforts,
                            defaultEffort: (row["defaultReasoningEffort"] as? String).flatMap(AgentEffort.init(rawValue:)),
                            isDefault: row["isDefault"] as? Bool ?? false
                        ))
                    }
                    cursor = (result["nextCursor"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                    if let cursor, !seenCursors.insert(cursor).inserted { throw CodexServerError.malformedResponse }
                    requestID += 1
                } while cursor != nil
                return models
            }
        }
    }

    @concurrent
    private static func withConnection<Value: Sendable>(
        timeout: TimeInterval, operation: @escaping @Sendable (CodexServerConnection) throws -> Value
    ) async throws -> Value {
        let connection = CodexServerConnection()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    let deadline = DispatchWorkItem { connection.stop(with: AgentError.timedOut) }
                    DispatchQueue.global(qos: .utility).asyncAfter(deadline: .now() + timeout, execute: deadline)
                    defer { deadline.cancel() }

                    do {
                        continuation.resume(returning: try operation(connection))
                    } catch {
                        continuation.resume(throwing: connection.stopReason ?? error)
                    }
                }
            }
        } onCancel: {
            connection.stop(with: CancellationError())
        }
    }
}

nonisolated enum CodexServerError: Error {
    case malformedResponse
    case rejected(method: String, code: Int)

    var logCode: String {
        switch self {
        case .malformedResponse: "malformed_response"
        case .rejected(let method, let code): "\(method)/\(code)"
        }
    }
}

private nonisolated final class CodexServerConnection: @unchecked Sendable {
    private let lock = NSLock()
    private let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    private var buffer = Data()
    private var started = false
    private var interruption: (any Error)?

    var stopReason: (any Error)? { lock.withLock { interruption } }

    func run<Value>(cli: AgentCLI, directory: URL, operation: () throws -> Value) throws -> Value {
        guard AgentCLI.isExecutable(cli.executable) else { throw AgentError.missingCLI }
        let writer = input.fileHandleForWriting
        let reader = output.fileHandleForReading
        try setNonblocking(writer.fileDescriptor)
        try setNonblocking(reader.fileDescriptor)
        guard fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1) != -1 else { throw ioError() }
        try lock.withLock {
            if let interruption { throw interruption }
            process.executableURL = cli.executable
            process.arguments = ["-c", "web_search=\"disabled\"", "-c", "mcp_servers={}", "app-server"]
            process.environment = cli.environment
            process.currentDirectoryURL = directory
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            try process.run()
            started = true
        }
        var completed = false
        defer {
            try? writer.close()
            if completed {
                let clock = ContinuousClock()
                let deadline = clock.now + .seconds(1)
                while process.isRunning, clock.now < deadline {
                    Thread.sleep(forTimeInterval: 0.025)
                }
                if process.isRunning { cli.log.info("chat.codex.server_shutdown_timeout") }
            }
            try? reader.close()
            terminate()
            process.waitUntilExit()
        }

        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        _ = try call("initialize", id: 1, params: [
            "clientInfo": ["name": "framelens", "title": "FrameLens", "version": version],
            "capabilities": ["experimentalApi": true],
        ])
        try send(["method": "initialized"])
        let value = try operation()
        completed = true
        return value
    }

    func stop(with error: any Error) {
        lock.withLock {
            guard interruption == nil else { return }
            interruption = error
            if started, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    private func terminate() {
        lock.withLock {
            if started, process.isRunning { kill(process.processIdentifier, SIGKILL) }
        }
    }

    func send(_ message: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: message)
        data.append(0x0A)
        let descriptor = input.fileHandleForWriting.fileDescriptor
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let first = bytes.baseAddress else { return }
            var offset = 0
            while offset < bytes.count {
                try waitForIO(descriptor, events: Int16(POLLOUT))
                let count = Darwin.write(descriptor, first.advanced(by: offset), bytes.count - offset)
                if count > 0 {
                    offset += count
                } else if count == 0 || (errno != EINTR && errno != EAGAIN) {
                    throw ioError()
                }
            }
        }
    }

    func call(_ method: String, id: Int, params: [String: Any]) throws -> [String: Any] {
        try send(["method": method, "id": id, "params": params])
        while let line = try readLine() {
            guard let message = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
                  message["id"] as? Int == id, message["method"] == nil else { continue }
            if let result = message["result"] as? [String: Any] { return result }
            if let error = message["error"] as? [String: Any], let code = error["code"] as? Int {
                throw CodexServerError.rejected(method: method, code: code)
            }
            break
        }
        throw CodexServerError.malformedResponse
    }

    private func readLine() throws -> Data? {
        let descriptor = output.fileHandleForReading.fileDescriptor
        var chunk = [UInt8](repeating: 0, count: 16_384)
        while true {
            if let newline = buffer.firstIndex(of: 0x0A) {
                let line = Data(buffer[..<newline])
                buffer.removeSubrange(buffer.startIndex...newline)
                return line
            }
            try waitForIO(descriptor, events: Int16(POLLIN))
            let count = chunk.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
            if count == 0 { return nil }
            if count > 0 {
                buffer.append(contentsOf: chunk.prefix(count))
                if buffer.count > 2_097_152 { throw CodexServerError.malformedResponse }
            } else if errno != EINTR && errno != EAGAIN {
                throw ioError()
            }
        }
    }

    private func setNonblocking(_ descriptor: Int32) throws {
        let flags = fcntl(descriptor, F_GETFL)
        guard flags >= 0, fcntl(descriptor, F_SETFL, flags | O_NONBLOCK) != -1 else { throw ioError() }
    }

    private func waitForIO(_ descriptor: Int32, events: Int16) throws {
        var ready = pollfd(fd: descriptor, events: events, revents: 0)
        while true {
            if let stopReason { throw stopReason }
            let status = poll(&ready, 1, 100)
            if status > 0 { return }
            if status < 0, errno != EINTR { throw ioError() }
        }
    }

    private func ioError() -> POSIXError {
        POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
    }
}
