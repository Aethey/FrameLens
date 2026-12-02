import AppKit
import CoreGraphics
import ImageIO
import SwiftUI

struct HistoryPinBoard: View {
    let captures: [HistoryCapture]
    let focusedPin: HistoryCapture.Pin.ID?
    let onOpen: (HistoryCapture.Pin) -> Void

    private let columns = Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            heading
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 20) {
                    ForEach(captures) { capture in
                        captureGroup(capture)
                    }
                }
                .padding(.horizontal, 16)
                .padding(.bottom, 18)
            }
        }
        .frame(maxHeight: .infinity)
        .background {
            LinearGradient(
                colors: [WindowGlass.panel, WindowGlass.background.opacity(0.48)],
                startPoint: .topLeading, endPoint: .bottomTrailing
            )
        }
    }

    private var heading: some View {
        HStack(spacing: 6) {
            Text(L10n.historyBoardTitle)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(WindowGlass.highlight)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 4)
            Text(captures.reduce(0) { $0 + $1.pins.count }, format: .number)
                .font(.caption.monospacedDigit())
                .foregroundStyle(WindowGlass.muted)
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }

    private func captureGroup(_ capture: HistoryCapture) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            if captures.count > 1 {
                Text(L10n.historyCaptureTurn(capture.turn.formatted()))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(WindowGlass.muted)
                    .accessibilityAddTraits(.isHeader)
            }
            LazyVGrid(columns: columns, alignment: .leading, spacing: 12) {
                ForEach(capture.pins) { pin in
                    HistoryPinnedPhoto(pin: pin, isFocused: pin.id == focusedPin) { onOpen(pin) }
                }
            }
        }
    }
}

private struct HistoryPinnedPhoto: View {
    let pin: HistoryCapture.Pin
    let isFocused: Bool
    let onOpen: () -> Void

    @State private var isHovered = false

    var body: some View {
        Button(action: onOpen) {
            VStack(alignment: .leading, spacing: 5) {
                HistoryThumbnail(data: pin.png)
                    .frame(height: 64)
                    .clipShape(.rect(cornerRadius: 4))

                HStack(spacing: 4) {
                    Image(systemName: "pin.fill")
                        .font(.system(size: 8, weight: .semibold))
                        .rotationEffect(.degrees(28))
                        .foregroundStyle(WindowGlass.highlight)
                    Text(pin.label)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    if isHovered {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 8, weight: .semibold))
                            .foregroundStyle(WindowGlass.highlight)
                            .accessibilityHidden(true)
                    }
                }
                .padding(.horizontal, 1)
            }
            .padding(5)
            .background {
                RoundedRectangle(cornerRadius: 8)
                    .fill(WindowGlass.finish)
                    .shadow(color: .black.opacity(isHovered ? 0.36 : 0.24), radius: isHovered ? 5 : 3, x: 0, y: 2)
            }
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(
                        isFocused ? WindowGlass.highlight.opacity(0.73) : (isHovered ? WindowGlass.highlight.opacity(0.38) : WindowGlass.edge),
                        lineWidth: 0.75
                    )
                    .allowsHitTesting(false)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(L10n.historyBoardHelp)
        .accessibilityLabel(Text(pin.label))
        .accessibilityHint(Text(L10n.historyBoardHelp))
        .accessibilityAddTraits(isFocused ? .isSelected : [])
    }
}

struct HistoryThumbnail: View {
    let data: Data?
    var fallbackSymbol = "photo"

    @State private var thumbnail: CGImage?

    var body: some View {
        ZStack {
            WindowGlass.background.opacity(0.72)
            if let thumbnail {
                Image(decorative: thumbnail, scale: 1, orientation: .up)
                    .resizable()
                    .scaledToFit()
                    .padding(2)
            } else {
                Image(systemName: fallbackSymbol)
                    .font(.system(size: 15, weight: .medium))
                    .foregroundStyle(WindowGlass.muted)
            }
        }
        .accessibilityHidden(true)
        .task {
            guard let data, thumbnail == nil else { return }
            let image = await Self.decode(data)
            if !Task.isCancelled { thumbnail = image }
        }
    }

    @concurrent
    private nonisolated static func decode(_ data: Data) async -> CGImage? {
        guard !Task.isCancelled,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 320,
            kCGImageSourceShouldCacheImmediately: true,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}

struct HistoryScreenshotPreview: View {
    let pin: HistoryCapture.Pin
    let onAsk: () -> Void

    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(spacing: 12) {
            heading
            image
        }
        .padding(16)
        .background(WindowGlass.finish)
        .background(WindowGlass.background)
    }

    private var heading: some View {
        HStack(spacing: 10) {
            Text(pin.label)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            Spacer()
            Button(L10n.historyFocusSelection, action: onAsk)
                .buttonStyle(CaptureGlassButtonStyle())
            Button {
                dismiss()
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(CaptureGlassButtonStyle(compact: true))
            .keyboardShortcut(.cancelAction)
            .help(L10n.captureClose)
            .accessibilityLabel(Text(L10n.captureClose))
        }
    }

    private var image: some View {
        ZStack {
            Color(white: 0.10)
            if let image = NSImage(data: pin.png) {
                Image(nsImage: image)
                    .resizable()
                    .scaledToFit()
                    .padding(12)
                    .accessibilityLabel(Text(L10n.historyScreenshotHeading))
            } else {
                Text(L10n.agentErrorImage)
                    .foregroundStyle(.white)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipShape(.rect(cornerRadius: 9))
        .overlay {
            RoundedRectangle(cornerRadius: 9)
                .strokeBorder(WindowGlass.rim, lineWidth: 0.75)
                .allowsHitTesting(false)
        }
    }
}
