import AppKit
import SwiftData
import SwiftUI

struct HistoryWindowContent: View {
    let controller: FrameLensController

    var body: some View {
        if let store = controller.historyStore {
            HistoryView(store: store, cancel: controller.cancelRequest, openCodex: controller.launchCodexThread)
                .modelContainer(store.container)
        } else {
            ContentUnavailableView {
                Label(L10n.historyUnavailable, systemImage: "externaldrive.badge.exclamationmark")
            } description: {
                Text(controller.historyIssue ?? L10n.historyDatabaseError)
            } actions: {
                Button(L10n.retry) { controller.prepareHistory() }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
    }
}

private struct HistoryView: View {
    @Query(sort: \AnalysisRecord.createdAt, order: .reverse) private var records: [AnalysisRecord]
    @State private var selection: UUID?
    let store: HistoryStore
    let cancel: (UUID) -> Void
    let openCodex: (String, UUID?) -> String?

    var body: some View {
        NavigationSplitView {
            List(selection: $selection) {
                ForEach(records, id: \.id) { record in
                    HistorySidebarRow(record: record, status: store.pendingOutcome(for: record.id)?.status ?? record.status)
                        .tag(record.id)
                }
            }
            .listStyle(.sidebar)
            .navigationSplitViewColumnWidth(min: 198, ideal: 230, max: 284)
        } detail: {
            Group {
                if records.isEmpty {
                    ContentUnavailableView {
                        Label(L10n.historyEmpty, systemImage: "clock.arrow.circlepath")
                    } description: {
                        Text(L10n.historyEmptyDescription)
                    }
                } else if let selection, let record = records.first(where: { $0.id == selection }) {
                    HistoryDetail(
                        record: record, pending: store.pendingOutcome(for: record.id),
                        onCancel: { cancel(record.id) }, onRetrySave: store.retryPendingWrites,
                        onOpenCodex: { openCodex($0, record.conversationID) }
                    )
                    .id(record.id)
                } else {
                    ContentUnavailableView {
                        Label(L10n.historyChooseRecord, systemImage: "sidebar.left")
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .navigationSplitViewStyle(.balanced)
        .tint(.indigo)
        .onChange(of: records.first?.id, initial: true) { _, latest in
            if selection == nil { selection = latest }
        }
    }
}

private struct HistorySidebarRow: View {
    let record: AnalysisRecord
    let status: RequestStatus

    var body: some View {
        HStack(spacing: 8) {
            WindowSidebarIcon(
                symbol: record.action.symbol,
                tint: record.action == .translate ? .teal : .indigo
            )
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text(record.action.title)
                        .font(.body.weight(.medium))
                    Spacer(minLength: 2)
                    Text(status.title)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

private struct HistoryDetail: View {
    let record: AnalysisRecord
    let pending: AnalysisOutcome?
    let onCancel: () -> Void
    let onRetrySave: () -> Void
    let onOpenCodex: (String) -> String?
    @State private var codexIssue: String?

    private var status: RequestStatus { pending?.status ?? record.status }
    private var result: String? { pending?.result ?? record.result }

    var body: some View {
        WindowPage {
            heading
            if pending != nil {
                HStack {
                    Text(L10n.historyUpdatePending)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.retry, action: onRetrySave)
                        .buttonStyle(.bordered)
                }
            }
            if let codexIssue {
                Text(codexIssue)
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            if let result {
                WindowSurface {
                    Text(result)
                        .lineSpacing(4)
                        .textSelection(.enabled)
                        .padding(15)
                }
            } else if let message = pending?.error ?? record.errorMessage {
                WindowSurface {
                    Text(message)
                        .textSelection(.enabled)
                        .padding(15)
                }
            } else if status == .running {
                WindowSurface {
                    ProgressView(L10n.statusProcessing)
                        .controlSize(.small)
                        .padding(15)
                }
            }
            if let image = NSImage(data: record.screenshot) {
                section(L10n.historyScreenshotHeading) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .clipShape(RoundedRectangle(cornerRadius: 8))
                        .frame(maxWidth: .infinity, maxHeight: 186, alignment: .leading)
                        .padding(10)
                        .accessibilityLabel(Text(L10n.historyScreenshot))
                }
            }
            if let note = record.note {
                section(L10n.historyNote) {
                    Text(note)
                        .textSelection(.enabled)
                        .padding(15)
                }
            }
            Text(L10n.historyRequestID(record.id.uuidString))
                .font(.caption.monospaced())
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
    }

    private var heading: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                Text(record.action.resultTitle)
                    .font(.title2.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                HStack(spacing: 8) {
                    Text(record.provider.title)
                    Text(status.title)
                        .fontWeight(.medium)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                Text(record.createdAt, format: .dateTime.year().month().day().hour().minute().second())
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            HStack(spacing: 8) {
                if let result {
                    CopyResultButton(text: result)
                    if let threadID = pending?.codexThreadID ?? record.codexThreadID {
                        Button(L10n.chatOpenCodex) { codexIssue = onOpenCodex(threadID) }
                    }
                } else if status == .running {
                    Button(L10n.cancel, action: onCancel)
                }
            }
            .buttonStyle(.bordered)
        }
    }

    private func section<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            WindowSurface(content: content)
        }
    }
}
