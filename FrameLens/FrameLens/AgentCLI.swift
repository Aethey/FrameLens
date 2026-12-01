import Darwin
import Foundation

nonisolated struct AgentCLI {
    let provider: AgentProvider
    let executable: URL
    let log: DebugLog

    var environment: [String: String] {
        var environment = ProcessInfo.processInfo.environment
        environment["PATH"] = [
            executable.deletingLastPathComponent().path,
            "/opt/homebrew/bin",
            "/usr/local/bin",
            environment["PATH", default: "/usr/bin:/bin:/usr/sbin:/sbin"],
        ].joined(separator: ":")
        return environment
    }

    static func locate(_ provider: AgentProvider, preferredPath: String?) -> URL? {
        guard let command = provider.command else { return nil }
        let home = FileManager.default.homeDirectoryForCurrentUser
        var candidates = [
            home.appendingPathComponent(".local/bin/\(command)").path,
            "/opt/homebrew/bin/\(command)",
            "/usr/local/bin/\(command)",
            home.appendingPathComponent(".npm-global/bin/\(command)").path,
        ]
        if provider == .codex {
            candidates.insert(home.appendingPathComponent(".codex/packages/standalone/current/bin/codex").path, at: 1)
        }
        if let preferredPath { candidates.insert(preferredPath, at: 0) }
        let paths = ProcessInfo.processInfo.environment["PATH", default: ""].split(separator: ":")
        candidates.append(contentsOf: paths.filter { $0.hasPrefix("/") }.map { "\($0)/\(command)" })
        return candidates.lazy.map { URL(fileURLWithPath: $0) }.first(where: isExecutable)
    }

    static func isExecutable(_ url: URL) -> Bool {
        var directory: ObjCBool = false
        let manager = FileManager.default
        return manager.fileExists(atPath: url.path, isDirectory: &directory)
            && !directory.boolValue
            && manager.isExecutableFile(atPath: url.path)
    }

    func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("FrameLens-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700]
        )
        return directory
    }

    func remove(_ directory: URL, requestID: UUID?) {
        do {
            try FileManager.default.removeItem(at: directory)
        } catch {
            log.error(
                "agent.temp.cleanup_failed", requestID: requestID,
                details: "agent=\(provider.rawValue) error=\(DebugLog.code(for: error))"
            )
        }
    }

    func run(
        _ arguments: [String],
        label: String,
        timeout: Duration,
        requestID: UUID? = nil,
        directory existingDirectory: URL? = nil,
        workingDirectory: URL? = nil,
        standardInput: URL? = nil,
        environmentOverrides: [String: String] = [:],
        readStdoutStart: Bool = false
    ) async throws -> AgentCLIReply {
        guard Self.isExecutable(executable) else { throw AgentError.missingCLI }
        let directory = try existingDirectory ?? temporaryDirectory()
        defer {
            if existingDirectory == nil { remove(directory, requestID: requestID) }
        }
        let output = directory.appendingPathComponent("stdout.txt")
        let diagnostics = directory.appendingPathComponent("stderr.txt")
        try Data().write(to: output, options: .atomic)
        try Data().write(to: diagnostics, options: .atomic)

        let detail = "agent=\(provider.rawValue) command=\(label)"
        let environment = self.environment.merging(environmentOverrides) { _, override in override }
        log.info("agent.process.start", requestID: requestID, details: detail)
        do {
            let status = try await AgentProcess().run(
                executable: executable, arguments: arguments, environment: environment,
                directory: workingDirectory ?? directory, input: standardInput,
                output: output, diagnostics: diagnostics, timeout: timeout
            )
            let stdout = try tail(of: output, limit: 2_097_152)
            let stderr = try tail(of: diagnostics, limit: 65_536)
            let stdoutStart = readStdoutStart && stdout.size > 2_097_152
                ? try readStart(of: output, limit: 65_536)
                : stdout.text
            log.info(
                "agent.process.exit", requestID: requestID,
                details: "\(detail) status=\(status) stdout_bytes=\(stdout.size) stderr_bytes=\(stderr.size)"
            )
            return AgentCLIReply(status: status, stdout: stdout.text, stderr: stderr.text, stdoutStart: stdoutStart)
        } catch {
            let code = error is CancellationError
                ? "cancelled"
                : (error as? AgentError)?.logCode ?? DebugLog.code(for: error)
            log.error("agent.process.error", requestID: requestID, details: "\(detail) reason=\(code)")
            throw error
        }
    }

    private func readStart(of file: URL, limit: Int) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return String(decoding: try handle.read(upToCount: limit) ?? Data(), as: UTF8.self)
    }

    private func tail(of file: URL, limit: Int) throws -> (text: String, size: UInt64) {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let size = try handle.seekToEnd()
        try handle.seek(toOffset: size - min(size, UInt64(limit)))
        let data = try handle.read(upToCount: limit) ?? Data()
        return (String(decoding: data, as: UTF8.self), size)
    }
}

nonisolated struct AgentCLIReply {
    let status: Int32
    let stdout: String
    let stderr: String
    let stdoutStart: String

    func contains(_ value: String) -> Bool {
        stderr.localizedCaseInsensitiveContains(value) || stdout.localizedCaseInsensitiveContains(value)
    }

    var failure: AgentError {
        if contains("not logged in") || contains("codex login") || contains("401 unauthorized") ||
            contains("refresh token") || contains("run /login") || contains("invalid api key") ||
            contains("authentication_error") || contains("please log in") {
            return .loginRequired
        }
        if contains("too many requests") || contains("rate limit") || contains("usage limit") || contains("hit your limit") {
            return .rateLimited
        }
        if contains("stream disconnected") || contains("connection refused") ||
            contains("network error") || contains("error sending request") {
            return .network
        }
        if contains("unexpected argument") || contains("unknown option") ||
            contains("unrecognized option") || contains("unknown command") {
            return .incompatible
        }
        if contains("unsupported reasoning effort") || contains("invalid effort level") ||
            contains("does not support effort") || contains("unsupported value for 'reasoning.effort'") {
            return .invalidEffort
        }
        if contains("model_not_found") || contains("unknown model") || contains("model is not available") {
            return .invalidModel
        }
        return status == 0 ? .invalidResponse : .processExit(status)
    }
}

private actor AgentProcess {
    private var child: Process?
    private var continuation: CheckedContinuation<Int32, Error>?
    private var timeoutTask: Task<Void, Never>?
    private var forceStopTask: Task<Void, Never>?
    private var stopError: (any Error)?

    func run(
        executable: URL,
        arguments: [String],
        environment: [String: String],
        directory: URL,
        input: URL?,
        output: URL,
        diagnostics: URL,
        timeout: Duration
    ) async throws -> Int32 {
        let stdin = try input.map { try FileHandle(forReadingFrom: $0) }
        defer { try? stdin?.close() }
        let stdout = try FileHandle(forWritingTo: output)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forWritingTo: diagnostics)
        defer { try? stderr.close() }

        let status: Int32 = try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let process = Process()
                process.executableURL = executable
                process.arguments = arguments
                process.environment = environment
                process.currentDirectoryURL = directory
                process.standardInput = stdin ?? FileHandle.nullDevice
                process.standardOutput = stdout
                process.standardError = stderr
                process.terminationHandler = { [weak self] process in
                    let status = process.terminationStatus
                    Task { await self?.finished(status) }
                }

                self.continuation = continuation
                child = process
                do {
                    try process.run()
                    timeoutTask = Task.detached { [weak self] in
                        do {
                            try await Task.sleep(for: timeout)
                            await self?.stop(with: AgentError.timedOut)
                        } catch {}
                    }
                } catch {
                    self.continuation = nil
                    child = nil
                    continuation.resume(throwing: error)
                }
            }
        } onCancel: {
            Task { await self.stop(with: CancellationError()) }
        }
        try Task.checkCancellation()
        return status
    }

    private func stop(with error: any Error) {
        guard let child, child.isRunning, stopError == nil else { return }
        stopError = error
        child.terminate()
        forceStopTask = Task.detached { [weak self] in
            do {
                try await Task.sleep(for: .seconds(2))
                await self?.forceStopIfRunning()
            } catch {}
        }
    }

    private func forceStopIfRunning() {
        guard let child, child.isRunning else { return }
        kill(child.processIdentifier, SIGKILL)
    }

    private func finished(_ status: Int32) {
        timeoutTask?.cancel()
        forceStopTask?.cancel()
        child = nil
        let finished = continuation
        continuation = nil
        if let stopError {
            finished?.resume(throwing: stopError)
        } else {
            finished?.resume(returning: status)
        }
    }
}
