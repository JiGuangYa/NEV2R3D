import SwiftUI

@MainActor
public struct MainView: View {
    @ObservedObject private var controller: ConversionController
    @StateObject private var mediaBrowserController: MediaBrowserController
    @State private var selectedTab: MainTab = .convert
    @State private var isConfirmingDeleteOriginal = false
    @State private var overwriteCandidate: ConversionItem?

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
                Task {
                    await controller.addFiles(urls: urls)
                }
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
        .background(WindowCloseGuard(isClosable: !controller.isConverting))
        .onAppear {
            CompletionNotifier.requestAuthorization()
        }
        .animation(.easeInOut(duration: 0.2), value: controller.isConverting)
    }

    private var conversionContent: some View {
        VStack(alignment: .leading, spacing: 16) {
            header
            DropZoneView(controller: controller)
            FileListView(controller: controller) { item in
                requestStart(overwriting: item)
            }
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
                ProgressView(value: progress.fractionCompleted)
                    .progressViewStyle(.linear)
                    .transition(.opacity)
            }

            HStack(spacing: 12) {
                if controller.isConverting, let progress = controller.progress {
                    Text(verbatim: currentFileText(progress))
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Text(verbatim: progressText(progress))
                        .lineLimit(1)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .layoutPriority(1)
                } else {
                    Spacer()
                }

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
                        requestStart()
                    }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(!controller.canStart)
                    .confirmationDialog(
                        L10n.string(.confirmDeleteTitle),
                        isPresented: $isConfirmingDeleteOriginal
                    ) {
                        Button(L10n.string(.confirmDeleteAction), role: .destructive) {
                            performStart()
                        }
                        Button(L10n.string(.actionCancel), role: .cancel) {
                            overwriteCandidate = nil
                        }
                    } message: {
                        Text(verbatim: L10n.string(
                            .confirmDeleteMessage,
                            overwriteCandidate == nil
                                ? controller.items.filter { $0.status.isReadyForConversion }.count
                                : 1
                        ))
                    }
                }
            }
        }
    }

    private func requestStart(overwriting item: ConversionItem? = nil) {
        overwriteCandidate = item
        if controller.deleteOriginalAfterConversion {
            isConfirmingDeleteOriginal = true
        } else {
            performStart()
        }
    }

    private func performStart() {
        let item = overwriteCandidate
        overwriteCandidate = nil
        Task {
            if let item {
                await controller.overwriteExistingOutput(of: item)
            } else {
                await controller.startConversion()
            }
        }
    }

    private func currentFileText(_ progress: ConversionProgress) -> String {
        let percent = Int((progress.currentPhaseFraction * 100).rounded(.down))
        switch progress.currentPhase {
        case .copying:
            return "\(progress.currentFileName) · \(L10n.string(.progressCopying, percent))"
        case .verifying:
            return "\(progress.currentFileName) · \(L10n.string(.progressVerifying, percent))"
        case nil:
            return progress.currentFileName
        }
    }

    private func progressText(_ progress: ConversionProgress) -> String {
        let formatter = FileListView.sizeFormatter
        var parts = [
            L10n.string(.progressFormat, progress.completed, progress.total),
            "\(formatter.string(fromByteCount: progress.processedBytes)) / \(formatter.string(fromByteCount: progress.totalBytes))"
        ]
        if let bytesPerSecond = progress.bytesPerSecond {
            parts.append(L10n.string(.progressSpeed, formatter.string(fromByteCount: Int64(bytesPerSecond))))
        }
        if let seconds = progress.estimatedSecondsRemaining, let remaining = Self.remainingText(seconds) {
            parts.append(L10n.string(.progressRemaining, remaining))
        }
        return parts.joined(separator: " · ")
    }

    // Rounded up to 5 s or 1 min so the estimate doesn't flicker on every update.
    private static func remainingText(_ seconds: Double) -> String? {
        if seconds < 60 {
            return secondsFormatter.string(from: max((seconds / 5).rounded(.up) * 5, 5))
        }
        return minutesFormatter.string(from: (seconds / 60).rounded(.up) * 60)
    }

    private static let secondsFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.second]
        formatter.unitsStyle = .abbreviated
        return formatter
    }()

    private static let minutesFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter
    }()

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

/// Closing the window quits the app, so it is disabled while a conversion is running; ⌘Q still
/// works and asks first.
private struct WindowCloseGuard: NSViewRepresentable {
    let isClosable: Bool

    func makeNSView(context: Context) -> CloseGuardView {
        let view = CloseGuardView()
        view.isClosable = isClosable
        return view
    }

    func updateNSView(_ nsView: CloseGuardView, context: Context) {
        nsView.isClosable = isClosable
    }
}

private final class CloseGuardView: NSView {
    var isClosable = true {
        didSet {
            apply()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    private func apply() {
        guard let window else { return }
        if isClosable {
            window.styleMask.insert(.closable)
        } else {
            window.styleMask.remove(.closable)
        }
    }
}
