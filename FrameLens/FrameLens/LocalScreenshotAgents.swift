import Foundation

nonisolated struct CodexAgent: LocalScreenshotAgent {
    let cli: AgentCLI
    let model: String
    let effort: AgentEffort
    var executable: URL { cli.executable }

    @concurrent
    func isLoggedIn() async throws -> Bool {
        let reply = try await cli.run(["login", "status"], label: "login_status", timeout: .seconds(12))
        if reply.status == 0 { return true }
        if reply.contains("not logged in") { return false }
        throw reply.failure
    }

    @concurrent
    func signIn() async throws {
        let reply = try await cli.run(["login"], label: "login", timeout: .seconds(300))
        if reply.status != 0 {
            if case .processExit = reply.failure { throw AgentError.loginFailed }
            throw reply.failure
        }
    }

    @concurrent
    func answer(_ request: ScreenshotRequest) async throws -> ScreenshotReply {
        try Task.checkCancellation()
        let directory = try cli.temporaryDirectory()
        defer { cli.remove(directory, requestID: request.id) }
        let workspace = try CodexChat.workspace(for: request.conversationID)
        let output = directory.appendingPathComponent("result.txt")
        let instructions = directory.appendingPathComponent("prompt.txt")
        let threadID = request.codexThreadID
        let prompt = threadID == nil ? request.replayPrompt : request.input.prompt
        try prompt.write(to: instructions, atomically: true, encoding: .utf8)

        var arguments = [
            "--ask-for-approval", "never", "-c", "web_search=\"disabled\"",
        ]
        if effort != .automatic {
            arguments += ["-c", "model_reasoning_effort=\"\(effort.rawValue)\""]
        }
        arguments += [
            "exec", "--sandbox", "read-only", "--ignore-user-config", "--ignore-rules",
            "--skip-git-repo-check", "--color", "never", "--json", "--output-last-message", output.path,
        ]
        if !model.isEmpty { arguments += ["--model", model] }
        if let threadID { arguments += ["resume", threadID] }

        // Keep image paths valid for the local Codex rollout and desktop app.
        let previous: [(UUID, ChatInput)] = threadID == nil ? request.history.map { ($0.id, $0.input) } : []
        let inputs = previous + [(request.id, request.input)]
        let frameDirectory = CodexChat.recordingFrames(for: request.id)
        if inputs.contains(where: { !$0.1.frames.isEmpty }) {
            try FileManager.default.createDirectory(
                at: frameDirectory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
            )
        }
        for (id, input) in inputs {
            try Task.checkCancellation()
            if let png = input.png {
                let attachment = workspace.appendingPathComponent("\(id.uuidString).png")
                try png.write(to: attachment, options: .atomic)
                arguments += ["--image", attachment.path]
            }
            for (index, frame) in input.frames.enumerated() {
                try Task.checkCancellation()
                let attachment = frameDirectory.appendingPathComponent("\(id.uuidString)-\(index + 1).jpg")
                try frame.image.data.write(to: attachment, options: .atomic)
                arguments += ["--image", attachment.path]
            }
        }
        for selection in request.input.referencedSelections {
            try Task.checkCancellation()
            let attachment = workspace.appendingPathComponent("\(request.id.uuidString)-selection-\(selection.number).png")
            try selection.png.write(to: attachment, options: .atomic)
            arguments += ["--image", attachment.path]
        }

        // Codex reads the prompt from redirected stdin. A trailing "-" can become an image path.
        let reply = try await cli.run(
            arguments, label: request.input.action.rawValue, timeout: .seconds(effort.timeoutSeconds),
            requestID: request.id, directory: directory, workingDirectory: workspace,
            standardInput: instructions, readStdoutStart: true
        )
        let startedThreadID = CodexThreadStarted.threadID(in: reply.stdoutStart)
        if let threadID, let startedThreadID, startedThreadID.caseInsensitiveCompare(threadID) != .orderedSame {
            throw AgentError.codexThreadUnavailable
        }
        if reply.status != 0 {
            if let threadID, startedThreadID == nil, reply.stderr.localizedCaseInsensitiveContains(threadID),
               reply.stderr.localizedCaseInsensitiveContains("no rollout found for thread id") ||
               reply.stderr.localizedCaseInsensitiveContains("session not found") ||
               reply.stderr.localizedCaseInsensitiveContains("thread not found") {
                throw AgentError.codexThreadUnavailable
            }
            throw reply.failure
        }

        guard let text = try? String(contentsOf: output, encoding: .utf8)
            .trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            throw AgentError.emptyResult
        }
        let resolvedThreadID = startedThreadID ?? threadID
        if resolvedThreadID == nil {
            cli.log.error("chat.codex.thread_id_missing", requestID: request.id)
        }
        return ScreenshotReply(text: text, codexThreadID: resolvedThreadID)
    }
}

private nonisolated struct CodexThreadStarted: Decodable {
    let type: String
    let threadID: String?

    enum CodingKeys: String, CodingKey {
        case type
        case threadID = "thread_id"
    }

    static func threadID(in output: String) -> String? {
        let decoder = JSONDecoder()
        for line in output.split(whereSeparator: \.isNewline) {
            guard let event = try? decoder.decode(Self.self, from: Data(line.utf8)),
                  event.type == "thread.started", let id = event.threadID,
                  CodexChat.openURL(for: id) != nil else { continue }
            return id
        }
        return nil
    }
}

nonisolated struct ClaudeAgent: LocalScreenshotAgent {
    let cli: AgentCLI
    let model: String
    let effort: AgentEffort
    var executable: URL { cli.executable }

    @concurrent
    func isLoggedIn() async throws -> Bool {
        let reply = try await cli.run(["auth", "status"], label: "login_status", timeout: .seconds(12))
        if reply.status == 0 { return true }
        if reply.status == 1 {
            if case .incompatible = reply.failure { throw AgentError.incompatible }
            return false
        }
        throw reply.failure
    }

    @concurrent
    func signIn() async throws {
        let reply = try await cli.run(["auth", "login"], label: "login", timeout: .seconds(300))
        if reply.status != 0 {
            if case .processExit = reply.failure { throw AgentError.loginFailed }
            throw reply.failure
        }
    }

    @concurrent
    func answer(_ request: ScreenshotRequest) async throws -> ScreenshotReply {
        try Task.checkCancellation()
        let directory = try cli.temporaryDirectory()
        defer { cli.remove(directory, requestID: request.id) }
        let instructions = directory.appendingPathComponent("message.jsonl")
        var content: [[String: Any]] = [["type": "text", "text": request.replayPrompt]]
        for input in request.history.map(\.input) + [request.input] {
            for image in try input.preparedImages() {
                try Task.checkCancellation()
                content.append([
                    "type": "image",
                    "source": ["type": "base64", "media_type": image.mimeType, "data": image.data.base64EncodedString()],
                ])
            }
        }
        let userMessage: [String: Any] = ["role": "user", "content": content]
        let message: [String: Any] = [
            "type": "user",
            "parent_tool_use_id": NSNull(),
            "message": userMessage,
        ]
        var input = try JSONSerialization.data(withJSONObject: message)
        input.append(0x0A)
        try input.write(to: instructions, options: .atomic)

        var arguments = [
            "-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose",
            "--no-session-persistence", "--setting-sources", "", "--settings", "{\"disableAllHooks\":true}",
            "--strict-mcp-config", "--mcp-config", "{\"mcpServers\":{}}",
            "--tools", "", "--disallowedTools", "mcp__*",
            "--permission-mode", "dontAsk", "--disable-slash-commands", "--no-chrome", "--max-turns", "1",
        ]
        if !model.isEmpty { arguments += ["--model", model] }
        var environment: [String: String] = [:]
        if effort != .automatic {
            arguments += ["--effort", effort.rawValue]
            environment["CLAUDE_CODE_EFFORT_LEVEL"] = effort.rawValue
        }
        let reply = try await cli.run(
            arguments, label: request.input.action.rawValue, timeout: .seconds(effort.timeoutSeconds),
            requestID: request.id, directory: directory, standardInput: instructions, environmentOverrides: environment
        )
        if reply.status != 0 { throw reply.failure }

        for line in reply.stdout.split(whereSeparator: \.isNewline).reversed() {
            guard let event = try? JSONDecoder().decode(ClaudeResult.self, from: Data(line.utf8)),
                  event.type == "result" else { continue }
            if event.isError == true || event.subtype != "success" { throw reply.failure }
            guard let text = event.result?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty else { throw AgentError.emptyResult }
            return ScreenshotReply(text: text)
        }
        throw AgentError.invalidResponse
    }
}

private nonisolated struct ClaudeResult: Decodable {
    let type: String
    let subtype: String?
    let result: String?
    let isError: Bool?

    enum CodingKeys: String, CodingKey {
        case type, subtype, result
        case isError = "is_error"
    }
}
