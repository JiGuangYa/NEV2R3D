import SwiftUI

@MainActor
package struct ConversionView: View {
    private let controller: ConversionController
    private let cardMonitor: CardMonitor
    private let updater: UpdateController
    @State private var showsFailedOnly = false
    @State private var isConfirmingDeleteOriginal = false
    @State private var overwriteCandidate: ConversionItem?

    package init(controller: ConversionController, cardMonitor: CardMonitor, updater: UpdateController) {
        self.controller = controller
        self.cardMonitor = cardMonitor
        self.updater = updater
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
        .safeAreaInset(edge: .top, spacing: 0) {
            cardBanners
                .animation(.smooth(duration: 0.3), value: cardMonitor.cards)
                .animation(.smooth(duration: 0.3), value: controller.lastBatchSummary)
                .animation(.smooth(duration: 0.3), value: visibleUpdate)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            ConversionBar(controller: controller, cardMonitor: cardMonitor) {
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
                    ? controller.items.count { $0.status.isReadyForConversion }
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

    @ViewBuilder
    private var cardBanners: some View {
        if !cardMonitor.cards.isEmpty || cardMonitor.errorMessage != nil || controller.lastBatchSummary != nil
            || visibleUpdate != nil {
            VStack(spacing: 8) {
                if let update = visibleUpdate {
                    UpdateBanner(
                        update: update,
                        currentVersion: updater.currentVersion,
                        needsPassword: updater.needsPassword,
                        canRestart: !controller.isConverting
                    ) {
                        updater.restartToUpdate()
                    } dismiss: {
                        updater.isBannerDismissed = true
                    }
                }

                if let summary = controller.lastBatchSummary, !controller.isConverting {
                    BatchSummaryBanner(summary: summary) {
                        NSWorkspace.shared.activateFileViewerSelecting([summary.outputDirectory])
                    } dismiss: {
                        controller.dismissBatchSummary()
                    }
                }

                ForEach(cardMonitor.cards) { card in
                    CardBanner(
                        card: card,
                        isImported: cardMonitor.importedCardIDs.contains(card.id),
                        isEjecting: cardMonitor.ejectingCardID == card.id,
                        canEject: !controller.isConverting && !controller.isScanning
                    ) {
                        cardMonitor.markImported(card)
                        Task {
                            await controller.addFiles(urls: [card.volumeURL])
                        }
                    } eject: {
                        Task {
                            await cardMonitor.eject(card)
                        }
                    } dismiss: {
                        cardMonitor.dismiss(card)
                    }
                }

                if let error = cardMonitor.errorMessage {
                    Button(action: clearCardError) {
                        Label {
                            Text(verbatim: error)
                                .lineLimit(2)
                        } icon: {
                            Image(systemName: "exclamationmark.triangle.fill")
                        }
                        .font(.caption)
                        .foregroundStyle(.red)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .glassEffect(.regular, in: .capsule)
                    }
                    .buttonStyle(.plain)
                    .help(L10n.string(.cardDismiss))
                    .accessibilityHint(L10n.string(.cardDismiss))
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
            .padding(.bottom, 4)
            .transition(.move(edge: .top).combined(with: .opacity))
        }
    }

    private var visibleUpdate: StagedUpdate? {
        updater.isBannerDismissed ? nil : updater.readyUpdate
    }

    private var failedCount: Int {
        controller.items.count { $0.status == .failed }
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

    private func clearCardError() {
        cardMonitor.errorMessage = nil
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
    let controller: ConversionController
    let cardMonitor: CardMonitor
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

                    if controller.backupDirectory != nil {
                        backupButton
                            .glassEffectID("backup", in: glassNamespace)
                    }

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

                    if let preflight = controller.storagePreflight {
                        Text(verbatim: Self.storageText(for: preflight))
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

    private var backupButton: some View {
        Button {
            BackupFolderPicker.choose(for: controller)
        } label: {
            HStack(spacing: 8) {
                backupIcon
                    .frame(width: 24, height: 24)

                VStack(alignment: .leading, spacing: 3) {
                    Text(verbatim: L10n.string(.backupLabel, backupTitle))
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(verbatim: backupStatusText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(backupStatusColor)
                        .lineLimit(1)

                    if let preflight = controller.backupPreflight, preflight.usedFraction != nil {
                        CapacityBar(preflight: preflight)
                            .frame(width: 120, height: 4)
                    }
                }
            }
            .padding(.horizontal, 4)
            .padding(.vertical, 2)
            .frame(maxWidth: 250, alignment: .leading)
        }
        .buttonStyle(.glass)
        .controlSize(.large)
        .help(controller.backupDirectory?.path(percentEncoded: false) ?? "")
        .accessibilityLabel(Text(verbatim: "\(L10n.string(.backupLabel, backupTitle)) \(backupStatusText)"))
    }

    @ViewBuilder
    private var backupIcon: some View {
        if controller.isBackupMissing {
            Image(systemName: "externaldrive.badge.exclamationmark")
                .font(.title3)
                .foregroundStyle(.red)
        } else if let path = controller.backupDirectory?.path(percentEncoded: false) {
            Image(nsImage: NSWorkspace.shared.icon(forFile: path))
                .resizable()
                .aspectRatio(contentMode: .fit)
        }
    }

    private var backupTitle: String {
        controller.backupDirectory.map { FileManager.default.displayName(atPath: $0.path(percentEncoded: false)) } ?? ""
    }

    private var backupStatusText: String {
        if controller.isBackupMissing {
            return L10n.string(.backupMissing)
        }
        guard let preflight = controller.backupPreflight else {
            return controller.backupSharesOutputVolume ? L10n.string(.backupSameVolumeShort) : ""
        }
        let text = Self.storageText(for: preflight)
        return controller.backupSharesOutputVolume ? "\(text) · \(L10n.string(.backupSameVolumeShort))" : text
    }

    private var backupStatusColor: Color {
        if controller.isBackupMissing || controller.backupPreflight?.hasEnoughSpace == false {
            return .red
        }
        return controller.backupSharesOutputVolume ? .orange : .secondary
    }

    private var optionsButton: some View {
        Button {
            isShowingOptions.toggle()
        } label: {
            Label(L10n.string(.optionsTitle), systemImage: "slider.horizontal.3")
                .labelStyle(.iconOnly)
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
        .popover(isPresented: $isShowingOptions, arrowEdge: .top) {
            ConversionOptionsPanel(controller: controller, cardMonitor: cardMonitor)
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

    private static func storageText(for preflight: StoragePreflight) -> String {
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
            let key: LocalizationKey = progress.isBackingUp ? .progressBackingUp : .progressCopying
            return "\(progress.currentFileName) · \(L10n.string(key, percent))"
        case .verifying:
            let key: LocalizationKey = progress.isBackingUp ? .progressVerifyingBackup : .progressVerifying
            return "\(progress.currentFileName) · \(L10n.string(key, percent))"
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
    @Bindable var controller: ConversionController
    @Bindable var cardMonitor: CardMonitor

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: L10n.string(.optionsTitle))
                .font(.headline)

            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(verbatim: L10n.string(.outputLayoutTitle))
                    Spacer(minLength: 12)
                    Picker(L10n.string(.outputLayoutTitle), selection: $controller.outputLayout) {
                        ForEach(OutputLayout.allCases, id: \.self) { layout in
                            Text(verbatim: Self.title(for: layout))
                                .tag(layout)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                    .fixedSize()
                }

                if let example = layoutExample {
                    Text(verbatim: example)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }

            Divider()

            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Text(verbatim: L10n.string(.backupTitle))
                    Spacer(minLength: 12)
                    if let backupDirectory = controller.backupDirectory {
                        Button {
                            BackupFolderPicker.choose(for: controller)
                        } label: {
                            Text(verbatim: FileManager.default.displayName(atPath: backupDirectory.path(percentEncoded: false)))
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        .controlSize(.small)
                        .help(backupDirectory.path(percentEncoded: false))

                        Button(action: removeBackup) {
                            Label(L10n.string(.backupRemove), systemImage: "xmark.circle.fill")
                                .labelStyle(.iconOnly)
                                .foregroundStyle(.secondary)
                        }
                        .buttonStyle(.borderless)
                        .help(L10n.string(.backupRemove))
                    } else {
                        Button(L10n.string(.backupChoose)) {
                            BackupFolderPicker.choose(for: controller)
                        }
                        .controlSize(.small)
                    }
                }

                Text(verbatim: backupCaption)
                    .font(.caption)
                    .foregroundStyle(backupCaptionColor)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Divider()

            VStack(alignment: .leading, spacing: 10) {
                optionRow(L10n.string(.cardPrompt), isOn: $cardMonitor.isEnabled)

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

    private func removeBackup() {
        controller.updateBackupDirectory(nil)
    }

    private var backupCaption: String {
        if controller.isBackupMissing {
            return L10n.string(.backupMissing)
        }
        return L10n.string(controller.backupSharesOutputVolume ? .backupSameVolume : .backupHint)
    }

    private var backupCaptionColor: Color {
        if controller.isBackupMissing {
            return .red
        }
        return controller.backupSharesOutputVolume ? .orange : .secondary
    }

    /// Where the first file will go under the chosen layout, relative to the output folder.
    private var layoutExample: String? {
        guard let outputDirectory = controller.outputDirectory, let item = controller.items.first else { return nil }
        // Raw paths: both are built from the same directory, and standardizing would only strip
        // "/private" from the part that already exists.
        let root = outputDirectory.path(percentEncoded: false)
        let path = item.outputURL.path(percentEncoded: false)
        guard path.hasPrefix(root) else { return nil }
        let relativePath = path.dropFirst(root.count).drop { $0 == "/" }
        return "\(outputDirectory.lastPathComponent)/\(relativePath)"
    }

    private static func title(for layout: OutputLayout) -> String {
        switch layout {
        case .preserveStructure: return L10n.string(.layoutPreserveStructure)
        case .flat: return L10n.string(.layoutFlat)
        case .byCard: return L10n.string(.layoutByCard)
        case .byDate: return L10n.string(.layoutByDate)
        }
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
            .clipShape(.capsule)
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

/// Offers a newly inserted card's clips, and ejects the card once they are converted.
@MainActor
private struct CardBanner: View {
    let card: DetectedCard
    let isImported: Bool
    let isEjecting: Bool
    let canEject: Bool
    let add: () -> Void
    let eject: () -> Void
    let dismiss: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "sdcard.fill")
                        .font(.title3)
                        .foregroundStyle(.secondary)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: L10n.string(.cardDetected, card.name))
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Text(verbatim: L10n.string(
                            .cardSummary,
                            card.clipCount,
                            FileListView.sizeFormatter.string(fromByteCount: card.totalBytes)
                        ))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 0)

                if isImported {
                    Label(L10n.string(.cardAdded), systemImage: "checkmark")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 6)
                } else {
                    Button(action: add) {
                        Label(L10n.string(.mediaAddSelected), systemImage: "plus")
                    }
                    .buttonStyle(.glassProminent)
                }

                Button(action: eject) {
                    if isEjecting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label(L10n.string(.cardEject), systemImage: "eject")
                    }
                }
                .buttonStyle(.glass)
                .disabled(!canEject || isEjecting)

                Button(L10n.string(.cardDismiss), systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .help(L10n.string(.cardDismiss))
            }
            .controlSize(.large)
        }
    }
}

/// What the last batch did, with a way to the results.
@MainActor
private struct BatchSummaryBanner: View {
    let summary: BatchSummary
    let reveal: () -> Void
    let dismiss: () -> Void

    var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: symbolName)
                        .font(.title3)
                        .foregroundStyle(tint)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: L10n.string(summary.unfinished > 0 ? .summaryCancelled : .summaryFinished))
                            .font(.callout.weight(.semibold))
                        Text(verbatim: detail)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)

                Spacer(minLength: 0)

                Button(action: reveal) {
                    Label(L10n.string(.actionRevealInFinder), systemImage: "folder")
                }
                .buttonStyle(.glass)

                Button(L10n.string(.cardDismiss), systemImage: "xmark", action: dismiss)
                    .labelStyle(.iconOnly)
                    .buttonStyle(.glass)
                    .buttonBorderShape(.circle)
                    .help(L10n.string(.cardDismiss))
            }
            .controlSize(.large)
        }
    }

    private var symbolName: String {
        if summary.unfinished > 0 { return "stop.circle.fill" }
        return summary.failed > 0 ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"
    }

    private var tint: Color {
        if summary.unfinished > 0 { return .secondary }
        return summary.failed > 0 ? .orange : .green
    }

    private var detail: String {
        var parts = [L10n.string(.summaryConverted, summary.converted)]
        if summary.skipped > 0 {
            parts.append(L10n.string(.summarySkipped, summary.skipped))
        }
        if summary.failed > 0 {
            parts.append(L10n.string(.summaryFailed, summary.failed))
        }
        parts.append(FileListView.sizeFormatter.string(fromByteCount: summary.convertedBytes))
        if let backupDirectory = summary.backupDirectory {
            parts.append(L10n.string(
                .backupLabel,
                FileManager.default.displayName(atPath: backupDirectory.path(percentEncoded: false))
            ))
        }
        if let duration = Self.durationFormatter.string(from: max(summary.duration, 1)) {
            parts.append(L10n.string(.summaryDuration, duration))
        }
        return parts.joined(separator: " · ")
    }

    private static let durationFormatter: DateComponentsFormatter = {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = [.hour, .minute, .second]
        formatter.unitsStyle = .abbreviated
        formatter.maximumUnitCount = 2
        return formatter
    }()
}

@MainActor
private enum BackupFolderPicker {
    static func choose(for controller: ConversionController) {
        if let url = FilePanels.chooseOutputDirectory() {
            controller.updateBackupDirectory(url)
        }
    }
}
