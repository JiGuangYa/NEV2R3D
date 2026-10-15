import Foundation
import SwiftUI

@MainActor
public final class ConversionController: ObservableObject {
    @Published public var items: [ConversionItem] = []
    @Published public var outputDirectory: URL?
    @Published public var skipExisting: Bool = true {
        didSet {
            defaults.set(skipExisting, forKey: SettingsKey.skipExisting)
            refreshStoragePreflight()
        }
    }
    @Published public var verifyAfterConversion: Bool = true {
        didSet {
            defaults.set(verifyAfterConversion, forKey: SettingsKey.verifyAfterConversion)
            if !verifyAfterConversion {
                deleteOriginalAfterConversion = false
            }
        }
    }
    @Published public var outputLayout: OutputLayout = .preserveStructure {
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
    @Published public var deleteOriginalAfterConversion: Bool = false {
        didSet {
            if deleteOriginalAfterConversion {
                verifyAfterConversion = true
            }
        }
    }
    @Published public var isConverting: Bool = false
    @Published public private(set) var isScanning = false
    @Published public var progress: ConversionProgress?
    @Published public private(set) var lastBatchSummary: BatchSummary?
    @Published public var storagePreflight: StoragePreflight?
    @Published public var lastManifestURL: URL?
    @Published public var manifestErrorMessage: String?

    package var discardExistingOutput: @Sendable (URL) throws -> Void = {
        try FileManager.default.trashItem(at: $0, resultingItemURL: nil)
    }

    private let defaults: UserDefaults
    private var conversionTask: Task<Void, Never>?
    private var activeScanCount = 0
    private var scanGeneration = 0
    private var batchProgress: BatchProgress?

    /// Deleting originals is deliberately not remembered: it should be a choice made per session.
    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        skipExisting = defaults.object(forKey: SettingsKey.skipExisting) as? Bool ?? true
        verifyAfterConversion = defaults.object(forKey: SettingsKey.verifyAfterConversion) as? Bool ?? true
        outputLayout = defaults.string(forKey: SettingsKey.outputLayout).flatMap(OutputLayout.init(rawValue:))
            ?? .preserveStructure

        // A remembered directory on a drive that isn't mounted stays in defaults for next launch.
        var isDirectory: ObjCBool = false
        if let path = defaults.string(forKey: SettingsKey.outputDirectory),
           FileManager.default.fileExists(atPath: path, isDirectory: &isDirectory),
           isDirectory.boolValue {
            outputDirectory = URL(fileURLWithPath: path, isDirectory: true)
        }
        refreshStoragePreflight()
    }

    public var canStart: Bool {
        outputDirectory != nil
            && !isConverting
            && !isScanning
            && items.contains { $0.status.isReadyForConversion }
            && storagePreflight?.hasEnoughSpace != false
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

        let shouldSkipExisting = skipExisting
        let shouldVerify = verifyAfterConversion
        let shouldDeleteOriginal = deleteOriginalAfterConversion
        let batchID = UUID()
        let startedAt = Date()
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
            duration: Date().timeIntervalSince(startedAt),
            outputDirectory: outputDir
        )
    }

    public func dismissBatchSummary() {
        lastBatchSummary = nil
    }

    package static func summary(of batch: [ConversionItem], duration: TimeInterval, outputDirectory: URL) -> BatchSummary {
        let converted = batch.filter { $0.status == .verified || $0.status == .completed }
        return BatchSummary(
            converted: converted.count,
            skipped: batch.filter { $0.status == .skipped }.count,
            failed: batch.filter { $0.status == .failed }.count,
            unfinished: batch.filter { $0.status == .pending }.count,
            convertedBytes: converted.reduce(Int64(0)) { $0 + $1.fileSize },
            duration: duration,
            outputDirectory: outputDirectory
        )
    }

    private func convertItems(
        itemIDs: [UUID],
        outputDirectory: URL,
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

            let counter = TransferCounter()
            let reportProgress: FileConverter.ProgressHandler = { phase, bytes in
                counter.record(phase, bytes: bytes)
            }
            batchProgress?.current = CurrentTransfer(
                name: item.sourceURL.lastPathComponent,
                size: item.fileSize,
                counter: counter
            )
            publishProgress()

            do {
                let overwrite = overwriting.contains(itemID)
                if !overwrite && FileManager.default.fileExists(atPath: item.outputURL.path) {
                    guard skipExisting else {
                        throw FileConverter.ConversionError.outputAlreadyExists(item.outputURL)
                    }

                    let checksum = try await checkExistingOutput(
                        of: item,
                        compareContents: verifyAfterConversion,
                        progress: reportProgress
                    )
                    setStatus(
                        of: itemID,
                        to: .skipped,
                        errorMessage: verifyAfterConversion ? L10n.string(.statusAlreadyVerified) : nil
                    )
                    setChecksum(checksum, of: itemID)
                } else {
                    setStatus(of: itemID, to: .converting)

                    let discardExisting = discardExistingOutput
                    let output = try await Self.runInBackground {
                        try FileConverter.convert(
                            source: item.sourceURL,
                            outputURL: item.outputURL,
                            outputRootDirectory: outputDirectory,
                            verify: verifyAfterConversion,
                            overwrite: overwrite,
                            discardExisting: discardExisting,
                            progress: reportProgress
                        )
                    }

                    if let index = items.firstIndex(where: { $0.id == itemID }) {
                        items[index].outputURL = output.url
                    }
                    setStatus(of: itemID, to: verifyAfterConversion ? .verified : .completed)
                    setChecksum(output.sha256, of: itemID)
                    convertedCount += 1

                    // Cancelling after the copy finished keeps the original rather than deleting it.
                    if deleteOriginalAfterConversion && verifyAfterConversion && !Task.isCancelled {
                        try await Self.runInBackground {
                            try FileConverter.deleteOriginal(source: item.sourceURL)
                        }
                    }
                }
            } catch is CancellationError {
                if items.first(where: { $0.id == itemID })?.status == .converting {
                    setStatus(of: itemID, to: .pending)
                }
                break
            } catch {
                setStatus(
                    of: itemID,
                    to: .failed,
                    errorMessage: errorMessage(for: error),
                    outputConflict: Self.isOutputConflict(error)
                )
            }

            batchProgress?.finishCurrent()
            publishProgress()
            if let finalItem = items.first(where: { $0.id == itemID }) {
                await appendManifestEntry(for: finalItem, batchID: batchID, outputDirectory: outputDirectory)
            }
            refreshStoragePreflight()
        }
    }

    private func publishProgress() {
        guard var batch = batchProgress else { return }

        let snapshot = batch.current?.counter.snapshot ?? TransferCounter.Snapshot()
        let currentSize = batch.current?.size ?? 0
        let copied = min(snapshot.copiedBytes, currentSize)
        let verified = min(snapshot.verifiedBytes, currentSize)

        batch.throughput.record(
            bytes: batch.finishedTransferredBytes + snapshot.copiedBytes + snapshot.verifiedBytes,
            at: ProcessInfo.processInfo.systemUptime
        )
        batchProgress = batch

        // Verification reads the whole file again, so it counts as much work as the copy.
        let workPerByte: Int64 = batch.verifies ? 2 : 1
        let totalWork = batch.totalBytes * workPerByte
        let doneWork = batch.finishedBytes * workPerByte + copied + (batch.verifies ? verified : 0)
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
            currentFileName: batch.current?.name ?? "",
            currentPhase: snapshot.phase,
            currentPhaseFraction: currentSize > 0 ? Double(phaseBytes) / Double(currentSize) : 0,
            processedBytes: batch.finishedBytes + copied,
            totalBytes: batch.totalBytes,
            fractionCompleted: fraction,
            bytesPerSecond: speed,
            estimatedSecondsRemaining: speed.map { Double(max(totalWork - doneWork, 0)) / $0 }
        )
    }

    private func checkExistingOutput(
        of item: ConversionItem,
        compareContents: Bool,
        progress: @escaping FileConverter.ProgressHandler
    ) async throws -> String? {
        do {
            return try await Self.runInBackground {
                try FileConverter.verifyCopiedFile(
                    source: item.sourceURL,
                    output: item.outputURL,
                    compareContents: compareContents,
                    progress: progress
                )
            }
        } catch FileConverter.ConversionError.verificationFailed, FileConverter.ConversionError.contentMismatch {
            throw FileConverter.ConversionError.existingOutputDiffers(item.outputURL)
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

    private func appendManifestEntry(for item: ConversionItem, batchID: UUID, outputDirectory: URL) async {
        let entry = ConversionManifestEntry(item: item, batchID: batchID)

        do {
            let manifestURL = try await Task.detached(priority: .utility) {
                try ConversionManifestWriter.append(entries: [entry], outputDirectory: outputDirectory)
            }.value
            lastManifestURL = manifestURL
        } catch {
            manifestErrorMessage = error.localizedDescription
        }
    }

    private func refreshStoragePreflight() {
        guard let outputDirectory else {
            storagePreflight = nil
            return
        }

        let values = try? outputDirectory.resourceValues(forKeys: [
            .volumeAvailableCapacityForImportantUsageKey,
            .volumeAvailableCapacityKey,
            .volumeTotalCapacityKey,
            .volumeURLKey,
            .volumeSupportsFileCloningKey
        ])
        let cloneVolume = values?.volumeSupportsFileCloning == true ? values?.volume : nil
        let requiredBytes = items
            .filter { $0.status.isReadyForConversion && !FileManager.default.fileExists(atPath: $0.outputURL.path) }
            .reduce(Int64(0)) { $0 + Self.bytesNeeded(for: $1, cloningOnto: cloneVolume) }

        storagePreflight = StoragePreflight(
            requiredBytes: requiredBytes,
            availableBytes: Self.effectiveAvailableCapacity(
                importantUsage: values?.volumeAvailableCapacityForImportantUsage,
                available: values?.volumeAvailableCapacity.map(Int64.init)
            ),
            totalBytes: values?.volumeTotalCapacity.map(Int64.init)
        )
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
}

private struct CurrentTransfer {
    let name: String
    let size: Int64
    let counter: TransferCounter
}

private struct BatchProgress {
    let total: Int
    let totalBytes: Int64
    let verifies: Bool
    var completed = 0
    var finishedBytes: Int64 = 0
    var finishedTransferredBytes: Int64 = 0
    var throughput = ThroughputEstimator()
    var current: CurrentTransfer?

    mutating func finishCurrent() {
        guard let current else { return }
        let snapshot = current.counter.snapshot
        completed += 1
        finishedBytes += current.size
        finishedTransferredBytes += snapshot.copiedBytes + snapshot.verifiedBytes
        self.current = nil
    }
}
