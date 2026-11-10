import Foundation
import SwiftUI

@MainActor
@Observable
public final class ConversionController {
    public var items: [ConversionItem] = []
    public var outputDirectory: URL?
    /// A second folder, usually on another drive, that receives its own verified copy of every file.
    public private(set) var backupDirectory: URL?
    public private(set) var backupPreflight: StoragePreflight?
    public private(set) var backupSharesOutputVolume = false
    // The settings below have no default value on purpose: with Observation, assigning one again
    // in `init` would run `didSet` and write the default back to UserDefaults.
    public var skipExisting: Bool {
        didSet {
            defaults.set(skipExisting, forKey: SettingsKey.skipExisting)
            refreshStoragePreflight()
        }
    }
    public var verifyAfterConversion: Bool {
        didSet {
            defaults.set(verifyAfterConversion, forKey: SettingsKey.verifyAfterConversion)
            if !verifyAfterConversion {
                deleteOriginalAfterConversion = false
            }
        }
    }
    public var outputLayout: OutputLayout {
        didSet {
            defaults.set(outputLayout.rawValue, forKey: SettingsKey.outputLayout)
            guard outputLayout != oldValue, !isConverting else { return }
            for index in items.indices where items[index].status.isReadyForConversion {
                items[index].status = .pending
                items[index].errorMessage = nil
                items[index].hasOutputConflict = false
                items[index].sha256 = nil
            }
            assignUniqueOutputURLs()
            refreshStoragePreflight()
        }
    }
    public var deleteOriginalAfterConversion: Bool = false {
        didSet {
            if deleteOriginalAfterConversion {
                verifyAfterConversion = true
            }
        }
    }
    public var isConverting: Bool = false
    public private(set) var isScanning = false
    public var progress: ConversionProgress?
    public private(set) var lastBatchSummary: BatchSummary?
    public var storagePreflight: StoragePreflight?
    public var lastManifestURL: URL?
    public var manifestErrorMessage: String?

    @ObservationIgnored package var discardExistingOutput: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }

    private let defaults: UserDefaults
    /// Bumped when a drive is mounted or ejected. `isBackupMissing` reads the disk, which
    /// Observation can't see, so views reading it update through this instead.
    private var mountRevision = 0
    @ObservationIgnored private var conversionTask: Task<Void, Never>?
    @ObservationIgnored private var activeScanCount = 0
    @ObservationIgnored private var scanGeneration = 0
    @ObservationIgnored private var batchProgress: BatchProgress?

    /// Deleting originals is deliberately not remembered: it should be a choice made per session.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        skipExisting = defaults.object(forKey: SettingsKey.skipExisting) as? Bool ?? true
        verifyAfterConversion = defaults.object(forKey: SettingsKey.verifyAfterConversion) as? Bool ?? true
        outputLayout = defaults.string(forKey: SettingsKey.outputLayout).flatMap(OutputLayout.init(rawValue:))
            ?? .preserveStructure

        // A remembered directory on a drive that isn't mounted stays in defaults for next launch.
        if let path = defaults.string(forKey: SettingsKey.outputDirectory) {
            let url = URL(fileURLWithPath: path, isDirectory: true)
            if Self.isExistingDirectory(url) {
                outputDirectory = url
            }
        }
        // A missing backup drive, unlike the output, stays selected and blocks starting, so a
        // batch never runs without the backup that was asked for.
        if let path = defaults.string(forKey: SettingsKey.backupDirectory) {
            backupDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
        refreshStoragePreflight()
    }

    public var canStart: Bool {
        outputDirectory != nil
            && !isConverting
            && !isScanning
            && items.contains { $0.status.isReadyForConversion }
            && storagePreflight?.hasEnoughSpace != false
            && !isBackupMissing
            && backupPreflight?.hasEnoughSpace != false
    }

    public var isBackupMissing: Bool {
        _ = mountRevision
        guard let backupDirectory else { return false }
        return !Self.isExistingDirectory(backupDirectory)
    }

    /// The backup folder to write to, unless it is the output folder itself.
    private var activeBackupDirectory: URL? {
        guard let backupDirectory, let outputDirectory,
              Self.outputKey(for: backupDirectory) != Self.outputKey(for: outputDirectory)
        else { return nil }
        return backupDirectory
    }

    public func addFiles(urls: [URL]) async {
        let generation = scanGeneration
        let outputDir = outputDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())
        activeScanCount += 1
        isScanning = true
        defer {
            activeScanCount -= 1
            isScanning = activeScanCount > 0
        }

        let newItems = (try? await Self.runInBackground {
            FileScanner.scanFiles(urls: urls).map {
                ConversionItem(
                    sourceURL: $0.url,
                    outputDirectory: outputDir,
                    sourceRootURL: $0.sourceRootURL,
                    fileSize: $0.fileSize,
                    volumeName: $0.volumeName,
                    volumeURL: $0.volumeURL,
                    captureDate: $0.creationDate
                )
            }
        }) ?? []

        guard generation == scanGeneration else { return }
        let existingPaths = Set(items.map { $0.sourceURL.standardizedFileURL.path })
        items.append(contentsOf: newItems.filter { !existingPaths.contains($0.sourceURL.standardizedFileURL.path) })
        assignUniqueOutputURLs()
        refreshStoragePreflight()
    }

    public func clearAll() {
        guard !isConverting else { return }
        scanGeneration += 1
        lastBatchSummary = nil
        items.removeAll()
        progress = nil
        lastManifestURL = nil
        manifestErrorMessage = nil
        refreshStoragePreflight()
    }

    public func remove(item: ConversionItem) {
        remove(itemIDs: [item.id])
    }

    /// Only pending items can be removed; converted, skipped and failed ones stay as a record.
    public func remove(itemIDs: Set<UUID>) {
        guard !isConverting else { return }
        items.removeAll { itemIDs.contains($0.id) && $0.status == .pending }
        assignUniqueOutputURLs()
        refreshStoragePreflight()
    }

    public func updateOutputDirectory(_ url: URL) {
        guard !isConverting else { return }
        outputDirectory = url
        defaults.set(url.path, forKey: SettingsKey.outputDirectory)
        lastBatchSummary = nil
        lastManifestURL = nil
        manifestErrorMessage = nil
        for index in items.indices {
            items[index].status = .pending
            items[index].errorMessage = nil
            items[index].hasOutputConflict = false
            items[index].sha256 = nil
        }
        assignUniqueOutputURLs()
        progress = nil
        refreshStoragePreflight()
    }

    /// Choosing a backup folder queues every item again so finished ones get backed up too;
    /// outputs that are already in place are checked and kept when skipping existing files.
    public func updateBackupDirectory(_ url: URL?) {
        guard !isConverting else { return }
        backupDirectory = url

        if let url {
            defaults.set(url.path, forKey: SettingsKey.backupDirectory)
            lastBatchSummary = nil
            for index in items.indices {
                items[index].status = .pending
                items[index].errorMessage = nil
                items[index].hasOutputConflict = false
                items[index].sha256 = nil
            }
            progress = nil
        } else {
            defaults.removeObject(forKey: SettingsKey.backupDirectory)
        }
        refreshStoragePreflight()
    }

    public func startConversion() async {
        await runConversion(of: nil, overwriting: [])
    }

    /// Converts one item again over an output that conflicted with it. The old output goes to
    /// the Trash rather than being deleted, since it may be another clip's only copy.
    public func overwriteExistingOutput(of item: ConversionItem) async {
        guard items.first(where: { $0.id == item.id })?.hasOutputConflict == true else { return }
        await runConversion(of: [item.id], overwriting: [item.id])
    }

    public func cancelConversion() {
        conversionTask?.cancel()
    }

    package func cancelConversionAndWait() async {
        guard let task = conversionTask else { return }
        task.cancel()
        await task.value
    }

    private func runConversion(of requestedIDs: [UUID]?, overwriting: Set<UUID>) async {
        refreshStoragePreflight()
        guard canStart, let outputDir = outputDirectory else { return }
        let batch = items.filter {
            $0.status.isReadyForConversion && (requestedIDs?.contains($0.id) ?? true)
        }
        guard !batch.isEmpty else { return }
        let itemIDs = batch.map(\.id)

        let backupDir = activeBackupDirectory
        let shouldSkipExisting = skipExisting
        let shouldVerify = verifyAfterConversion
        let shouldDeleteOriginal = deleteOriginalAfterConversion
        let batchID = UUID()
        let startedAt = Date.now
        lastBatchSummary = nil
        lastManifestURL = nil
        manifestErrorMessage = nil
        for index in items.indices where itemIDs.contains(items[index].id) {
            items[index].status = .pending
            items[index].errorMessage = nil
            items[index].hasOutputConflict = false
            items[index].sha256 = nil
        }

        isConverting = true
        batchProgress = BatchProgress(
            total: batch.count,
            totalBytes: batch.reduce(Int64(0)) { $0 + $1.fileSize },
            copies: backupDir == nil ? 1 : 2,
            verifies: shouldVerify
        )
        publishProgress()

        let activity = ProcessInfo.processInfo.beginActivity(
            options: [.userInitiated, .idleSystemSleepDisabled],
            reason: "Converting NEV files"
        )
        let ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                self?.publishProgress()
            }
        }

        let task = Task { [weak self] in
            guard let self else { return }
            await self.convertItems(
                itemIDs: itemIDs,
                outputDirectory: outputDir,
                backupDirectory: backupDir,
                skipExisting: shouldSkipExisting,
                verifyAfterConversion: shouldVerify,
                deleteOriginalAfterConversion: shouldDeleteOriginal,
                overwriting: overwriting,
                batchID: batchID
            )
        }
        conversionTask = task
        await task.value

        ticker.cancel()
        ProcessInfo.processInfo.endActivity(activity)
        batchProgress = nil
        lastBatchSummary = Self.summary(
            of: items.filter { itemIDs.contains($0.id) },
            duration: Date.now.timeIntervalSince(startedAt),
            outputDirectory: outputDir,
            backupDirectory: backupDir
        )
    }

    public func dismissBatchSummary() {
        lastBatchSummary = nil
    }

    package static func summary(
        of batch: [ConversionItem],
        duration: TimeInterval,
        outputDirectory: URL,
        backupDirectory: URL? = nil
    ) -> BatchSummary {
        let converted = batch.filter { $0.status == .verified || $0.status == .completed }
        return BatchSummary(
            converted: converted.count,
            skipped: batch.count { $0.status == .skipped },
            failed: batch.count { $0.status == .failed },
            unfinished: batch.count { $0.status == .pending },
            convertedBytes: converted.reduce(Int64(0)) { $0 + $1.fileSize },
            duration: duration,
            outputDirectory: outputDirectory,
            backupDirectory: backupDirectory
        )
    }

    private func convertItems(
        itemIDs: [UUID],
        outputDirectory: URL,
        backupDirectory: URL?,
        skipExisting: Bool,
        verifyAfterConversion: Bool,
        deleteOriginalAfterConversion: Bool,
        overwriting: Set<UUID>,
        batchID: UUID
    ) async {
        var convertedCount = 0

        defer {
            for index in items.indices where items[index].status == .converting {
                items[index].status = .pending
            }

            let wasCancelled = Task.isCancelled
            isConverting = false
            conversionTask = nil

            if !wasCancelled {
                CompletionNotifier.notifyIfInactive(convertedCount: convertedCount)
            }
        }

        for itemID in itemIDs {
            guard !Task.isCancelled else { break }
            guard let item = items.first(where: { $0.id == itemID }) else { continue }

            var destinations = [OutputDestination(outputURL: item.outputURL, rootDirectory: outputDirectory, isBackup: false)]
            if let backupDirectory {
                destinations.append(OutputDestination(
                    outputURL: item.outputURL(in: backupDirectory),
                    rootDirectory: backupDirectory,
                    isBackup: true
                ))
            }

            setStatus(of: itemID, to: .converting)
            var outcomes: [DestinationOutcome] = []
            var wasCancelled = false

            // The backup is only written once the output succeeded, and each gets its own check.
            for destination in destinations {
                let counter = TransferCounter()
                if destination.isBackup {
                    batchProgress?.current?.advance(to: counter, isBackup: true)
                } else {
                    batchProgress?.current = CurrentTransfer(
                        name: item.sourceURL.lastPathComponent,
                        size: item.fileSize,
                        counter: counter
                    )
                }
                publishProgress()

                do {
                    let copy = try await transfer(
                        item.sourceURL,
                        to: destination,
                        skipExisting: skipExisting,
                        verify: verifyAfterConversion,
                        overwrite: overwriting.contains(itemID),
                        progress: { phase, bytes in counter.record(phase, bytes: bytes) }
                    )
                    outcomes.append(DestinationOutcome(
                        destination: destination,
                        url: copy.url,
                        status: copy.wroteCopy ? (verifyAfterConversion ? .verified : .completed) : .skipped,
                        message: !copy.wroteCopy && verifyAfterConversion ? L10n.string(.statusAlreadyVerified) : nil,
                        sha256: copy.sha256,
                        wroteCopy: copy.wroteCopy
                    ))
                } catch is CancellationError {
                    wasCancelled = true
                    break
                } catch {
                    outcomes.append(DestinationOutcome(
                        destination: destination,
                        url: destination.outputURL,
                        status: .failed,
                        message: errorMessage(for: error),
                        error: error
                    ))
                    break
                }
            }

            if let failure = outcomes.first(where: { $0.error != nil }), let error = failure.error {
                let message = failure.message ?? error.localizedDescription
                setStatus(
                    of: itemID,
                    to: .failed,
                    errorMessage: failure.destination.isBackup ? L10n.string(.errorBackup, message) : message,
                    outputConflict: Self.isOutputConflict(error)
                )
            } else if wasCancelled {
                setStatus(of: itemID, to: .pending)
            } else {
                let wroteCopy = outcomes.contains { $0.wroteCopy }
                if let output = outcomes.first, let index = items.firstIndex(where: { $0.id == itemID }) {
                    items[index].outputURL = output.url
                }
                setStatus(
                    of: itemID,
                    to: wroteCopy ? (verifyAfterConversion ? .verified : .completed) : .skipped,
                    errorMessage: !wroteCopy && verifyAfterConversion ? L10n.string(.statusAlreadyVerified) : nil
                )
                setChecksum(outcomes.lazy.compactMap(\.sha256).first, of: itemID)

                if wroteCopy {
                    convertedCount += 1

                    // Cancelling after the copies finished keeps the original rather than deleting it.
                    if deleteOriginalAfterConversion && verifyAfterConversion && !Task.isCancelled {
                        do {
                            try await Self.runInBackground {
                                try FileConverter.deleteOriginal(source: item.sourceURL)
                            }
                        } catch {
                            let message = errorMessage(for: error)
                            setStatus(of: itemID, to: .failed, errorMessage: message)
                            outcomes[0].status = .failed
                            outcomes[0].message = message
                        }
                    }
                }
            }

            batchProgress?.finishCurrent()
            publishProgress()
            for outcome in outcomes {
                await appendManifestEntry(
                    ConversionManifestEntry(
                        sourceURL: item.sourceURL,
                        outputURL: outcome.url,
                        status: outcome.status,
                        fileSize: item.fileSize,
                        message: outcome.message,
                        sha256: outcome.sha256,
                        batchID: batchID
                    ),
                    in: outcome.destination.rootDirectory,
                    isBackup: outcome.destination.isBackup
                )
            }
            refreshStoragePreflight()

            if wasCancelled {
                break
            }
        }
    }

    /// Writes one destination's copy, or keeps a copy that is already there: when skipping
    /// existing files and it matches, or when overwriting and it is identical, so a destination
    /// that was fine isn't sent to the Trash because the other one conflicted.
    private func transfer(
        _ source: URL,
        to destination: OutputDestination,
        skipExisting: Bool,
        verify: Bool,
        overwrite: Bool,
        progress: @escaping FileConverter.ProgressHandler
    ) async throws -> TransferredCopy {
        let outputURL = destination.outputURL
        var replacesExisting = false

        if FileManager.default.fileExists(atPath: outputURL.path) {
            if overwrite {
                do {
                    let checksum = try await Self.runInBackground {
                        try FileConverter.verifyCopiedFile(source: source, output: outputURL, progress: progress)
                    }
                    return TransferredCopy(url: outputURL, sha256: checksum, wroteCopy: false)
                } catch FileConverter.ConversionError.verificationFailed, FileConverter.ConversionError.contentMismatch {
                    replacesExisting = true
                }
            } else {
                guard skipExisting else {
                    throw FileConverter.ConversionError.outputAlreadyExists(outputURL)
                }
                let checksum = try await checkExistingOutput(
                    source: source,
                    output: outputURL,
                    compareContents: verify,
                    progress: progress
                )
                return TransferredCopy(url: outputURL, sha256: checksum, wroteCopy: false)
            }
        }

        let rootDirectory = destination.rootDirectory
        let discardExisting = discardExistingOutput
        let overwritesExisting = replacesExisting
        let output = try await Self.runInBackground {
            try FileConverter.convert(
                source: source,
                outputURL: outputURL,
                outputRootDirectory: rootDirectory,
                verify: verify,
                overwrite: overwritesExisting,
                discardExisting: discardExisting,
                progress: progress
            )
        }
        return TransferredCopy(url: output.url, sha256: output.sha256, wroteCopy: true)
    }

    private func publishProgress() {
        guard var batch = batchProgress else { return }

        let current = batch.current
        let snapshot = current?.counter.snapshot ?? TransferCounter.Snapshot()
        let currentSize = current?.size ?? 0
        let finishedCopies = Int64(current?.finishedCopies ?? 0)
        let copied = min(snapshot.copiedBytes, currentSize)
        let verified = min(snapshot.verifiedBytes, currentSize)

        batch.throughput.record(
            bytes: batch.finishedTransferredBytes + (current?.transferredBytes ?? 0),
            at: ProcessInfo.processInfo.systemUptime
        )
        batchProgress = batch

        // Verification reads the whole file again, so it counts as much work as the copy; a
        // backup repeats both.
        let copies = Int64(batch.copies)
        let workPerCopy: Int64 = batch.verifies ? 2 : 1
        let totalWork = batch.totalBytes * copies * workPerCopy
        let doneWork = (batch.finishedBytes * copies + finishedCopies * currentSize) * workPerCopy
            + copied + (batch.verifies ? verified : 0)
        let fraction = totalWork > 0
            ? min(Double(doneWork) / Double(totalWork), 1)
            : Double(batch.completed) / Double(max(batch.total, 1))
        let speed = batch.throughput.bytesPerSecond.flatMap { $0 > 0 ? $0 : nil }

        let phaseBytes: Int64
        switch snapshot.phase {
        case .copying:
            phaseBytes = copied
        case .verifying:
            phaseBytes = verified
        case nil:
            phaseBytes = 0
        }

        progress = ConversionProgress(
            completed: batch.completed,
            total: batch.total,
            currentFileName: current?.name ?? "",
            currentPhase: snapshot.phase,
            currentPhaseFraction: currentSize > 0 ? Double(phaseBytes) / Double(currentSize) : 0,
            processedBytes: batch.finishedBytes * copies + finishedCopies * currentSize + copied,
            totalBytes: batch.totalBytes * copies,
            fractionCompleted: fraction,
            bytesPerSecond: speed,
            estimatedSecondsRemaining: speed.map { Double(max(totalWork - doneWork, 0)) / $0 },
            isBackingUp: current?.isBackup ?? false
        )
    }

    private func checkExistingOutput(
        source: URL,
        output: URL,
        compareContents: Bool,
        progress: @escaping FileConverter.ProgressHandler
    ) async throws -> String? {
        do {
            return try await Self.runInBackground {
                try FileConverter.verifyCopiedFile(
                    source: source,
                    output: output,
                    compareContents: compareContents,
                    progress: progress
                )
            }
        } catch FileConverter.ConversionError.verificationFailed, FileConverter.ConversionError.contentMismatch {
            throw FileConverter.ConversionError.existingOutputDiffers(output)
        }
    }

    private func setStatus(
        of itemID: UUID,
        to status: ConversionStatus,
        errorMessage: String? = nil,
        outputConflict: Bool = false
    ) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].status = status
        items[index].errorMessage = errorMessage
        items[index].hasOutputConflict = outputConflict
    }

    private func setChecksum(_ checksum: String?, of itemID: UUID) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].sha256 = checksum
    }

    private static func isOutputConflict(_ error: Error) -> Bool {
        switch error {
        case FileConverter.ConversionError.outputAlreadyExists, FileConverter.ConversionError.existingOutputDiffers:
            return true
        default:
            return false
        }
    }

    /// Two sources can map to one output path, e.g. DSC_0001.NEV from two camera bodies. Later
    /// items get a numbered suffix; items already converted keep their name so it still matches
    /// the file on disk.
    private func assignUniqueOutputURLs() {
        let outputDir = outputDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())
        var claimedPaths = Set(
            items
                .filter { !$0.status.isReadyForConversion }
                .map { Self.outputKey(for: $0.outputURL) }
        )

        for index in items.indices where items[index].status.isReadyForConversion {
            var duplicateIndex = 1
            repeat {
                items[index].updateOutputDirectory(outputDir, duplicateIndex: duplicateIndex, layout: outputLayout)
                duplicateIndex += 1
            } while !claimedPaths.insert(Self.outputKey(for: items[index].outputURL)).inserted
        }
    }

    // APFS and HFS+ volumes are case-insensitive by default.
    private static func outputKey(for url: URL) -> String {
        url.standardizedFileURL.path.lowercased()
    }

    /// `Task.detached` keeps file I/O off the main actor, but it does not inherit cancellation, so
    /// forward it explicitly.
    package static func runInBackground<T: Sendable>(
        _ operation: @escaping @Sendable () throws -> T
    ) async throws -> T {
        let task = Task.detached(priority: .utility) {
            try operation()
        }
        return try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func appendManifestEntry(_ entry: ConversionManifestEntry, in directory: URL, isBackup: Bool) async {
        do {
            let manifestURL = try await Task.detached(priority: .utility) {
                try ConversionManifestWriter.append(entries: [entry], outputDirectory: directory)
            }.value
            if !isBackup {
                lastManifestURL = manifestURL
            }
        } catch {
            manifestErrorMessage = isBackup
                ? L10n.string(.errorBackup, error.localizedDescription)
                : error.localizedDescription
        }
    }

    /// Also called when a drive is mounted or unmounted, since that can make the backup appear
    /// or disappear.
    /// Connecting or ejecting a drive can bring the output or backup back, or take it away.
    package func volumesDidChange() {
        mountRevision += 1
        refreshStoragePreflight()
    }

    package func refreshStoragePreflight() {
        guard let outputDirectory else {
            storagePreflight = nil
            backupPreflight = nil
            backupSharesOutputVolume = false
            return
        }

        let output = Self.preflight(for: items, in: outputDirectory) { $0.outputURL }
        storagePreflight = output.preflight

        guard let backupDirectory, Self.isExistingDirectory(backupDirectory) else {
            backupPreflight = nil
            backupSharesOutputVolume = false
            return
        }

        let backup = Self.preflight(for: items, in: backupDirectory) { $0.outputURL(in: backupDirectory) }
        backupPreflight = activeBackupDirectory == nil ? nil : backup.preflight
        backupSharesOutputVolume = output.volume != nil && output.volume == backup.volume
    }

    private static func preflight(
        for items: [ConversionItem],
        in directory: URL,
        outputURL: (ConversionItem) -> URL
    ) -> (preflight: StoragePreflight, volume: URL?) {
        let values = try? directory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey,
            .volumeURLKey,
            .volumeSupportsFileCloningKey
        ])
        let volume = values?.volume?.standardizedFileURL
        let cloneVolume = values?.volumeSupportsFileCloning == true ? volume : nil
        let requiredBytes = items
            .filter { $0.status.isReadyForConversion && !FileManager.default.fileExists(atPath: outputURL($0).path) }
            .reduce(Int64(0)) { $0 + bytesNeeded(for: $1, cloningOnto: cloneVolume) }

        let preflight = StoragePreflight(
            requiredBytes: requiredBytes,
            availableBytes: effectiveAvailableCapacity(
                importantUsage: values?.volumeAvailableCapacityForImportantUsage,
                available: values?.volumeAvailableCapacity.map(Int64.init)
            ),
            totalBytes: values?.volumeTotalCapacity.map(Int64.init)
        )
        return (preflight, volume)
    }

    nonisolated private static func isExistingDirectory(_ url: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// A file on the same cloning-capable volume as the output becomes an APFS clone that shares
    /// its blocks, so it needs no new space.
    nonisolated package static func bytesNeeded(for item: ConversionItem, cloningOnto volumeURL: URL?) -> Int64 {
        guard let volumeURL, item.volumeURL == volumeURL.standardizedFileURL else { return item.fileSize }
        return 0
    }

    /// The "important usage" figure includes purgeable space but reads 0 on some non-boot volumes
    /// such as disk images, which would block every conversion to them.
    nonisolated package static func effectiveAvailableCapacity(importantUsage: Int64?, available: Int64?) -> Int64? {
        if let importantUsage, importantUsage > 0 {
            return importantUsage
        }
        return available ?? importantUsage
    }

    private func errorMessage(for error: Error) -> String {
        switch error {
        case FileConverter.ConversionError.sourceNotFound(let url):
            return L10n.string(.errorSourceNotFound, url.lastPathComponent)
        case FileConverter.ConversionError.outputDirectoryNotWritable(let url):
            return L10n.string(.errorOutputNotWritable, url.path)
        case FileConverter.ConversionError.outputAlreadyExists(let url):
            return L10n.string(.errorOutputExists, url.lastPathComponent)
        case FileConverter.ConversionError.existingOutputDiffers(let url):
            return L10n.string(.errorOutputConflict, url.lastPathComponent)
        case FileConverter.ConversionError.contentMismatch(let output):
            return L10n.string(.errorContentMismatch, output.lastPathComponent)
        case FileConverter.ConversionError.verificationFailed(_, let output, let expectedBytes, let actualBytes):
            return L10n.string(
                .errorVerificationFailed,
                output.lastPathComponent,
                byteCountFormatter.string(fromByteCount: expectedBytes),
                byteCountFormatter.string(fromByteCount: actualBytes)
            )
        case FileConverter.ConversionError.deleteOriginalFailed(let url, let underlying):
            return L10n.string(.errorDeleteOriginalFailed, url.lastPathComponent, underlying.localizedDescription)
        case FileConverter.ConversionError.discardExistingFailed(let url, let underlying):
            return L10n.string(.errorDiscardExistingFailed, url.lastPathComponent, underlying.localizedDescription)
        case FileConverter.ConversionError.copyFailed(let underlying):
            return L10n.string(.errorCopyFailed, underlying.localizedDescription)
        default:
            return error.localizedDescription
        }
    }

    private var byteCountFormatter: ByteCountFormatter {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        return formatter
    }
}

private enum SettingsKey {
    static let outputDirectory = "outputDirectoryPath"
    static let skipExisting = "skipExisting"
    static let verifyAfterConversion = "verifyAfterConversion"
    static let outputLayout = "outputLayout"
    static let backupDirectory = "backupDirectoryPath"
}

private struct OutputDestination: Sendable {
    let outputURL: URL
    let rootDirectory: URL
    let isBackup: Bool
}

private struct TransferredCopy: Sendable {
    let url: URL
    let sha256: String?
    /// False when a matching copy was already there and was kept.
    let wroteCopy: Bool
}

/// What happened at one destination, recorded in that destination's manifest.
private struct DestinationOutcome {
    let destination: OutputDestination
    var url: URL
    var status: ConversionStatus
    var message: String?
    var sha256: String?
    var wroteCopy = false
    var error: Error?
}

private struct CurrentTransfer {
    let name: String
    let size: Int64
    var counter: TransferCounter
    var isBackup = false
    /// Destinations this file has already been written to, and the bytes that took.
    var finishedCopies = 0
    var finishedTransferredBytes: Int64 = 0

    init(name: String, size: Int64, counter: TransferCounter) {
        self.name = name
        self.size = size
        self.counter = counter
    }

    var transferredBytes: Int64 {
        let snapshot = counter.snapshot
        return finishedTransferredBytes + snapshot.copiedBytes + snapshot.verifiedBytes
    }

    mutating func advance(to counter: TransferCounter, isBackup: Bool) {
        finishedTransferredBytes = transferredBytes
        finishedCopies += 1
        self.counter = counter
        self.isBackup = isBackup
    }
}

private struct BatchProgress {
    let total: Int
    let totalBytes: Int64
    let copies: Int
    let verifies: Bool
    var completed = 0
    var finishedBytes: Int64 = 0
    var finishedTransferredBytes: Int64 = 0
    var throughput = ThroughputEstimator()
    var current: CurrentTransfer?

    mutating func finishCurrent() {
        guard let current else { return }
        completed += 1
        finishedBytes += current.size
        finishedTransferredBytes += current.transferredBytes
        self.current = nil
    }
}
