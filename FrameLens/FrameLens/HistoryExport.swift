import Foundation

nonisolated enum HistoryExportError: Error {
    case empty
}

nonisolated struct HistoryExportTurn: Sendable {
    let id: UUID
    let heading: String
    let timestamp: String
    let provider: String
    let status: String
    let note: String?
    let result: String?
    let error: String?
}

actor HistoryExportWriter {
    private let staging: URL
    private let destination: URL
    private let imagesDirectory: URL
    private let transcript: FileHandle
    private let contextLabel: String
    private let screenshotLabel: String

    init(to directory: URL, contextLabel: String, screenshotLabel: String) throws {
        self.contextLabel = contextLabel
        self.screenshotLabel = screenshotLabel
        let id = UUID().uuidString.lowercased()
        let timestamp = Date.now.ISO8601Format().replacingOccurrences(of: ":", with: "-")
        let staging = directory.appendingPathComponent(".framelens-export-\(id)", isDirectory: true)
        let imagesDirectory = staging.appendingPathComponent("images", isDirectory: true)
        self.staging = staging
        self.imagesDirectory = imagesDirectory
        destination = directory.appendingPathComponent(
            "FrameLens Export \(timestamp) \(id.prefix(8))", isDirectory: true
        )
        let manager = FileManager.default
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        do {
            try manager.createDirectory(at: imagesDirectory, withIntermediateDirectories: false)
            let file = staging.appendingPathComponent("History.md")
            try Data().write(to: file)
            transcript = try FileHandle(forWritingTo: file)
        } catch {
            try? manager.removeItem(at: staging)
            throw error
        }
    }

    func appendMarkdown(_ markdown: String) throws {
        try Task.checkCancellation()
        try transcript.write(contentsOf: Data(markdown.utf8))
    }

    func append(_ turn: HistoryExportTurn, screenshot: Data, selections: [NumberedSelection]) throws {
        try Task.checkCancellation()
        var markdown = "### \(turn.heading)\n\n\(turn.timestamp) · \(turn.provider) · \(turn.status)\n\n"
        markdown += textBlock(turn.note, under: contextLabel)
        markdown += textBlock(turn.result, under: turn.provider)
        markdown += textBlock(turn.error, under: turn.status)

        let baseName = turn.id.uuidString.lowercased()
        if !screenshot.isEmpty {
            let filename = "\(baseName).png"
            try screenshot.write(to: imagesDirectory.appendingPathComponent(filename))
            markdown += "- [\(screenshotLabel)](images/\(filename))\n"
        }
        for (index, selection) in selections.enumerated() where !selection.png.isEmpty {
            try Task.checkCancellation()
            let filename = "\(baseName)-selection-\(selection.number)-\(index + 1).png"
            try selection.png.write(to: imagesDirectory.appendingPathComponent(filename))
            markdown += "- [\(screenshotLabel) #\(selection.number)](images/\(filename))\n"
        }
        try appendMarkdown(markdown + "\n")
    }

    func finish() throws -> URL {
        try Task.checkCancellation()
        try transcript.close()
        try FileManager.default.moveItem(at: staging, to: destination)
        return destination
    }

    func discard() {
        try? transcript.close()
        try? FileManager.default.removeItem(at: staging)
    }

    private func textBlock(_ text: String?, under label: String) -> String {
        guard let text, !text.isEmpty else { return "" }
        let lines = text.replacingOccurrences(of: "\r\n", with: "\n")
            .components(separatedBy: "\n")
            .map { "    " + $0 }
            .joined(separator: "\n")
        return "**\(label)**\n\n\(lines)\n\n"
    }
}
