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
    @Published public var verifyAfterConversion: Bool = true
    @Published public var deleteOriginalAfterConversion: Bool = false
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
        refreshStoragePreflight()
    }

    public func removeItems(atOffsets offsets: IndexSet) {
        guard !isConverting else { return }
        let removableIDs = offsets
            .compactMap { items.indices.contains($0) ? items[$0] : nil }
            .filter { $0.status == .pending }
            .map(\.id)

        items.removeAll { removableIDs.contains($0.id) }
        refreshStoragePreflight()
    }

    public func updateOutputDirectory(_ url: URL) {
        guard !isConverting else { return }
        outputDirectory = url
        lastManifestURL = nil
        manifestErrorMessage = nil
        for index in items.indices {
            items[index].updateOutputDirectory(url)
            items[index].status = .pending
            items[index].errorMessage = nil
        }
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
            guard let index = items.firstIndex(where: { $0.id == itemID }) else { continue }

            let item = items[index]
            items[index].errorMessage = nil
            progress = ConversionProgress(
                completed: completed,
                total: total,
                currentFileName: item.sourceURL.lastPathComponent,
                processedBytes: processedBytes
            )

            if FileManager.default.fileExists(atPath: item.outputURL.path) {
                do {
                    guard skipExisting else {
                        throw FileConverter.ConversionError.outputAlreadyExists(item.outputURL)
                    }

                    if verifyAfterConversion {
                        try await Task.detached(priority: .utility) {
                            try FileConverter.verifyCopiedFile(source: item.sourceURL, output: item.outputURL)
                        }.value
                    }

                    if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
                        items[currentIndex].status = .skipped
                        items[currentIndex].errorMessage = verifyAfterConversion ? L10n.string(.statusAlreadyVerified) : nil
                    }
                } catch {
                    if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
                        items[currentIndex].status = .failed
                        items[currentIndex].errorMessage = errorMessage(for: error)
                    }
                }
            } else {
                items[index].status = .converting

                do {
                    let output = try await Task.detached(priority: .utility) {
                        let convertedOutput = try FileConverter.convert(
                            source: item.sourceURL,
                            outputURL: item.outputURL,
                            outputRootDirectory: outputDirectory,
                            verify: verifyAfterConversion
                        )
                        if deleteOriginalAfterConversion {
                            try Task.checkCancellation()
                            try FileConverter.deleteOriginal(source: item.sourceURL)
                        }
                        return convertedOutput
                    }.value

                    if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
                        items[currentIndex].outputURL = output
                        items[currentIndex].status = verifyAfterConversion ? .verified : .completed
                        convertedCount += 1
                    }
                } catch FileConverter.ConversionError.outputAlreadyExists(let outputURL) {
                    if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
                        if skipExisting {
                            do {
                                if verifyAfterConversion {
                                    try await Task.detached(priority: .utility) {
                                        try FileConverter.verifyCopiedFile(source: item.sourceURL, output: outputURL)
                                    }.value
                                }
                                items[currentIndex].status = .skipped
                                items[currentIndex].errorMessage = verifyAfterConversion ? L10n.string(.statusAlreadyVerified) : nil
                            } catch {
                                items[currentIndex].status = .failed
                                items[currentIndex].errorMessage = errorMessage(for: error)
                            }
                        } else {
                            items[currentIndex].status = .failed
                            items[currentIndex].errorMessage = L10n.string(.errorOutputExists, outputURL.lastPathComponent)
                        }
                    }
                } catch is CancellationError {
                    if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
                        items[currentIndex].status = .pending
                    }
                    break
                } catch {
                    if let currentIndex = items.firstIndex(where: { $0.id == itemID }) {
                        items[currentIndex].status = .failed
                        items[currentIndex].errorMessage = errorMessage(for: error)
                    }
                }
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
