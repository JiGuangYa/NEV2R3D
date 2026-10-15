import SwiftUI

@MainActor
package struct ConversionView: View {
    @ObservedObject private var controller: ConversionController
    @State private var showsFailedOnly = false
    @State private var isConfirmingDeleteOriginal = false
    @State private var overwriteCandidate: ConversionItem?

    package init(controller: ConversionController) {
        _controller = ObservedObject(wrappedValue: controller)
    }

    package var body: some View {
        Group {
            if controller.items.isEmpty {
                emptyState
            } else {
                FileListView(controller: controller, showsFailedOnly: showsFailedOnly) { item in
                    requestStart(overwriting: item)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ConversionBar(controller: controller) {
                requestStart()
            }
        }
        .acceptsFileDrops(into: controller)
        .navigationSubtitle(subtitle)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Menu {
                    Button(L10n.string(.dropZoneSelectFiles)) {
                        addFiles(FilePanels.chooseFiles())
                    }
                    Button(L10n.string(.dropZoneSelectFolder)) {
                        addFiles(FilePanels.chooseFolders())
                    }
                } label: {
                    Label(L10n.string(.toolbarAdd), systemImage: "plus")
                }
                .help(L10n.string(.toolbarAdd))
                .accessibilityLabel(L10n.string(.toolbarAdd))
            }

            ToolbarSpacer(.fixed, placement: .primaryAction)

            ToolbarItemGroup(placement: .primaryAction) {
                Toggle(isOn: $showsFailedOnly) {
                    Label(L10n.string(.toolbarFailedOnly), systemImage: "exclamationmark.triangle")
                }
                .toggleStyle(.button)
                .disabled(failedCount == 0)
                .help(L10n.string(.toolbarFailedOnly))

                Button {
                    showsFailedOnly = false
                    controller.clearAll()
                } label: {
                    Label(L10n.string(.fileListClear), systemImage: "trash")
                }
                .disabled(controller.items.isEmpty || controller.isConverting)
                .help(L10n.string(.fileListClear))
            }
        }
        .onChange(of: failedCount) { _, count in
            if count == 0 {
                showsFailedOnly = false
            }
        }
        .confirmationDialog(L10n.string(.confirmDeleteTitle), isPresented: $isConfirmingDeleteOriginal) {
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

    private var emptyState: some View {
        ContentUnavailableView {
            Label(L10n.string(.dropZoneHint), systemImage: "folder.badge.plus")
        } description: {
            Text(verbatim: L10n.string(.appSubtitle))
        } actions: {
            if controller.isScanning {
                ProgressView(L10n.string(.fileListScanning))
                    .controlSize(.small)
            } else {
                HStack(spacing: 12) {
                    Button(L10n.string(.dropZoneSelectFiles)) {
                        addFiles(FilePanels.chooseFiles())
                    }
                    Button(L10n.string(.dropZoneSelectFolder)) {
                        addFiles(FilePanels.chooseFolders())
                    }
                }
                .buttonStyle(.glass)
                .controlSize(.large)
            }
        }
    }

    private var failedCount: Int {
        controller.items.filter { $0.status == .failed }.count
    }

    private var subtitle: String {
        guard !controller.items.isEmpty else { return "" }
        let totalBytes = controller.items.reduce(Int64(0)) { $0 + $1.fileSize }
        var parts = [L10n.string(
            .subtitleFiles,
            controller.items.count,
            FileListView.sizeFormatter.string(fromByteCount: totalBytes)
        )]
        if failedCount > 0 {
            parts.append(L10n.string(.subtitleFailed, failedCount))
        }
        if controller.isScanning {
            parts.append(L10n.string(.fileListScanning))
        }
        return parts.joined(separator: " · ")
    }

    private func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            await controller.addFiles(urls: urls)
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
}

/// Floats over the bottom of the file list. While converting, the destination morphs into the
/// progress readout and Start into Cancel.
@MainActor
private struct ConversionBar: View {
    @ObservedObject var controller: ConversionController
    let start: () -> Void
    @State private var isShowingOptions = false
    @Namespace private var glassNamespace

    var body: some View {
        GlassEffectContainer(spacing: 12) {
            HStack(spacing: 12) {
                if controller.isConverting, let progress = controller.progress {
                    progressReadout(progress)
                        .glassEffectID("status", in: glassNamespace)
                } else {
                    destinationButton
                        .glassEffectID("status", in: glassNamespace)

                    Spacer(minLength: 0)

                    optionsButton
                        .glassEffectID("options", in: glassNamespace)
                }

                actionButton
                    .glassEffectID("action", in: glassNamespace)
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 8)
        .padding(.bottom, 16)
        .animation(.smooth(duration: 0.35), value: controller.isConverting)
    }

    private var destinationButton: some View {
        Button {
            if let url = FilePanels.chooseOutputDirectory() {
                controller.updateOutputDirectory(url)
            }
        } label: {
            HStack(spacing: 10) {
                destinationIcon
                    .frame(width: 30, height: 30)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: destinationTitle)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let storage = storageText {
                        Text(verbatim: storage)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(controller.storagePreflight?.hasEnoughSpace == false ? Color.red : Color.secondary)
                            .lineLimit(1)
                    }

                    if let preflight = controller.storagePreflight, preflight.usedFraction != nil {
                        CapacityBar(preflight: preflight)
                            .frame(width: 180, height: 4)
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: 380, alignment: .leading)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .help(controller.outputDirectory?.path(percentEncoded: false) ?? L10n.string(.outputSelect))
        .accessibilityLabel(Text(verbatim: "\(L10n.string(.outputLabel)) \(destinationTitle)"))
    }

    @ViewBuilder
    private var destinationIcon: some View {
        if let path = controller.outputDirectory?.path(percentEncoded: false) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        } else {
            Image(systemName: "folder.badge.questionmark")
                .font(.title2)
                .foregroundStyle(.secondary)
        }
    }

    private var optionsButton: some View {
        Button {
            isShowingOptions.toggle()
        } label: {
            Image(systemName: "slider.horizontal.3")
                .overlay(alignment: .topTrailing) {
                    if controller.manifestErrorMessage != nil {
                        Circle()
                            .fill(.red)
                            .frame(width: 7, height: 7)
                            .offset(x: 5, y: -4)
                    }
                }
        }
        .buttonStyle(.glass)
        .buttonBorderShape(.circle)
        .controlSize(.large)
        .help(L10n.string(.optionsTitle))
        .accessibilityLabel(L10n.string(.optionsTitle))
        .popover(isPresented: $isShowingOptions, arrowEdge: .top) {
            ConversionOptionsPanel(controller: controller)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if controller.isConverting {
            Button(role: .destructive) {
                controller.cancelConversion()
            } label: {
                Text(verbatim: L10n.string(.actionCancel))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glass)
            .controlSize(.large)
            .keyboardShortcut(.cancelAction)
        } else {
            Button(action: start) {
                Text(verbatim: L10n.string(.actionStart))
                    .padding(.horizontal, 6)
            }
            .buttonStyle(.glassProminent)
            .controlSize(.large)
            .keyboardShortcut(.return, modifiers: .command)
            .disabled(!controller.canStart)
        }
    }

    private func progressReadout(_ progress: ConversionProgress) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 8) {
                Text(verbatim: currentFileText(progress))
                    .lineLimit(1)
                    .truncationMode(.middle)

                Spacer(minLength: 8)

                Text(verbatim: progressText(progress))
                    .lineLimit(1)
                    .layoutPriority(1)
            }
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)

            ProgressView(value: progress.fractionCompleted)
                .progressViewStyle(.linear)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity)
        .glassEffect(.regular, in: .capsule)
    }

    private var destinationTitle: String {
        guard let url = controller.outputDirectory else {
            return L10n.string(.outputPlaceholder)
        }
        return FileManager.default.displayName(atPath: url.path(percentEncoded: false))
    }

    private var storageText: String? {
        guard let preflight = controller.storagePreflight else { return nil }
        let formatter = FileListView.sizeFormatter
        let required = formatter.string(fromByteCount: preflight.requiredBytes)
        guard let available = preflight.availableBytes else {
            return L10n.string(.storageUnavailable, required)
        }
        let text = L10n.string(.outputSpace, required, formatter.string(fromByteCount: available))
        return preflight.hasEnoughSpace ? text : "\(text) · \(L10n.string(.storageInsufficient))"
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
}

@MainActor
private struct ConversionOptionsPanel: View {
    @ObservedObject var controller: ConversionController

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: L10n.string(.optionsTitle))
                .font(.headline)

            VStack(alignment: .leading, spacing: 10) {
                optionRow(L10n.string(.outputSkipExisting), isOn: $controller.skipExisting)

                optionRow(L10n.string(.outputVerifyAfterConversion), isOn: $controller.verifyAfterConversion)
                    .disabled(controller.deleteOriginalAfterConversion)

                if controller.deleteOriginalAfterConversion {
                    Text(verbatim: L10n.string(.outputVerifyRequiredForDelete))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                optionRow(L10n.string(.outputDeleteOriginalAfterConversion), isOn: $controller.deleteOriginalAfterConversion)
                    .tint(.red)

                Text(verbatim: L10n.string(.optionsDeleteWarning))
                    .font(.caption)
                    .foregroundStyle(controller.deleteOriginalAfterConversion ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let error = controller.manifestErrorMessage {
                Divider()
                Label {
                    Text(verbatim: L10n.string(.manifestFailed, error))
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "exclamationmark.triangle.fill")
                }
                .font(.caption)
                .foregroundStyle(.red)
            } else if let manifestURL = controller.lastManifestURL {
                Divider()
                HStack(spacing: 8) {
                    Label {
                        Text(verbatim: L10n.string(.manifestWritten, manifestURL.lastPathComponent))
                            .lineLimit(1)
                            .truncationMode(.middle)
                    } icon: {
                        Image(systemName: "doc.text")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)

                    Spacer(minLength: 8)

                    Button(L10n.string(.actionRevealInFinder)) {
                        NSWorkspace.shared.activateFileViewerSelecting([manifestURL])
                    }
                    .controlSize(.small)
                }
            }
        }
        .toggleStyle(.switch)
        .disabled(controller.isConverting)
        .padding(18)
        .frame(width: 340)
    }

    private func optionRow(_ title: String, isOn: Binding<Bool>) -> some View {
        HStack {
            Text(verbatim: title)
            Spacer(minLength: 12)
            Toggle(title, isOn: isOn)
                .labelsHidden()
        }
    }
}

/// The destination volume at a glance: space already used, then what this batch will take.
@MainActor
private struct CapacityBar: View {
    let preflight: StoragePreflight

    var body: some View {
        GeometryReader { proxy in
            HStack(spacing: 0) {
                Rectangle()
                    .fill(Color.secondary.opacity(0.55))
                    .frame(width: proxy.size.width * (preflight.usedFraction ?? 0))
                Rectangle()
                    .fill(preflight.hasEnoughSpace ? Color.accentColor : Color.red)
                    .frame(width: requiredWidth(in: proxy.size.width))
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.18))
            .clipShape(Capsule())
        }
        .accessibilityHidden(true)
    }

    private func requiredWidth(in width: CGFloat) -> CGFloat {
        guard preflight.requiredBytes > 0 else { return 0 }
        let fraction = preflight.hasEnoughSpace
            ? (preflight.requiredFraction ?? 0)
            : 1 - (preflight.usedFraction ?? 0)
        return max(width * fraction, 3)
    }
}
