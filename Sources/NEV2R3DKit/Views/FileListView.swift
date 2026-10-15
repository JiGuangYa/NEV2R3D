import SwiftUI

@MainActor
public struct FileListView: View {
    @ObservedObject private var controller: ConversionController
    private let showsFailedOnly: Bool
    private let onOverwrite: ((ConversionItem) -> Void)?
    @State private var selection = Set<UUID>()
    @State private var sortOrder: [KeyPathComparator<ConversionItem>] = []

    package static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    public init(
        controller: ConversionController,
        showsFailedOnly: Bool = false,
        onOverwrite: ((ConversionItem) -> Void)? = nil
    ) {
        _controller = ObservedObject(wrappedValue: controller)
        self.showsFailedOnly = showsFailedOnly
        self.onOverwrite = onOverwrite
    }

    public var body: some View {
        let folderLabels = ConversionItem.sourceFolderLabels(for: controller.items)

        Table(rows, selection: $selection, sortOrder: $sortOrder) {
            TableColumn(L10n.string(.tableName), value: \.fileName, comparator: .localizedStandard) { item in
                HStack(spacing: 8) {
                    StatusIcon(status: item.status)
                        .frame(width: 16)
                    Text(item.fileName)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .help(item.sourceURL.path(percentEncoded: false))
            }
            .width(min: 150, ideal: 190)

            TableColumn(L10n.string(.tableSource)) { item in
                Label {
                    Text(folderLabels[item.id] ?? "")
                        .lineLimit(1)
                        .truncationMode(.middle)
                } icon: {
                    Image(systemName: "folder")
                }
                .foregroundStyle(.secondary)
            }
            .width(min: 90, ideal: 160)

            TableColumn(L10n.string(.tableOutput)) { item in
                Text(item.outputURL.lastPathComponent)
                    .lineLimit(1)
                    .truncationMode(.middle)
                    .foregroundStyle(item.isRenamed ? Color.primary : Color.secondary)
                    .help(item.outputURL.path(percentEncoded: false))
            }
            .width(min: 90, ideal: 150)

            TableColumn(L10n.string(.tableStatus)) { item in
                StatusCell(item: item, overwrite: overwriteAction(for: item))
            }
            .width(min: 110, ideal: 220)

            TableColumn(L10n.string(.tableSize), value: \.fileSize) { item in
                Text(Self.sizeFormatter.string(fromByteCount: item.fileSize))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .width(min: 60, ideal: 76)
            .alignment(.trailing)
        }
        .contextMenu(forSelectionType: UUID.self) { ids in
            contextMenu(for: ids)
        } primaryAction: { ids in
            reveal(ids)
        }
        .onDeleteCommand {
            controller.remove(itemIDs: selection)
        }
    }

    private var rows: [ConversionItem] {
        var rows = showsFailedOnly ? controller.items.filter { $0.status == .failed } : controller.items
        if !sortOrder.isEmpty {
            rows.sort(using: sortOrder)
        }
        return rows
    }

    @ViewBuilder
    private func contextMenu(for ids: Set<UUID>) -> some View {
        if ids.count == 1, let item = controller.items.first(where: { ids.contains($0.id) }), let overwrite = overwriteAction(for: item) {
            Button(action: overwrite) {
                Text(verbatim: L10n.string(.fileListOverwriteHelp))
            }
            Divider()
        }

        Button(L10n.string(.actionRevealInFinder)) {
            reveal(ids)
        }
        .disabled(ids.isEmpty)

        if !controller.isConverting && controller.items.contains(where: { ids.contains($0.id) && $0.status == .pending }) {
            Divider()
            Button(role: .destructive) {
                controller.remove(itemIDs: ids)
            } label: {
                Text(verbatim: L10n.string(.fileListRemove))
            }
        }
    }

    private func reveal(_ ids: Set<UUID>) {
        let urls = controller.items
            .filter { ids.contains($0.id) }
            .map { FileManager.default.fileExists(atPath: $0.outputURL.path) ? $0.outputURL : $0.sourceURL }
        guard !urls.isEmpty else { return }
        NSWorkspace.shared.activateFileViewerSelecting(urls)
    }

    private func overwriteAction(for item: ConversionItem) -> (() -> Void)? {
        guard let onOverwrite, item.hasOutputConflict, !controller.isConverting else { return nil }
        return { onOverwrite(item) }
    }
}

@MainActor
private struct StatusIcon: View {
    let status: ConversionStatus

    var body: some View {
        switch status {
        case .pending:
            Image(systemName: "circle")
                .foregroundStyle(.tertiary)
        case .converting:
            ProgressView()
                .controlSize(.mini)
        case .completed:
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
        case .verified:
            Image(systemName: "checkmark.seal.fill")
                .foregroundStyle(.green)
        case .skipped:
            Image(systemName: "minus.circle.fill")
                .foregroundStyle(.orange)
        case .failed:
            Image(systemName: "xmark.circle.fill")
                .foregroundStyle(.red)
        }
    }
}

@MainActor
private struct StatusCell: View {
    let item: ConversionItem
    let overwrite: (() -> Void)?

    var body: some View {
        HStack(spacing: 6) {
            Text(statusText)
                .lineLimit(1)
                .truncationMode(.tail)
                .foregroundStyle(statusColor)
                .help(item.errorMessage ?? statusText)

            if let overwrite {
                Spacer(minLength: 4)
                Button(L10n.string(.fileListOverwrite), action: overwrite)
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help(L10n.string(.fileListOverwriteHelp))
            }
        }
    }

    private var statusText: String {
        switch item.status {
        case .pending: return L10n.string(.statusPending)
        case .converting: return L10n.string(.statusConverting)
        case .completed: return L10n.string(.statusCompleted)
        case .verified: return L10n.string(.statusVerified)
        case .skipped: return item.errorMessage ?? L10n.string(.statusSkipped)
        case .failed: return item.errorMessage ?? L10n.string(.statusFailed)
        }
    }

    private var statusColor: Color {
        switch item.status {
        case .pending: return .secondary
        case .converting: return .accentColor
        case .completed, .verified: return .green
        case .skipped: return .orange
        case .failed: return .red
        }
    }
}
