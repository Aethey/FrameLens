import AppKit
import SwiftUI

struct SelectionMentionQuery: Equatable {
    let range: NSRange
    let prefix: String

    init?(text: String, selection: NSRange) {
        guard selection.length == 0, let insertionPoint = Range(selection, in: text)?.lowerBound else { return nil }
        self.init(text: text, caret: insertionPoint)
    }

    init?(text: String, caret: String.Index) {
        guard let caret = caret.samePosition(in: text) else { return nil }
        var digitsStart = caret
        while digitsStart > text.startIndex {
            let previous = text.index(before: digitsStart)
            guard text[previous].isASCII, text[previous].isNumber else { break }
            digitsStart = previous
        }
        guard digitsStart > text.startIndex else { return nil }
        let marker = text.index(before: digitsStart)
        guard text[marker] == "@" else { return nil }

        var end = caret
        while end < text.endIndex, text[end].isASCII, text[end].isNumber {
            end = text.index(after: end)
        }
        range = NSRange(marker..<end, in: text)
        prefix = String(text[digitsStart..<caret])
    }

    func choices(in selections: [Int: NumberedSelection]) -> [NumberedSelection] {
        selections.values
            .filter { String($0.number).hasPrefix(prefix) }
            .sorted { $0.number < $1.number }
    }

    func edit(
        for number: Int, in text: String
    ) -> (target: Range<String.Index>, replacement: String, caret: NSRange)? {
        guard let target = Range(range, in: text), text[target].first == "@" else { return nil }
        // Insert a separator when the new mention would otherwise run into an ASCII word.
        let suffix = text[target.upperBound...]
        let startsWord = suffix.first.map { $0.isASCII && ($0.isLetter || $0 == "_") } == true
        let startsDomain = suffix.first == "." && suffix.dropFirst().first.map { $0.isASCII && ($0.isLetter || $0.isNumber) } == true
        let needsSeparator = suffix.isEmpty || startsWord || startsDomain
        let replacement = "@\(number)" + (needsSeparator ? " " : "")
        let caret = NSRange(location: range.location + replacement.utf16.count, length: 0)
        return (target, replacement, caret)
    }
}

struct NumberedSelectionRow: View {
    enum Action {
        case choose((Int) -> Void)
        case preview((NSImage) -> Void)
    }

    static let height: CGFloat = 60
    let selections: [NumberedSelection]
    let action: Action
    var onRemove: ((Int) -> Void)? = nil
    @State private var hoveredNumber: Int? = nil

    var body: some View {
        ScrollView(.horizontal) {
            LazyHStack(spacing: 6) {
                ForEach(selections, id: \.number) { selection in
                    item(for: selection)
                }
            }
            .padding(.horizontal, 1)
        }
        .scrollIndicators(.hidden)
        .frame(height: Self.height)
    }

    @ViewBuilder
    private func item(for selection: NumberedSelection) -> some View {
        let image = NSImage(data: selection.png)
        switch action {
        case .choose(let choose):
            let label = "@\(selection.number)"
            Button { choose(selection.number) } label: {
                thumbnail(image: image, label: label)
                    .overlay {
                        RoundedRectangle(cornerRadius: 7)
                            .strokeBorder(.primary.opacity(selection.number == selections.first?.number ? 0.3 : 0.12))
                    }
            }
            .buttonStyle(.plain)
            .accessibilityLabel(Text(label))
        case .preview(let open):
            if let image {
                let preview = thumbnail(image: image, label: String(selection.number))
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { open(image) }
                    .help(Text(L10n.captureScreenshotPreviewHelp))
                    .accessibilityLabel(Text("\(L10n.historyScreenshot) \(selection.number)"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { open(image) }
                if let onRemove {
                    preview
                        .overlay(alignment: .topTrailing) {
                            if hoveredNumber == selection.number {
                                Button { onRemove(selection.number) } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 9, weight: .semibold))
                                        .foregroundStyle(.white)
                                        .frame(width: 21, height: 21)
                                        .background(.black.opacity(0.9), in: Circle())
                                        .contentShape(Circle())
                                }
                                .buttonStyle(.plain)
                                .padding(2)
                                .help(L10n.captureRemoveSelection)
                                .accessibilityLabel(Text(L10n.captureRemoveSelection))
                            }
                        }
                        .onHover { hovering in
                            if hovering {
                                hoveredNumber = selection.number
                            } else if hoveredNumber == selection.number {
                                hoveredNumber = nil
                            }
                        }
                        .accessibilityAction(named: Text(L10n.captureRemoveSelection)) { onRemove(selection.number) }
                } else {
                    preview
                }
            }
        }
    }

    private func thumbnail(image: NSImage?, label: String) -> some View {
        VStack(spacing: 3) {
            ZStack {
                RoundedRectangle(cornerRadius: 5)
                    .fill(.primary.opacity(0.075))
                if let image {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .padding(3)
                }
            }
            .frame(height: 36)
            .accessibilityHidden(true)

            Text(label)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(.white)
                .padding(.horizontal, 5)
                .frame(height: 14)
                .background(.black, in: Capsule())
        }
        .padding(.horizontal, 4)
        .frame(width: 68, height: Self.height)
    }
}
