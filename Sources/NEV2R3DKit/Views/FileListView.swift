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
                    Image(systemName: "film")
                        .foregroundStyle(.secondary)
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
                StatusCell(
                    item: item,
                    progress: item.status == .converting ? controller.progress : nil,
                    overwrite: overwriteAction(for: item)
                )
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

        if controller.items.contains(where: { ids.contains($0.id) && $0.sha256 != nil }) {
            Button(L10n.string(.fileListCopyChecksum)) {
                copyChecksums(ids)
            }
        }

        if !controller.isConverting && controller.items.contains(where: { ids.contains($0.id) && $0.status == .pending }) {
            Divider()
            Button(role: .destructive) {
                controller.remove(itemIDs: ids)
            } label: {
                Text(verbatim: L10n.string(.fileListRemove))
            }
        }
    }

    // `shasum -a 256` format, so the copied text can be checked later with `shasum -c`.
    private func copyChecksums(_ ids: Set<UUID>) {
        let lines = controller.items
            .filter { ids.contains($0.id) }
            .compactMap { item in item.sha256.map { "\($0)  \(item.outputURL.lastPathComponent)" } }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(lines.joined(separator: "\n"), forType: .string)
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
private struct StatusCell: View {
    let item: ConversionItem
    let progress: ConversionProgress?
    let overwrite: (() -> Void)?

    var body: some View {
        HStack(spacing: 8) {
            if item.status == .converting {
                // A fresh bar per phase, so moving on to verification restarts it instead of
                // animating backwards from the finished copy.
                PhaseProgressBar(
                    fraction: progress?.currentPhaseFraction ?? 0,
                    color: progress?.currentPhase == .verifying ? .green : .accentColor
                )
                .frame(width: 72, height: 5)
                .id(progress?.currentPhase)
                Text(verbatim: phaseText)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            } else {
                StatusBadge(title: badgeTitle, color: statusColor)
                    .help(item.errorMessage ?? item.sha256.map { "SHA-256 \($0)" } ?? badgeTitle)

                if item.status == .failed, let message = item.errorMessage {
                    Text(verbatim: message)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .help(message)
                }
            }

            if let overwrite {
                Spacer(minLength: 4)
                Button(L10n.string(.fileListOverwrite), action: overwrite)
                    .buttonStyle(.glass)
                    .controlSize(.small)
                    .help(L10n.string(.fileListOverwriteHelp))
            }
        }
    }

    private var phaseText: String {
        let percent = Int(((progress?.currentPhaseFraction ?? 0) * 100).rounded(.down))
        switch progress?.currentPhase {
        case .verifying:
            return L10n.string(progress?.isBackingUp == true ? .progressVerifyingBackup : .progressVerifying, percent)
        case .copying, nil:
            return L10n.string(progress?.isBackingUp == true ? .progressBackingUp : .progressCopying, percent)
        }
    }

    private var badgeTitle: String {
        switch item.status {
        case .pending: return L10n.string(.statusPending)
        case .converting: return L10n.string(.statusConverting)
        case .completed: return L10n.string(.statusDone)
        case .verified: return L10n.string(.statusVerified)
        case .skipped: return L10n.string(.statusSkipped)
        case .failed: return L10n.string(.statusError)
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

@MainActor
private struct PhaseProgressBar: View {
    let fraction: Double
    let color: Color

    var body: some View {
        GeometryReader { proxy in
            Capsule()
                .fill(color)
                .frame(width: max(proxy.size.width * min(max(fraction, 0), 1), proxy.size.height))
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.secondary.opacity(0.2), in: Capsule())
        }
        // Matches the controller's refresh interval, so the bar moves smoothly without lagging.
        .animation(.linear(duration: 0.25), value: fraction)
        .accessibilityHidden(true)
    }
}

@MainActor
private struct StatusBadge: View {
    let title: String
    let color: Color

    var body: some View {
        Text(verbatim: title)
            .font(.caption.weight(.semibold))
            .foregroundStyle(color)
            .lineLimit(1)
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
    }
}
