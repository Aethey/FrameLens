import Foundation
import OSLog

nonisolated final class DebugLog: @unchecked Sendable {
    let directory = URL.applicationSupportDirectory
        .appendingPathComponent("FrameLens", isDirectory: true)
        .appendingPathComponent("Logs", isDirectory: true)

    private let lock = NSLock()
    private let logger = Logger(subsystem: "rya.FrameLens", category: "diagnostics")
    private let maxFileBytes = 2 * 1024 * 1024

    var file: URL { directory.appendingPathComponent("FrameLens.log") }

    func info(_ event: String, requestID: UUID? = nil, details: String = "") {
        write(event, requestID: requestID, details: details, isError: false)
    }

    func error(_ event: String, requestID: UUID? = nil, details: String = "") {
        write(event, requestID: requestID, details: details, isError: true)
    }

    static func code(for error: Error) -> String {
        let error = error as NSError
        return "\(error.domain)/\(error.code)"
    }

    private func write(_ event: String, requestID: UUID?, details: String, isError: Bool) {
        lock.lock()
        defer { lock.unlock() }

        let level = isError ? "ERROR" : "INFO"
        let timestamp = Date.now.formatted(Date.ISO8601FormatStyle(includingFractionalSeconds: true))
        let request = requestID.map { " request=\($0.uuidString)" } ?? ""
        let extra = details.isEmpty ? "" : " \(details)"
        let line = "\(timestamp) \(level) \(event)\(request)\(extra)"

        if isError {
            logger.error("\(line, privacy: .public)")
        } else {
            logger.info("\(line, privacy: .public)")
        }

        do {
            let manager = FileManager.default
            try manager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
            let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            if size >= maxFileBytes {
                let previous = directory.appendingPathComponent("FrameLens.previous.log")
                if manager.fileExists(atPath: previous.path) {
                    try manager.removeItem(at: previous)
                }
                try manager.moveItem(at: file, to: previous)
            }
            if !manager.fileExists(atPath: file.path) {
                try Data().write(to: file, options: .atomic)
            }
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.seekToEnd()
            try handle.write(contentsOf: Data((line + "\n").utf8))
        } catch {
            let code = Self.code(for: error)
            logger.error("Could not write FrameLens.log (\(code, privacy: .public))")
        }
    }
}
