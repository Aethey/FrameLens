import Foundation
import SwiftUI

struct HistorySessionCard: View {
    static let thumbnailLimit = 9

    let thumbnailKey: HistoryBoardThumbnailKey
    let thumbnailLoader: Task<HistoryBoardThumbnailLoader, Never>
    let title: String
    let snippet: String
    let timestamp: Date
    let status: String?
    let onOpen: () -> Void

    @State private var thumbnails: [HistoryBoardThumbnail] = []
    @State private var isHovered = false
    @ScaledMetric(relativeTo: .callout) private var faceHeight: CGFloat = 222

    private static let photoPlacements: [(angle: Double, x: CGFloat, y: CGFloat)] = [
        (-7, -2, 1), (4, 2, -3), (-3, 0, 3),
        (5, 1, -2), (-5, -2, 3), (7, 2, -1),
        (-4, 0, 2), (6, -1, -2), (-2, 2, 1),
    ]
    private let outline = RoundedRectangle(cornerRadius: 10, style: .continuous)

    private var placement: (angle: Double, x: CGFloat, y: CGFloat) {
        let bytes = thumbnailKey.conversationID.uuid
        let sign: Double = bytes.0.isMultiple(of: 2) ? 1 : -1
        return (
            sign * (2.25 + Double(bytes.1 % 20) / 10),
            CGFloat(Int(bytes.2 % 19) - 9),
            CGFloat(Int(bytes.3 % 19) - 9)
        )
    }

    var body: some View {
        let position = placement

        Button(action: onOpen) {
            face
                .background { laminate }
                .overlay {
                    if isHovered {
                        outline.strokeBorder(WindowGlass.highlight.opacity(0.57), lineWidth: 0.75)
                            .allowsHitTesting(false)
                    }
                }
                .overlay(alignment: .top) {
                    HistoryBoardMagnet()
                        .offset(y: -6)
                        .allowsHitTesting(false)
                        .accessibilityHidden(true)
                }
                .contentShape(outline)
                .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .rotationEffect(.degrees(position.angle), anchor: .top)
        .offset(x: position.x, y: position.y)
        .padding(.horizontal, 11)
        .padding(.vertical, 12)
        .task(id: thumbnailKey, priority: .utility) {
            let loader = await thumbnailLoader.value
            guard !Task.isCancelled else { return }
            let images = await loader.thumbnails(for: thumbnailKey, limit: Self.thumbnailLimit)
            if !Task.isCancelled { thumbnails = images }
        }
        .onDisappear {
            thumbnails.removeAll()
            isHovered = false
        }
    }

    private var face: some View {
        VStack(alignment: .leading, spacing: 9) {
            metadata

            Text(title)
                .font(.headline)
                .lineLimit(1)

            if !snippet.isEmpty {
                Text(snippet)
                    .font(.callout)
                    .foregroundStyle(.white.opacity(0.76))
                    .lineLimit(thumbnails.isEmpty ? 9 : 2)
            }

            if !thumbnails.isEmpty {
                thumbnailGrid
            }
        }
        .frame(height: faceHeight, alignment: .topLeading)
        .padding(.horizontal, 13)
        .padding(.top, 17)
        .padding(.bottom, 14)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var laminate: some View {
        let upperEdges = [
            Color(red: 0.26, green: 0.30, blue: 0.35),
            Color(red: 0.20, green: 0.30, blue: 0.34),
            Color(red: 0.27, green: 0.27, blue: 0.34),
        ]
        let upperEdge = upperEdges[Int(thumbnailKey.conversationID.uuid.4 % 3)]

        return ZStack {
            outline.fill(Color(red: 0.036, green: 0.049, blue: 0.062))
                .offset(x: 0.8, y: 2.5)
                .shadow(color: .black.opacity(0.55), radius: 6, x: 3, y: 5)

            outline.fill(
                LinearGradient(
                    colors: [upperEdge, Color(red: 0.10, green: 0.13, blue: 0.17)],
                    startPoint: .topLeading, endPoint: .bottomTrailing
                )
            )
            .overlay {
                outline.strokeBorder(
                    LinearGradient(
                        colors: [WindowGlass.highlight.opacity(0.49), .white.opacity(0.10), .black.opacity(0.25)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    ),
                    lineWidth: 0.85
                )
            }
        }
        .allowsHitTesting(false)
    }

    private var metadata: some View {
        HStack(spacing: 6) {
            Text(timestamp, format: .dateTime.hour().minute())
                .monospacedDigit()

            Spacer(minLength: 4)

            if let status {
                Text(status)
                    .lineLimit(1)
            }

            Image(systemName: "chevron.right")
                .font(.system(size: 8, weight: .semibold))
                .accessibilityHidden(true)
        }
        .font(.caption2)
        .foregroundStyle(WindowGlass.highlight.opacity(0.82))
    }

    private var thumbnailGrid: some View {
        let count = min(thumbnails.count, Self.thumbnailLimit)
        return VStack(spacing: 7) {
            ForEach(0..<((count + 2) / 3), id: \.self) { row in
                HStack(spacing: 8) {
                    ForEach(0..<3) { column in
                        let index = row * 3 + column
                        if index < count {
                            let thumbnail = thumbnails[index]
                            photo(thumbnail, at: index)
                                .id(thumbnail.id)
                        } else {
                            Color.clear
                                .frame(height: 39)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: 211)
        .padding(.top, 3)
        .accessibilityHidden(true)
    }

    private func photo(_ thumbnail: HistoryBoardThumbnail, at index: Int) -> some View {
        let placement = Self.photoPlacements[index % Self.photoPlacements.count]
        let frame = RoundedRectangle(cornerRadius: 3)

        return ZStack {
            WindowGlass.background
            Image(decorative: thumbnail.image, scale: 1, orientation: .up)
                .resizable()
                .scaledToFit()
                .padding(2)
        }
            .frame(height: 36)
            .clipShape(.rect(cornerRadius: 2))
            .padding(1.5)
            .background {
                frame.fill(
                    LinearGradient(
                        colors: [WindowGlass.highlight.opacity(0.55), WindowGlass.highlight.opacity(0.15)],
                        startPoint: .topLeading, endPoint: .bottomTrailing
                    )
                )
            }
            .rotationEffect(.degrees(placement.angle))
            .offset(x: placement.x, y: placement.y)
    }
}

private struct HistoryBoardMagnet: View {
    var body: some View {
        let cap = Circle()
        ZStack {
            cap.fill(Color(white: 0.07))
                .frame(width: 12, height: 12)
                .offset(x: 0.5, y: 1.7)

            cap.fill(
                RadialGradient(
                    colors: [Color(white: 0.98), Color(red: 0.57, green: 0.70, blue: 0.79), Color(red: 0.16, green: 0.24, blue: 0.33)],
                    center: UnitPoint(x: 0.29, y: 0.19), startRadius: 0.4, endRadius: 9
                )
            )
            .overlay { cap.strokeBorder(.white.opacity(0.28), lineWidth: 0.55) }
            .frame(width: 11, height: 11)
        }
    }
}
