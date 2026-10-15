import Foundation
import SwiftUI

@MainActor
public final class ConversionController: ObservableObject {
    @Published public var items: [ConversionItem] = []
    @Published public var outputDirectory: URL?
    @Published public var skipExisting: Bool = true {
        didSet {
            refreshStoragePreflight()
        }
    }
    @Published public var verifyAfterConversion: Bool = true {
        didSet {
            if !verifyAfterConversion {
                deleteOriginalAfterConversion = false
            }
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
    @Published public var progress: ConversionProgress?
    @Published public var storagePreflight: StoragePreflight?
    @Published public var lastManifestURL: URL?
    @Published public var manifestErrorMessage: String?

    private var conversionTask: Task<Void, Never>?

    public init() {}

    public var canStart: Bool {
        outputDirectory != nil
            && !isConverting
            && items.contains { $0.status.isReadyForConversion }
            && storagePreflight?.hasEnoughSpace != false
    }

    public var pendingItems: [ConversionItem] {
        items.filter { $0.status == .pending }
    }

    public func addFiles(urls: [URL]) {
        let outputDir = outputDirectory ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let scanned = FileScanner.scanFiles(urls: urls)
        let existingPaths = Set(items.map { $0.sourceURL.standardizedFileURL.path })
        let newItems = scanned.map {
            ConversionItem(sourceURL: $0.url, outputDirectory: outputDir, sourceRootURL: $0.sourceRootURL)
        }
        items.append(contentsOf: newItems.filter { !existingPaths.contains($0.sourceURL.standardizedFileURL.path) })
        assignUniqueOutputURLs()
        refreshStoragePreflight()
    }

    public func clearAll() {
        guard !isConverting else { return }
        items.removeAll()
        progress = nil
        lastManifestURL = nil
        manifestErrorMessage = nil
        refreshStoragePreflight()
    }

    public func remove(item: ConversionItem) {
        guard !isConverting, item.status == .pending else { return }
        items.removeAll { $0.id == item.id }
        assignUniqueOutputURLs()
        refreshStoragePreflight()
    }

    public func removeItems(atOffsets offsets: IndexSet) {
        guard !isConverting else { return }
        let removableIDs = offsets
            .compactMap { items.indices.contains($0) ? items[$0] : nil }
            .filter { $0.status == .pending }
            .map(\.id)

        items.removeAll { removableIDs.contains($0.id) }
        assignUniqueOutputURLs()
        refreshStoragePreflight()
    }

    public func updateOutputDirectory(_ url: URL) {
        guard !isConverting else { return }
        outputDirectory = url
        lastManifestURL = nil
        manifestErrorMessage = nil
        for index in items.indices {
            items[index].status = .pending
            items[index].errorMessage = nil
        }
        assignUniqueOutputURLs()
        progress = nil
        refreshStoragePreflight()
    }

    public func startConversion() async {
        refreshStoragePreflight()
        guard canStart, let outputDir = outputDirectory else { return }
        let itemIDs = items
            .filter { $0.status.isReadyForConversion }
            .map(\.id)
        guard !itemIDs.isEmpty else { return }

        let shouldSkipExisting = skipExisting
        let shouldVerify = verifyAfterConversion
        let shouldDeleteOriginal = deleteOriginalAfterConversion
        let batchID = UUID()
        lastManifestURL = nil
        manifestErrorMessage = nil
        for index in items.indices where items[index].status.isReadyForConversion {
            items[index].status = .pending
            items[index].errorMessage = nil
        }

        isConverting = true
        progress = ConversionProgress(completed: 0, total: itemIDs.count, currentFileName: "", processedBytes: 0)

        let task = Task { [weak self] in
            guard let self else { return }
            await self.convertItems(
                itemIDs: itemIDs,
                outputDirectory: outputDir,
                skipExisting: shouldSkipExisting,
                verifyAfterConversion: shouldVerify,
                deleteOriginalAfterConversion: shouldDeleteOriginal,
                batchID: batchID
            )
        }
        conversionTask = task
        await task.value
    }

    public func cancelConversion() {
        conversionTask?.cancel()
    }

    private func convertItems(
        itemIDs: [UUID],
        outputDirectory: URL,
        skipExisting: Bool,
        verifyAfterConversion: Bool,
        deleteOriginalAfterConversion: Bool,
        batchID: UUID
    ) async {
        let total = itemIDs.count
        var completed = 0
        var processedBytes: Int64 = 0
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

            progress = ConversionProgress(
                completed: completed,
                total: total,
                currentFileName: item.sourceURL.lastPathComponent,
                processedBytes: processedBytes
            )

            do {
                if FileManager.default.fileExists(atPath: item.outputURL.path) {
                    guard skipExisting else {
                        throw FileConverter.ConversionError.outputAlreadyExists(item.outputURL)
                    }

                    try await checkExistingOutput(of: item, compareContents: verifyAfterConversion)
                    setStatus(
                        of: itemID,
                        to: .skipped,
                        errorMessage: verifyAfterConversion ? L10n.string(.statusAlreadyVerified) : nil
                    )
                } else {
                    setStatus(of: itemID, to: .converting)

                    let output = try await Self.runInBackground {
                        try FileConverter.convert(
                            source: item.sourceURL,
                            outputURL: item.outputURL,
                            outputRootDirectory: outputDirectory,
                            verify: verifyAfterConversion
                        )
                    }

                    if let index = items.firstIndex(where: { $0.id == itemID }) {
                        items[index].outputURL = output
                    }
                    setStatus(of: itemID, to: verifyAfterConversion ? .verified : .completed)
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
                setStatus(of: itemID, to: .failed, errorMessage: errorMessage(for: error))
            }

            completed += 1
            processedBytes += item.fileSize
            progress = ConversionProgress(
                completed: completed,
                total: total,
                currentFileName: item.sourceURL.lastPathComponent,
                processedBytes: processedBytes
            )
            if let finalItem = items.first(where: { $0.id == itemID }) {
                await appendManifestEntry(for: finalItem, batchID: batchID, outputDirectory: outputDirectory)
            }
            refreshStoragePreflight()
        }
    }

    private func checkExistingOutput(of item: ConversionItem, compareContents: Bool) async throws {
        do {
            try await Self.runInBackground {
                try FileConverter.verifyCopiedFile(
                    source: item.sourceURL,
                    output: item.outputURL,
                    compareContents: compareContents
                )
            }
        } catch FileConverter.ConversionError.verificationFailed, FileConverter.ConversionError.contentMismatch {
            throw FileConverter.ConversionError.existingOutputDiffers(item.outputURL)
        }
    }

    private func setStatus(of itemID: UUID, to status: ConversionStatus, errorMessage: String? = nil) {
        guard let index = items.firstIndex(where: { $0.id == itemID }) else { return }
        items[index].status = status
        items[index].errorMessage = errorMessage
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
                items[index].updateOutputDirectory(outputDir, duplicateIndex: duplicateIndex)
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

        let requiredBytes = items
            .filter { $0.status.isReadyForConversion }
            .reduce(Int64(0)) { total, item in
                if FileManager.default.fileExists(atPath: item.outputURL.path) {
                    return total
                }
                return total + item.fileSize
            }

        let availableBytes = availableCapacity(for: outputDirectory)
        storagePreflight = StoragePreflight(requiredBytes: requiredBytes, availableBytes: availableBytes)
    }

    private func availableCapacity(for url: URL) -> Int64? {
        let values = try? url.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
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

public struct ConversionProgress: Sendable {
    public let completed: Int
    public let total: Int
    public let currentFileName: String
    public let processedBytes: Int64

    public init(completed: Int, total: Int, currentFileName: String, processedBytes: Int64) {
        self.completed = completed
        self.total = total
        self.currentFileName = currentFileName
        self.processedBytes = processedBytes
    }
}
