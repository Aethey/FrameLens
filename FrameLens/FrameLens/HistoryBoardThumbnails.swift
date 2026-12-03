import CoreGraphics
import Foundation
import ImageIO
import SwiftData

nonisolated struct HistoryBoardThumbnail: Identifiable, Sendable {
    let id: String
    let image: CGImage
}

nonisolated struct HistoryBoardThumbnailKey: Hashable, Sendable {
    let conversationID: UUID
    let lastRecordID: UUID
}

@ModelActor
actor HistoryBoardThumbnailLoader {
    private final class Entry {
        let images: [HistoryBoardThumbnail]

        init(_ images: [HistoryBoardThumbnail]) {
            self.images = images
        }
    }

    private let cache: NSCache<NSString, Entry> = {
        let cache = NSCache<NSString, Entry>()
        cache.countLimit = 48
        cache.totalCostLimit = 24 * 1_024 * 1_024
        return cache
    }()

    func thumbnails(for key: HistoryBoardThumbnailKey, limit: Int) -> [HistoryBoardThumbnail] {
        guard limit > 0, !Task.isCancelled else { return [] }
        let cacheKey = "\(key.conversationID.uuidString)/\(key.lastRecordID.uuidString)/\(limit)" as NSString
        if let entry = cache.object(forKey: cacheKey) { return entry.images }

        // A short-lived read context releases full-sized screenshot data after each card.
        guard let images = try? readThumbnails(conversationID: key.conversationID, limit: limit),
              !Task.isCancelled else { return [] }
        let cost = images.reduce(0) { $0 + $1.image.bytesPerRow * $1.image.height }
        cache.setObject(Entry(images), forKey: cacheKey, cost: cost)
        return images
    }

    private func readThumbnails(conversationID: UUID, limit: Int) throws -> [HistoryBoardThumbnail] {
        let context = ModelContext(modelContainer)
        context.autosaveEnabled = false
        let sessionID: UUID? = conversationID
        let descriptor = FetchDescriptor<AnalysisRecord>(
            predicate: #Predicate {
                $0.conversationID == sessionID || ($0.conversationID == nil && $0.id == conversationID)
            },
            sortBy: [SortDescriptor(\.createdAt)]
        )
        let records = try context.fetch(descriptor)
        var images: [HistoryBoardThumbnail] = []

        for record in records {
            try Task.checkCancellation()
            let recordID = record.id.uuidString
            let selections = record.capturedSelections
            if selections.isEmpty {
                if let image = makeHistoryThumbnail(record.screenshot, maximumPixelSize: 192) {
                    images.append(HistoryBoardThumbnail(id: recordID, image: image))
                }
            } else {
                for (index, selection) in selections.enumerated() {
                    try Task.checkCancellation()
                    if let image = makeHistoryThumbnail(selection.png, maximumPixelSize: 192) {
                        images.append(HistoryBoardThumbnail(id: "\(recordID)/\(index)", image: image))
                    }
                    if images.count == limit { break }
                }
            }
            if images.count == limit { break }
        }
        return images
    }
}

nonisolated func makeHistoryThumbnail(_ data: Data, maximumPixelSize: Int) -> CGImage? {
    guard !data.isEmpty, !Task.isCancelled,
          let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary)
    else { return nil }
    let options: [CFString: Any] = [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize,
        kCGImageSourceShouldCacheImmediately: true,
    ]
    return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
}
