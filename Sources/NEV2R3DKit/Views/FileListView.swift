import SwiftUI

@MainActor
public struct FileListView: View {
    @ObservedObject private var controller: ConversionController

    package static let sizeFormatter: ByteCountFormatter = {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }()

    public init(controller: ConversionController) {
        _controller = ObservedObject(wrappedValue: controller)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: L10n.string(.fileListCount, controller.items.count))
                    .font(.body.weight(.medium))
                    .foregroundStyle(.primary)

                Spacer()

                if !controller.items.isEmpty && !controller.isConverting {
                    Button(L10n.string(.fileListClear)) {
                        controller.clearAll()
                    }
                    .buttonStyle(.plain)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }

            if controller.items.isEmpty {
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(.regularMaterial)

                    Text(verbatim: L10n.string(.fileListEmpty))
                        .font(.body)
                        .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, minHeight: 140, maxHeight: .infinity)
            } else {
                let folderLabels = ConversionItem.sourceFolderLabels(for: controller.items)

                List {
                    ForEach(controller.items) { item in
                        FileRow(item: item, folderLabel: folderLabels[item.id])
                            .contextMenu {
                                if item.status == .pending && !controller.isConverting {
                                    Button(role: .destructive) {
                                        controller.remove(item: item)
                                    } label: {
                                        Text(verbatim: L10n.string(.fileListRemove))
                                    }
                                }
                            }
                    }
                    .onDelete { offsets in
                        controller.removeItems(atOffsets: offsets)
                    }
                }
                .listStyle(.inset(alternatesRowBackgrounds: true))
                .frame(minHeight: 140, maxHeight: .infinity)
            }
        }
        .frame(maxHeight: .infinity)
    }
}

@MainActor
private struct FileRow: View {
    let item: ConversionItem
    let folderLabel: String?

    var body: some View {
        HStack(spacing: 8) {
            statusIcon
                .frame(width: 18)

            Text(item.sourceURL.lastPathComponent)
                .font(.body)
                .lineLimit(1)
                .truncationMode(.middle)
                .layoutPriority(1)

            if let folderLabel, !folderLabel.isEmpty {
                HStack(spacing: 3) {
                    Image(systemName: "folder")
                    Text(verbatim: folderLabel)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }

            if item.isRenamed {
                Text(verbatim: L10n.string(.fileListOutputName, item.outputURL.lastPathComponent))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            if let statusText {
                Text(statusText)
                    .font(.caption)
                    .foregroundStyle(statusColor)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer()

            Text(FileListView.sizeFormatter.string(fromByteCount: item.fileSize))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .help(item.sourceURL.path(percentEncoded: false))
    }

    @ViewBuilder
    private var statusIcon: some View {
        switch item.status {
        case .pending:
            Image(systemName: "circle")
                .foregroundStyle(.secondary)
        case .converting:
            ProgressView()
                .controlSize(.small)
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

    private var statusText: String? {
        switch item.status {
        case .pending: return nil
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
