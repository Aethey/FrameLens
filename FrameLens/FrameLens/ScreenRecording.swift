import AVFoundation
import CoreGraphics
import CoreMedia
import Darwin
import Foundation
import ImageIO
import ScreenCaptureKit
import UniformTypeIdentifiers

nonisolated struct RecordingFrame: Sendable {
    let time: Double
    let image: AgentImage
}

nonisolated enum ScreenRecordingError: LocalizedError {
    case interrupted
    case empty
    case samplingFailed

    var errorDescription: String? {
        switch self {
        case .interrupted: L10n.recordingInterrupted
        case .empty: L10n.recordingEmpty
        case .samplingFailed: L10n.recordingSamplingFailed
        }
    }
}

nonisolated final class RecordedClip: Sendable {
    private static let temporaryRoot = URL.temporaryDirectory
        .appendingPathComponent("rya.FrameLens.Recordings", isDirectory: true)

    private let directory: URL
    let url: URL

    init() throws {
        directory = Self.temporaryRoot
            .appendingPathComponent(String(ProcessInfo.processInfo.processIdentifier), isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        url = directory.appendingPathComponent("Recording.mp4")
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700]
        )
    }

    deinit { try? FileManager.default.removeItem(at: directory) }

    static func removeAbandonedClips() {
        let manager = FileManager.default
        guard let directories = try? manager.contentsOfDirectory(at: temporaryRoot, includingPropertiesForKeys: nil)
        else { return }
        for directory in directories {
            guard let pid = Int32(directory.lastPathComponent), pid > 0,
                  kill(pid, 0) == -1, errno == ESRCH else { continue }
            try? manager.removeItem(at: directory)
        }
    }

    @concurrent
    func sampleFrames() async throws -> [RecordingFrame] {
        do {
            let asset = AVURLAsset(url: url)
            let duration = try await asset.load(.duration).seconds
            guard duration.isFinite, duration > 0 else { throw ScreenRecordingError.samplingFailed }

            let generator = AVAssetImageGenerator(asset: asset)
            generator.appliesPreferredTrackTransform = true
            generator.maximumSize = CGSize(width: 1_600, height: 1_600)
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero

            // Sample up to twice a second, spreading the limit across the whole clip.
            let count = Int(min(12, ceil(duration * 2)))
            let lastTime = max(0, duration - 1.0 / 30.0)
            var frames: [RecordingFrame] = []
            for index in 0..<count {
                try Task.checkCancellation()
                let seconds = lastTime * Double(index) / Double(max(1, count - 1))
                let time = CMTime(seconds: seconds, preferredTimescale: 600)
                let (image, actualTime) = try await generator.image(at: time)
                try Task.checkCancellation()

                let timestamp = actualTime.seconds.isFinite ? max(0, actualTime.seconds) : seconds
                if let previous = frames.last, timestamp <= previous.time { continue }
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(
                    data as CFMutableData, UTType.jpeg.identifier as CFString, 1, nil
                ) else { throw ScreenRecordingError.samplingFailed }
                CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: 0.86] as CFDictionary)
                guard CGImageDestinationFinalize(destination) else { throw ScreenRecordingError.samplingFailed }
                frames.append(RecordingFrame(time: timestamp, image: AgentImage(jpeg: data as Data)))
            }
            guard !frames.isEmpty else { throw ScreenRecordingError.samplingFailed }
            return frames
        } catch {
            try Task.checkCancellation()
            throw ScreenRecordingError.samplingFailed
        }
    }
}

final class RegionRecording {
    let region: CaptureRegion
    private let delegate = RecordingEvents()

    init(region: CaptureRegion) { self.region = region }

    func stop() { delegate.continuation.yield(.stop) }

    func record(onStarted: () -> Void) async throws -> RecordedClip {
        defer { delegate.continuation.finish() }
        let (filter, config) = try await ScreenCapture.configuration(
            for: region, maxPixelSize: 2_560, onScreenWindowsOnly: false
        )
        config.width = max(2, config.width / 2 * 2)
        config.height = max(2, config.height / 2 * 2)
        config.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        config.showsCursor = true

        let clip = try RecordedClip()
        let outputConfig = SCRecordingOutputConfiguration()
        outputConfig.outputURL = clip.url
        let stream = SCStream(filter: filter, configuration: config, delegate: delegate)
        let output = SCRecordingOutput(configuration: outputConfig, delegate: delegate)
        try stream.addRecordingOutput(output)

        var stopped = false
        do {
            try Task.checkCancellation()
            try await stream.startCapture()
            for await event in delegate.events {
                try Task.checkCancellation()
                switch event {
                case .started:
                    onStarted()
                case .stop:
                    try await stream.stopCapture()
                    stopped = true
                case .finished:
                    guard stopped else { throw ScreenRecordingError.interrupted }
                    let asset = AVURLAsset(url: clip.url)
                    let (playable, duration) = try await asset.load(.isPlayable, .duration)
                    try Task.checkCancellation()
                    guard playable, duration.seconds.isFinite, duration.seconds > 0 else {
                        throw ScreenRecordingError.empty
                    }
                    return clip
                case .failed(let error):
                    throw error
                }
            }
            throw CancellationError()
        } catch {
            if !stopped { try? await stream.stopCapture() }
            throw error
        }
    }
}

private nonisolated final class RecordingEvents: NSObject, SCStreamDelegate, SCRecordingOutputDelegate {
    enum Event: Sendable {
        case started
        case stop
        case finished
        case failed(any Error)
    }

    let events: AsyncStream<Event>
    let continuation: AsyncStream<Event>.Continuation

    override init() {
        let channel = AsyncStream.makeStream(of: Event.self)
        events = channel.stream
        continuation = channel.continuation
        super.init()
    }

    func recordingOutputDidStartRecording(_ recordingOutput: SCRecordingOutput) {
        continuation.yield(.started)
    }

    func recordingOutputDidFinishRecording(_ recordingOutput: SCRecordingOutput) {
        continuation.yield(.finished)
    }

    func recordingOutput(_ recordingOutput: SCRecordingOutput, didFailWithError error: any Error) {
        continuation.yield(.failed(error))
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        continuation.yield(.failed(error))
    }
}
