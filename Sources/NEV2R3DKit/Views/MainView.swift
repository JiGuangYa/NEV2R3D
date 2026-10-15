import SwiftUI

@MainActor
public struct MainView: View {
    @ObservedObject private var controller: ConversionController
    @StateObject private var mediaBrowserController: MediaBrowserController
    @State private var selectedTab: MainTab = .convert
    @State private var isConfirmingDeleteOriginal = false

    public init(controller: ConversionController) {
        _controller = ObservedObject(wrappedValue: controller)
        _mediaBrowserController = StateObject(wrappedValue: MediaBrowserController())
    }

    public var body: some View {
        TabView(selection: $selectedTab) {
            conversionContent
                .tabItem {
                    Label(L10n.string(.tabConvert), systemImage: "arrow.triangle.2.circlepath")
                }
                .tag(MainTab.convert)

            MediaBrowserView(
                controller: mediaBrowserController,
                isActive: selectedTab == .media
            ) { urls in
                controller.addFiles(urls: urls)
                selectedTab = .convert
            }
            .tabItem {
                Label(L10n.string(.tabMedia), systemImage: "film.stack")
            }
            .tag(MainTab.media)
        }
        .padding(20)
        .frame(
            minWidth: WindowMetrics.minimumWidth,
            idealWidth: WindowMetrics.defaultWidth,
            maxWidth: WindowMetrics.maximumWidth,
            minHeight: WindowMetrics.minimumHeight,
            idealHeight: WindowMetrics.defaultHeight,
            maxHeight: .infinity,
            alignment: .topLeading
        )
        .onAppear {
            CompletionNotifier.requestAuthorization()
        }
        .animation(.easeInOut(duration: 0.2), value: controller.isConverting)
    }

    private var conversionContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            DropZoneView(controller: controller)
            FileListView(controller: controller)
            outputSection
            bottomBar
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: L10n.string(.appTitle))
                .font(.largeTitle.weight(.semibold))
                .foregroundStyle(.primary)

            Text(verbatim: L10n.string(.appSubtitle))
                .font(.title3)
                .foregroundStyle(.secondary)
        }
    }

    private var outputSection: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(verbatim: L10n.string(.outputLabel))
                    .font(.body.weight(.medium))

                if let dir = controller.outputDirectory {
                    Text(dir.path(percentEncoded: false))
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                } else {
                    Text(verbatim: L10n.string(.outputPlaceholder))
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }

                Spacer()

                Button(L10n.string(.outputSelect)) {
                    selectOutputDirectory()
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .disabled(controller.isConverting)
            }

            Toggle(L10n.string(.outputSkipExisting), isOn: $controller.skipExisting)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(controller.isConverting)

            Toggle(L10n.string(.outputVerifyAfterConversion), isOn: $controller.verifyAfterConversion)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(controller.isConverting || controller.deleteOriginalAfterConversion)
                .help(controller.deleteOriginalAfterConversion ? L10n.string(.outputVerifyRequiredForDelete) : "")

            Toggle(L10n.string(.outputDeleteOriginalAfterConversion), isOn: $controller.deleteOriginalAfterConversion)
                .font(.caption)
                .foregroundStyle(.secondary)
                .disabled(controller.isConverting)

            if let storagePreflight = controller.storagePreflight {
                HStack(spacing: 6) {
                    Image(systemName: storagePreflight.hasEnoughSpace ? "externaldrive.fill" : "exclamationmark.triangle.fill")
                    Text(verbatim: storageText(storagePreflight))
                        .lineLimit(2)
                }
                .font(.caption)
                .foregroundStyle(storagePreflight.hasEnoughSpace ? Color.secondary : Color.red)
                .transition(.opacity)
            }

            if let manifestErrorMessage = controller.manifestErrorMessage {
                HStack(spacing: 6) {
                    Image(systemName: "exclamationmark.triangle.fill")
                    Text(verbatim: L10n.string(.manifestFailed, manifestErrorMessage))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.red)
                .transition(.opacity)
            } else if let manifestURL = controller.lastManifestURL {
                HStack(spacing: 6) {
                    Image(systemName: "doc.text.fill")
                    Text(verbatim: L10n.string(.manifestWritten, manifestURL.path(percentEncoded: false)))
                        .lineLimit(2)
                        .truncationMode(.middle)
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .transition(.opacity)
            }
        }
    }

    private var bottomBar: some View {
        VStack(spacing: 12) {
            if controller.isConverting, let progress = controller.progress {
                HStack(spacing: 10) {
                    ProgressView(value: Double(progress.completed), total: Double(progress.total))
                        .progressViewStyle(.linear)

                    Text(progressText(progress))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .transition(.opacity)
            }

            HStack {
                Spacer()

                if controller.isConverting {
                    Button(role: .destructive) {
                        controller.cancelConversion()
                    } label: {
                        Text(verbatim: L10n.string(.actionCancel))
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.large)
                } else {
                    Button(L10n.string(.actionStart)) {
                        if controller.deleteOriginalAfterConversion {
                            isConfirmingDeleteOriginal = true
                        } else {
                            startConversion()
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!controller.canStart)
                    .confirmationDialog(
                        L10n.string(.confirmDeleteTitle),
                        isPresented: $isConfirmingDeleteOriginal
                    ) {
                        Button(L10n.string(.confirmDeleteAction), role: .destructive) {
                            startConversion()
                        }
                        Button(L10n.string(.actionCancel), role: .cancel) {}
                    } message: {
                        Text(verbatim: L10n.string(
                            .confirmDeleteMessage,
                            controller.items.filter { $0.status.isReadyForConversion }.count
                        ))
                    }
                }
            }
        }
    }

    private func startConversion() {
        Task {
            await controller.startConversion()
        }
    }

    private func progressText(_ progress: ConversionProgress) -> String {
        let count = L10n.string(.progressFormat, progress.completed, progress.total)
        let bytes = FileListView.sizeFormatter.string(fromByteCount: progress.processedBytes)
        return "\(count) · \(bytes)"
    }

    private func storageText(_ storagePreflight: StoragePreflight) -> String {
        let required = FileListView.sizeFormatter.string(fromByteCount: storagePreflight.requiredBytes)

        guard let availableBytes = storagePreflight.availableBytes,
              let remainingBytes = storagePreflight.remainingBytes
        else {
            return L10n.string(.storageUnavailable, required)
        }

        let available = FileListView.sizeFormatter.string(fromByteCount: availableBytes)
        let remaining = FileListView.sizeFormatter.string(fromByteCount: remainingBytes)
        let info = L10n.string(.storageInfo, required, available, remaining)

        if storagePreflight.hasEnoughSpace {
            return info
        }

        return "\(info) · \(L10n.string(.storageInsufficient))"
    }

    private func selectOutputDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = true

        if panel.runModal() == .OK, let url = panel.url {
            controller.updateOutputDirectory(url)
        }
    }
}

private enum MainTab: Hashable {
    case convert
    case media
}
