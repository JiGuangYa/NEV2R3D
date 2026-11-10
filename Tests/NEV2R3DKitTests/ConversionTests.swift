import CryptoKit
import os
import XCTest
@testable import NEV2R3DKit

final class ConversionTests: XCTestCase {
    // One fixed suite, cleared around every test: a fresh name per test leaves a plist behind
    // in ~/Library/Preferences each time, because removing the domain doesn't delete its file.
    private static let defaultsSuiteName = "NEV2R3DTests"
    private var root: URL!
    private var defaults: UserDefaults!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        defaults = UserDefaults(suiteName: Self.defaultsSuiteName)
        defaults.removePersistentDomain(forName: Self.defaultsSuiteName)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
        defaults.removePersistentDomain(forName: Self.defaultsSuiteName)
    }

    // MARK: - FileScanner

    func testScannerAcceptsOnlyNEVCaseInsensitively() throws {
        let folder = root.appendingPathComponent("DCIM/100NIKON")
        try write(Data([1]), to: folder.appendingPathComponent("DSC_0001.NEV"))
        try write(Data([2]), to: folder.appendingPathComponent("DSC_0002.nev"))
        try write(Data([3]), to: folder.appendingPathComponent("DSC_0003.Nev"))
        try write(Data([4]), to: folder.appendingPathComponent("DSC_0004.NEF"))
        try write(Data([5]), to: folder.appendingPathComponent("DSC_0005.nef"))
        try write(Data([6]), to: folder.appendingPathComponent("DSC_0006.MOV"))
        try write(Data([7]), to: folder.appendingPathComponent(".DSC_0007.NEV"))
        let loosePhoto = root.appendingPathComponent("DSC_0008.NEF")
        try write(Data([8]), to: loosePhoto)

        let scanned = FileScanner.scanFiles(urls: [root.appendingPathComponent("DCIM"), loosePhoto])

        XCTAssertEqual(scanned.map(\.url.lastPathComponent), ["DSC_0001.NEV", "DSC_0002.nev", "DSC_0003.Nev"])
        XCTAssertEqual(scanned.first?.sourceRootURL?.path, root.standardizedFileURL.path)
    }

    // MARK: - Output naming

    @MainActor
    func testDuplicateSourceNamesGetNumberedOutputNames() async throws {
        let sources = [
            root.appendingPathComponent("A/DSC_0001.NEV"),
            root.appendingPathComponent("B/DSC_0001.NEV"),
            root.appendingPathComponent("C/dsc_0001.nev")
        ]
        for source in sources {
            try write(randomData(count: 16), to: source)
        }
        let controller = try makeController()

        await controller.addFiles(urls: sources)

        XCTAssertEqual(
            controller.items.map(\.outputURL.lastPathComponent),
            ["DSC_0001.R3D", "DSC_0001-2.R3D", "dsc_0001-3.R3D"]
        )
        XCTAssertEqual(controller.items.map(\.isRenamed), [false, true, true])
    }

    @MainActor
    func testSameNamedFoldersFromTwoCardsDoNotCollide() async throws {
        try write(randomData(count: 16), to: root.appendingPathComponent("CardA/DCIM/100NIKON/DSC_0001.NEV"))
        try write(randomData(count: 16), to: root.appendingPathComponent("CardB/DCIM/100NIKON/DSC_0001.NEV"))
        let controller = try makeController()

        await controller.addFiles(urls: [
            root.appendingPathComponent("CardA/DCIM"),
            root.appendingPathComponent("CardB/DCIM")
        ])

        let outputPaths = controller.items.map { relativeOutputPath($0.outputURL) }
        XCTAssertEqual(outputPaths, ["DCIM/100NIKON/DSC_0001.R3D", "DCIM/100NIKON/DSC_0001-2.R3D"])
    }

    func testFolderLabelsTellSameNamedFilesApart() {
        let outputDirectory = outputDirectory
        let items = [
            "Volumes/CardA/DCIM/100NIKON/DSC_0001.NEV",
            "Volumes/CardB/DCIM/100NIKON/DSC_0001.NEV",
            "Volumes/CardA/DCIM/100NIKON/DSC_0002.NEV",
            "Shoot/A/clip.NEV",
            "Shoot/B/CLIP.nev"
        ].map {
            ConversionItem(sourceURL: URL(fileURLWithPath: "/\($0)"), outputDirectory: outputDirectory)
        }

        let labels = ConversionItem.sourceFolderLabels(for: items)

        XCTAssertEqual(
            items.map { labels[$0.id] },
            ["CardA/DCIM/100NIKON", "CardB/DCIM/100NIKON", "100NIKON", "A", "B"]
        )
    }

    @MainActor
    func testConvertingDuplicatesKeepsEveryClipAndStableNames() async throws {
        let first = root.appendingPathComponent("A/DSC_0001.NEV")
        let second = root.appendingPathComponent("B/DSC_0001.NEV")
        let firstData = randomData(count: 64 * 1024)
        let secondData = randomData(count: 32 * 1024)
        try write(firstData, to: first)
        try write(secondData, to: second)
        let controller = try makeController()
        await controller.addFiles(urls: [first, second])

        await controller.startConversion()

        XCTAssertEqual(controller.items.map(\.status), [.verified, .verified])
        XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("DSC_0001.R3D")), firstData)
        XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("DSC_0001-2.R3D")), secondData)

        let third = root.appendingPathComponent("C/DSC_0001.NEV")
        try write(randomData(count: 16), to: third)
        await controller.addFiles(urls: [third])

        XCTAssertEqual(
            controller.items.map(\.outputURL.lastPathComponent),
            ["DSC_0001.R3D", "DSC_0001-2.R3D", "DSC_0001-3.R3D"]
        )
    }

    // MARK: - Skipping existing outputs

    @MainActor
    func testSkipExistingRejectsADifferentFileWithTheSameName() async throws {
        let source = root.appendingPathComponent("A/DSC_0001.NEV")
        let sourceData = randomData(count: 4096)
        try write(sourceData, to: source)
        let existingOutput = outputDirectory.appendingPathComponent("DSC_0001.R3D")
        let unrelatedData = randomData(count: 1000)
        try write(unrelatedData, to: existingOutput)

        let controller = try makeController()
        controller.verifyAfterConversion = false
        await controller.addFiles(urls: [source])
        await controller.startConversion()

        XCTAssertEqual(controller.items.first?.status, .failed)
        XCTAssertEqual(try Data(contentsOf: existingOutput), unrelatedData)

        var sameSizeData = sourceData
        sameSizeData[sameSizeData.count - 1] ^= 0xFF
        try sameSizeData.write(to: existingOutput)
        controller.verifyAfterConversion = true
        await controller.startConversion()

        XCTAssertEqual(controller.items.first?.status, .failed)
        XCTAssertEqual(try Data(contentsOf: existingOutput), sameSizeData)

        try sourceData.write(to: existingOutput)
        await controller.startConversion()

        XCTAssertEqual(controller.items.first?.status, .skipped)
    }

    // MARK: - FileConverter

    func testConvertWritesOnlyTheFinalFile() throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        let data = randomData(count: 3 * 1024 * 1024)
        try write(data, to: source)
        let output = outputDirectory.appendingPathComponent("DSC_0001.R3D")

        let result = try FileConverter.convert(source: source, outputURL: output, outputRootDirectory: outputDirectory)

        XCTAssertEqual(try Data(contentsOf: result.url), data)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outputDirectory.path), ["DSC_0001.R3D"])
    }

    func testConvertReplacesStalePartialAndNeverOverwritesOutput() throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        let data = randomData(count: 4096)
        try write(data, to: source)
        let output = outputDirectory.appendingPathComponent("DSC_0001.R3D")
        let partial = FileConverter.partialURL(for: output)
        try write(randomData(count: 100), to: partial)

        _ = try FileConverter.convert(source: source, outputURL: output, outputRootDirectory: outputDirectory)

        XCTAssertEqual(try Data(contentsOf: output), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: partial.path))

        try write(randomData(count: 4096), to: source)
        XCTAssertThrowsError(
            try FileConverter.convert(source: source, outputURL: output, outputRootDirectory: outputDirectory)
        ) { error in
            guard case FileConverter.ConversionError.outputAlreadyExists = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try Data(contentsOf: output), data)
    }

    func testFailedCopyLeavesNothingBehind() throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        try write(randomData(count: 4096), to: source)
        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.path)
        defer {
            try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        }
        let output = outputDirectory.appendingPathComponent("DSC_0001.R3D")

        XCTAssertThrowsError(
            try FileConverter.convert(source: source, outputURL: output, outputRootDirectory: outputDirectory)
        ) { error in
            guard case FileConverter.ConversionError.copyFailed = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outputDirectory.path), [])
    }

    func testVerificationDetectsSizeAndContentDifferences() throws {
        let source = root.appendingPathComponent("source.NEV")
        let data = randomData(count: 9 * 1024 * 1024)
        try write(data, to: source)

        let identical = root.appendingPathComponent("identical.R3D")
        try write(data, to: identical)
        XCTAssertNoThrow(try FileConverter.verifyCopiedFile(source: source, output: identical))

        let truncated = root.appendingPathComponent("truncated.R3D")
        try write(data.prefix(data.count - 1), to: truncated)
        XCTAssertThrowsError(try FileConverter.verifyCopiedFile(source: source, output: truncated)) { error in
            guard case FileConverter.ConversionError.verificationFailed = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }

        var corruptedData = data
        corruptedData[corruptedData.count - 1] ^= 0xFF
        let corrupted = root.appendingPathComponent("corrupted.R3D")
        try write(corruptedData, to: corrupted)
        XCTAssertThrowsError(try FileConverter.verifyCopiedFile(source: source, output: corrupted)) { error in
            guard case FileConverter.ConversionError.contentMismatch = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
        XCTAssertNoThrow(try FileConverter.verifyCopiedFile(source: source, output: corrupted, compareContents: false))
    }

    // MARK: - Cancellation

    func testCancelledConversionLeavesNoFiles() async throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        try write(randomData(count: 4096), to: source)
        let outputDirectory = outputDirectory
        let output = outputDirectory.appendingPathComponent("DSC_0001.R3D")

        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try FileConverter.convert(source: source, outputURL: output, outputRootDirectory: outputDirectory)
        }

        await assertThrowsCancellation { _ = try await task.value }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: outputDirectory.path), [])
    }

    func testCancellationStopsACopyInProgress() async throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        try write(randomData(count: 16 * 1024 * 1024), to: source)
        let destination = outputDirectory.appendingPathComponent("copy.R3D")

        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try FileConverter.copyFile(from: source, to: destination, allowClone: false)
        }

        await assertThrowsCancellation { try await task.value }
        XCTAssertFalse(FileManager.default.fileExists(atPath: destination.path))
    }

    func testCancellationStopsVerification() async throws {
        let source = root.appendingPathComponent("source.NEV")
        let data = randomData(count: 4096)
        try write(data, to: source)
        let output = root.appendingPathComponent("output.R3D")
        try write(data, to: output)

        let task = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try FileConverter.verifyCopiedFile(source: source, output: output)
        }

        await assertThrowsCancellation { try await task.value }
    }

    @MainActor
    func testBackgroundWorkReceivesCancellation() async {
        let task = Task {
            try await ConversionController.runInBackground { () -> Bool in
                let deadline = Date().addingTimeInterval(5)
                while Date() < deadline {
                    if Task.isCancelled { return true }
                    usleep(1_000)
                }
                return false
            }
        }
        task.cancel()

        let sawCancellation = try? await task.value
        XCTAssertEqual(sawCancellation, true)
    }

    // MARK: - Deleting originals

    @MainActor
    func testDeletingOriginalsRequiresVerification() throws {
        let controller = try makeController()
        controller.verifyAfterConversion = false

        controller.deleteOriginalAfterConversion = true
        XCTAssertTrue(controller.verifyAfterConversion)

        controller.verifyAfterConversion = false
        XCTAssertFalse(controller.deleteOriginalAfterConversion)
    }

    @MainActor
    func testOriginalIsDeletedOnlyAfterAVerifiedCopy() async throws {
        let source = root.appendingPathComponent("A/DSC_0001.NEV")
        let data = randomData(count: 64 * 1024)
        try write(data, to: source)
        let controller = try makeController()
        controller.deleteOriginalAfterConversion = true
        await controller.addFiles(urls: [source])

        await controller.startConversion()

        XCTAssertEqual(controller.items.first?.status, .verified)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("DSC_0001.R3D")), data)
    }

    @MainActor
    func testCancellingKeepsEachOriginalOrItsVerifiedCopy() async throws {
        var expected: [String: Data] = [:]
        for index in 1...6 {
            let source = root.appendingPathComponent("A/DSC_000\(index).NEV")
            let data = randomData(count: 2 * 1024 * 1024)
            try write(data, to: source)
            expected[source.lastPathComponent] = data
        }
        let controller = try makeController()
        controller.deleteOriginalAfterConversion = true
        await controller.addFiles(urls: [root.appendingPathComponent("A")])

        let run = Task {
            await controller.startConversion()
        }
        await Task.yield()
        controller.cancelConversion()
        await run.value

        XCTAssertFalse(controller.isConverting)
        for item in controller.items {
            let originalExists = FileManager.default.fileExists(atPath: item.sourceURL.path)
            let output = try? Data(contentsOf: item.outputURL)
            XCTAssertTrue(
                originalExists || output == expected[item.sourceURL.lastPathComponent],
                "\(item.sourceURL.lastPathComponent) lost both its original and a verified copy"
            )
        }
        let leftovers = FileManager.default.enumerator(atPath: outputDirectory.path)?
            .compactMap { $0 as? String }
            .filter { $0.hasSuffix(FileConverter.partialFileSuffix) } ?? []
        XCTAssertEqual(leftovers, [])
    }

    @MainActor
    func testRemovingSelectedItemsKeepsFinishedOnes() async throws {
        for name in ["DSC_0001.NEV", "DSC_0002.NEV", "DSC_0003.NEV"] {
            try write(randomData(count: 1024), to: root.appendingPathComponent("A/\(name)"))
        }
        let controller = try makeController()
        await controller.addFiles(urls: [root.appendingPathComponent("A/DSC_0001.NEV")])
        await controller.startConversion()
        await controller.addFiles(urls: [root.appendingPathComponent("A")])
        XCTAssertEqual(controller.items.map(\.status), [.verified, .pending, .pending])

        controller.remove(itemIDs: Set(controller.items.prefix(2).map(\.id)))

        XCTAssertEqual(controller.items.map(\.fileName), ["DSC_0001.NEV", "DSC_0003.NEV"])
    }

    // MARK: - Progress

    func testCopyReportsByteProgress() throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        let size = 8 * 1024 * 1024
        try write(randomData(count: size), to: source)
        let reports = OSAllocatedUnfairLock(initialState: [Int64]())

        try FileConverter.copyFile(
            from: source,
            to: outputDirectory.appendingPathComponent("copy.R3D"),
            allowClone: false
        ) { phase, bytes in
            XCTAssertEqual(phase, .copying)
            reports.withLock { $0.append(bytes) }
        }

        let copied = reports.withLock { $0 }
        XCTAssertGreaterThan(copied.count, 1)
        XCTAssertEqual(copied, copied.sorted())
        XCTAssertEqual(copied.last, Int64(size))
    }

    func testVerificationReportsByteProgress() throws {
        let source = root.appendingPathComponent("source.NEV")
        let data = randomData(count: 9 * 1024 * 1024)
        try write(data, to: source)
        let output = root.appendingPathComponent("output.R3D")
        try write(data, to: output)
        let counter = TransferCounter()

        try FileConverter.verifyCopiedFile(source: source, output: output) { phase, bytes in
            counter.record(phase, bytes: bytes)
        }

        XCTAssertEqual(counter.snapshot.phase, .verifying)
        XCTAssertEqual(counter.snapshot.verifiedBytes, Int64(data.count))
    }

    func testThroughputEstimatorUsesARecentWindow() {
        var estimator = ThroughputEstimator(window: 5)
        estimator.record(bytes: 0, at: 100)
        estimator.record(bytes: 50, at: 100.5)
        XCTAssertNil(estimator.bytesPerSecond)

        estimator.record(bytes: 200, at: 102)
        XCTAssertEqual(estimator.bytesPerSecond, 100)

        estimator.record(bytes: 600, at: 104)
        estimator.record(bytes: 1_200, at: 108)
        XCTAssertEqual(estimator.bytesPerSecond, 150)
    }

    @MainActor
    func testFinishedBatchReportsFullProgress() async throws {
        for index in 1...3 {
            try write(randomData(count: 256 * 1024), to: root.appendingPathComponent("A/DSC_000\(index).NEV"))
        }
        let controller = try makeController()
        await controller.addFiles(urls: [root.appendingPathComponent("A")])

        await controller.startConversion()

        let progress = try XCTUnwrap(controller.progress)
        XCTAssertEqual(progress.completed, 3)
        XCTAssertEqual(progress.processedBytes, 3 * 256 * 1024)
        XCTAssertEqual(progress.totalBytes, 3 * 256 * 1024)
        XCTAssertEqual(progress.fractionCompleted, 1)
    }

    func testFreeSpaceFallsBackWhenImportantUsageReadsZero() {
        XCTAssertEqual(ConversionController.effectiveAvailableCapacity(importantUsage: 500, available: 300), 500)
        XCTAssertEqual(ConversionController.effectiveAvailableCapacity(importantUsage: 0, available: 300), 300)
        XCTAssertEqual(ConversionController.effectiveAvailableCapacity(importantUsage: nil, available: 300), 300)
        XCTAssertEqual(ConversionController.effectiveAvailableCapacity(importantUsage: 0, available: nil), 0)
        XCTAssertNil(ConversionController.effectiveAvailableCapacity(importantUsage: nil, available: nil))
    }

    func testCapacityFractionsStayWithinTheVolume() throws {
        let fits = StoragePreflight(requiredBytes: 100, availableBytes: 400, totalBytes: 1_000)
        XCTAssertEqual(try XCTUnwrap(fits.usedFraction), 0.6, accuracy: 0.0001)
        XCTAssertEqual(try XCTUnwrap(fits.requiredFraction), 0.1, accuracy: 0.0001)

        let tooLarge = StoragePreflight(requiredBytes: 900, availableBytes: 400, totalBytes: 1_000)
        XCTAssertFalse(tooLarge.hasEnoughSpace)
        XCTAssertEqual(try XCTUnwrap(tooLarge.requiredFraction), 0.4, accuracy: 0.0001)

        let unknownTotal = StoragePreflight(requiredBytes: 100, availableBytes: 400)
        XCTAssertNil(unknownTotal.usedFraction)
        XCTAssertNil(unknownTotal.requiredFraction)
    }

    // MARK: - Background scanning

    @MainActor
    func testScanningRunsInTheBackgroundAndBlocksStarting() async throws {
        try write(randomData(count: 16), to: root.appendingPathComponent("A/DSC_0001.NEV"))
        let controller = try makeController()

        let scan = Task {
            await controller.addFiles(urls: [root.appendingPathComponent("A")])
        }
        await Task.yield()
        XCTAssertTrue(controller.isScanning)
        XCTAssertFalse(controller.canStart)

        await scan.value
        XCTAssertFalse(controller.isScanning)
        XCTAssertEqual(controller.items.map(\.sourceURL.lastPathComponent), ["DSC_0001.NEV"])
        XCTAssertEqual(controller.items.first?.fileSize, 16)
        XCTAssertTrue(controller.canStart)
    }

    @MainActor
    func testClearingDropsResultsOfAScanInProgress() async throws {
        try write(randomData(count: 16), to: root.appendingPathComponent("A/DSC_0001.NEV"))
        let controller = try makeController()

        let scan = Task {
            await controller.addFiles(urls: [root.appendingPathComponent("A")])
        }
        await Task.yield()
        controller.clearAll()
        await scan.value

        XCTAssertEqual(controller.items.count, 0)
    }

    // MARK: - Settings

    @MainActor
    func testSettingsAreRememberedExceptDeletingOriginals() throws {
        let first = try makeController()
        first.skipExisting = false
        first.verifyAfterConversion = false

        let second = ConversionController(defaults: defaults)
        XCTAssertEqual(second.outputDirectory?.path, outputDirectory.path)
        XCTAssertFalse(second.skipExisting)
        XCTAssertFalse(second.verifyAfterConversion)

        second.deleteOriginalAfterConversion = true
        let third = ConversionController(defaults: defaults)
        XCTAssertFalse(third.deleteOriginalAfterConversion)
        XCTAssertTrue(third.verifyAfterConversion)
    }

    // Observation runs `didSet` for assignments in `init` once a property has a value, which
    // would write every default back to UserDefaults at launch.
    @MainActor
    func testLaunchingDoesNotWriteDefaultSettings() {
        let controller = ConversionController(defaults: defaults)

        XCTAssertTrue(controller.skipExisting)
        XCTAssertTrue(controller.verifyAfterConversion)
        XCTAssertEqual(controller.outputLayout, .preserveStructure)
        for key in ["skipExisting", "verifyAfterConversion", "outputLayout"] {
            XCTAssertNil(defaults.object(forKey: key), key)
        }
    }

    @MainActor
    func testMissingRememberedOutputIsKeptForLater() {
        let unmounted = "/Volumes/NEV2R3D-Missing-\(UUID().uuidString)/Output"
        defaults.set(unmounted, forKey: "outputDirectoryPath")

        let controller = ConversionController(defaults: defaults)

        XCTAssertNil(controller.outputDirectory)
        XCTAssertEqual(defaults.string(forKey: "outputDirectoryPath"), unmounted)
    }

    // MARK: - Overwriting conflicts

    func testOverwriteDiscardsTheOldOutputOnlyAfterAVerifiedCopy() throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        let data = randomData(count: 4096)
        try write(data, to: source)
        let output = outputDirectory.appendingPathComponent("DSC_0001.R3D")
        let oldData = randomData(count: 1000)
        try write(oldData, to: output)
        let discarded = OSAllocatedUnfairLock(initialState: [URL]())

        try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: source.path)
        XCTAssertThrowsError(try FileConverter.convert(
            source: source,
            outputURL: output,
            outputRootDirectory: outputDirectory,
            overwrite: true,
            discardExisting: { url in discarded.withLock { $0.append(url) } }
        ))
        try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: source.path)
        XCTAssertEqual(discarded.withLock { $0 }, [])
        XCTAssertEqual(try Data(contentsOf: output), oldData)

        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        _ = try FileConverter.convert(
            source: source,
            outputURL: output,
            outputRootDirectory: outputDirectory,
            overwrite: true,
            discardExisting: { url in
                try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
            }
        )

        XCTAssertEqual(try Data(contentsOf: output), data)
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("DSC_0001.R3D")), oldData)
    }

    @MainActor
    func testConflictingItemCanBeOverwrittenFromTheList() async throws {
        let source = root.appendingPathComponent("A/DSC_0001.NEV")
        let data = randomData(count: 4096)
        try write(data, to: source)
        let output = outputDirectory.appendingPathComponent("DSC_0001.R3D")
        let oldData = randomData(count: 1000)
        try write(oldData, to: output)
        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)

        let controller = try makeController()
        controller.discardExistingOutput = { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(url.lastPathComponent))
        }
        await controller.addFiles(urls: [source])
        let pending = try XCTUnwrap(controller.items.first)

        await controller.overwriteExistingOutput(of: pending)
        XCTAssertEqual(controller.items.first?.status, .pending)
        XCTAssertEqual(try Data(contentsOf: output), oldData)

        await controller.startConversion()
        let conflicting = try XCTUnwrap(controller.items.first)
        XCTAssertEqual(conflicting.status, .failed)
        XCTAssertTrue(conflicting.hasOutputConflict)

        await controller.overwriteExistingOutput(of: conflicting)

        XCTAssertEqual(controller.items.first?.status, .verified)
        XCTAssertFalse(controller.items.first?.hasOutputConflict ?? true)
        XCTAssertEqual(try Data(contentsOf: output), data)
        XCTAssertEqual(try Data(contentsOf: trash.appendingPathComponent("DSC_0001.R3D")), oldData)
    }

    // MARK: - Checksums

    func testVerifiedConversionRecordsTheContentChecksum() throws {
        let source = root.appendingPathComponent("DSC_0001.NEV")
        let data = randomData(count: 3 * 1024 * 1024)
        try write(data, to: source)
        let expected = sha256Hex(data)

        let cloned = try FileConverter.convert(
            source: source,
            outputURL: outputDirectory.appendingPathComponent("DSC_0001.R3D"),
            outputRootDirectory: outputDirectory
        )
        XCTAssertEqual(cloned.sha256, expected)

        let unverified = try FileConverter.convert(
            source: source,
            outputURL: outputDirectory.appendingPathComponent("unverified.R3D"),
            outputRootDirectory: outputDirectory,
            verify: false
        )
        XCTAssertNil(unverified.sha256)

        let copy = root.appendingPathComponent("copy.R3D")
        try write(data, to: copy)
        XCTAssertEqual(try FileConverter.verifyCopiedFile(source: source, output: copy), expected)
        XCTAssertNil(try FileConverter.verifyCopiedFile(source: source, output: copy, compareContents: false))
    }

    @MainActor
    func testManifestRecordsChecksums() async throws {
        let source = root.appendingPathComponent("A/DSC_0001.NEV")
        let data = randomData(count: 64 * 1024)
        try write(data, to: source)
        let controller = try makeController()
        await controller.addFiles(urls: [source])

        await controller.startConversion()

        XCTAssertEqual(controller.items.first?.sha256, sha256Hex(data))
        let lines = try manifestLines()
        XCTAssertTrue(try XCTUnwrap(lines.first).hasSuffix(",message,sha256"))
        XCTAssertTrue(try XCTUnwrap(lines.last).hasSuffix(",\(sha256Hex(data))"))
    }

    func testOldManifestGainsTheChecksumColumn() throws {
        let manifest = outputDirectory.appendingPathComponent(ConversionManifestWriter.fileName)
        let oldRow = "\"2026-01-01T00:00:00.000Z\",\"id\",\"/a.NEV\",\"/a.R3D\",\"verified\",10,\"\""
        try "timestamp,batch_id,source_path,output_path,status,file_size_bytes,message\n\(oldRow)\n"
            .write(to: manifest, atomically: true, encoding: .utf8)
        var item = ConversionItem(sourceURL: root.appendingPathComponent("b.NEV"), outputDirectory: outputDirectory)
        item.sha256 = String(repeating: "ab", count: 32)

        _ = try ConversionManifestWriter.append(entries: [ConversionManifestEntry(item: item, batchID: UUID())], outputDirectory: outputDirectory)

        let lines = try manifestLines()
        XCTAssertEqual(lines.count, 3)
        XCTAssertEqual(lines[0], "timestamp,batch_id,source_path,output_path,status,file_size_bytes,message,sha256")
        XCTAssertEqual(lines[1], oldRow)
        XCTAssertTrue(lines[2].hasSuffix(",\(String(repeating: "ab", count: 32))"))
    }

    // MARK: - Output layout

    func testOutputLayouts() throws {
        let date = try XCTUnwrap(Calendar.current.date(from: DateComponents(year: 2026, month: 10, day: 15, hour: 12)))
        var item = ConversionItem(
            sourceURL: URL(fileURLWithPath: "/Volumes/NIKON Z 6III/DCIM/100NIKON/DSC_0001.NEV"),
            outputDirectory: outputDirectory,
            sourceRootURL: URL(fileURLWithPath: "/Volumes/NIKON Z 6III"),
            volumeName: "NIKON Z 6III",
            captureDate: date
        )

        let expected: [(OutputLayout, String)] = [
            (.preserveStructure, "DCIM/100NIKON/DSC_0001.R3D"),
            (.flat, "DSC_0001.R3D"),
            (.byCard, "NIKON Z 6III/DSC_0001.R3D"),
            (.byDate, "2026-10-15/DSC_0001-2.R3D")
        ]
        for (layout, path) in expected {
            item.updateOutputDirectory(outputDirectory, duplicateIndex: layout == .byDate ? 2 : 1, layout: layout)
            XCTAssertEqual(relativeOutputPath(item.outputURL), path, "\(layout)")
        }
    }

    @MainActor
    func testChangingLayoutReassignsPendingOutputsAndIsRemembered() async throws {
        let source = root.appendingPathComponent("A/DSC_0001.NEV")
        try write(randomData(count: 16), to: source)
        let controller = try makeController()
        await controller.addFiles(urls: [root.appendingPathComponent("A")])
        XCTAssertEqual(controller.items.map { relativeOutputPath($0.outputURL) }, ["A/DSC_0001.R3D"])

        controller.outputLayout = .byDate

        let day = ConversionItem.dayFolderName(for: try XCTUnwrap(controller.items.first?.captureDate))
        XCTAssertEqual(controller.items.map { relativeOutputPath($0.outputURL) }, ["\(day)/DSC_0001.R3D"])
        XCTAssertEqual(ConversionController(defaults: defaults).outputLayout, .byDate)
    }

    // MARK: - Batch summary

    @MainActor
    func testBatchSummaryCountsTheLastBatch() async throws {
        let fresh = randomData(count: 4096)
        let existing = randomData(count: 2048)
        try write(fresh, to: root.appendingPathComponent("A/DSC_0001.NEV"))
        try write(existing, to: root.appendingPathComponent("A/DSC_0002.NEV"))
        try write(randomData(count: 1024), to: root.appendingPathComponent("A/DSC_0003.NEV"))
        try write(existing, to: outputDirectory.appendingPathComponent("A/DSC_0002.R3D"))
        try write(randomData(count: 10), to: outputDirectory.appendingPathComponent("A/DSC_0003.R3D"))
        let controller = try makeController()
        await controller.addFiles(urls: [root.appendingPathComponent("A")])

        await controller.startConversion()

        let summary = try XCTUnwrap(controller.lastBatchSummary)
        XCTAssertEqual(summary.converted, 1)
        XCTAssertEqual(summary.skipped, 1)
        XCTAssertEqual(summary.failed, 1)
        XCTAssertEqual(summary.unfinished, 0)
        XCTAssertEqual(summary.convertedBytes, Int64(fresh.count))
        XCTAssertEqual(summary.outputDirectory.path, outputDirectory.path)

        controller.clearAll()
        XCTAssertNil(controller.lastBatchSummary)
    }

    // MARK: - Space for clones

    @MainActor
    func testClonesOnTheOutputVolumeNeedNoSpace() async throws {
        let volume = URL(fileURLWithPath: "/Volumes/Footage")
        let onVolume = ConversionItem(
            sourceURL: volume.appendingPathComponent("DSC_0001.NEV"),
            outputDirectory: outputDirectory,
            fileSize: 500,
            volumeURL: volume
        )
        XCTAssertEqual(ConversionController.bytesNeeded(for: onVolume, cloningOnto: volume), 0)
        XCTAssertEqual(ConversionController.bytesNeeded(for: onVolume, cloningOnto: URL(fileURLWithPath: "/Volumes/Other")), 500)
        XCTAssertEqual(ConversionController.bytesNeeded(for: onVolume, cloningOnto: nil), 500)

        try write(randomData(count: 4096), to: root.appendingPathComponent("A/DSC_0001.NEV"))
        let controller = try makeController()
        await controller.addFiles(urls: [root.appendingPathComponent("A")])

        let cloning = try outputDirectory.resourceValues(forKeys: [.volumeSupportsFileCloningKey]).volumeSupportsFileCloning == true
        XCTAssertEqual(controller.storagePreflight?.requiredBytes, cloning ? 0 : 4096)
    }

    // MARK: - Backup

    @MainActor
    func testBackupGetsItsOwnVerifiedCopyInTheSameLayout() async throws {
        let first = randomData(count: 64 * 1024)
        let second = randomData(count: 32 * 1024)
        try write(first, to: root.appendingPathComponent("Card/DCIM/100NIKON/DSC_0001.NEV"))
        try write(second, to: root.appendingPathComponent("Card/DCIM/100NIKON/DSC_0002.NEV"))
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let controller = try makeController()
        controller.updateBackupDirectory(backupDirectory)
        await controller.addFiles(urls: [root.appendingPathComponent("Card/DCIM")])

        await controller.startConversion()

        XCTAssertEqual(controller.items.map(\.status), [.verified, .verified])
        for (name, data) in [("DSC_0001.R3D", first), ("DSC_0002.R3D", second)] {
            XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("DCIM/100NIKON/\(name)")), data)
            XCTAssertEqual(try Data(contentsOf: backupDirectory.appendingPathComponent("DCIM/100NIKON/\(name)")), data)
        }
        let backupManifest = try manifestLines(in: backupDirectory)
        XCTAssertEqual(backupManifest.count, 3)
        XCTAssertTrue(try XCTUnwrap(backupManifest.last).hasSuffix(",\(sha256Hex(second))"))
        XCTAssertEqual(controller.lastBatchSummary?.backupDirectory?.path, backupDirectory.path)

        let progress = try XCTUnwrap(controller.progress)
        XCTAssertEqual(progress.totalBytes, Int64(2 * (first.count + second.count)))
        XCTAssertEqual(progress.processedBytes, progress.totalBytes)
        XCTAssertEqual(progress.fractionCompleted, 1)
    }

    func testBackupPathFollowsTheOutputLayoutAndName() {
        let card = URL(fileURLWithPath: "/Volumes/NIKON Z 6III")
        // A "/private" output folder: standardizing drops that prefix only from paths that exist,
        // so the backup path must not be worked out by comparing path strings.
        let output = URL(fileURLWithPath: "/private/tmp/Output")
        let backup = URL(fileURLWithPath: "/Volumes/Backup SSD/NEV")
        var item = ConversionItem(
            sourceURL: card.appendingPathComponent("DCIM/100NIKON/DSC_0001.NEV"),
            outputDirectory: output,
            sourceRootURL: card,
            volumeName: "NIKON Z 6III"
        )
        XCTAssertEqual(item.outputURL(in: backup).path, "/Volumes/Backup SSD/NEV/DCIM/100NIKON/DSC_0001.R3D")

        item.updateOutputDirectory(output, duplicateIndex: 2, layout: .byCard)
        XCTAssertEqual(item.outputURL(in: backup).path, "/Volumes/Backup SSD/NEV/NIKON Z 6III/DSC_0001-2.R3D")
    }

    @MainActor
    func testFailedBackupKeepsTheOriginalUntilOnlyTheBackupIsReplaced() async throws {
        let source = root.appendingPathComponent("A/DSC_0001.NEV")
        let data = randomData(count: 64 * 1024)
        try write(data, to: source)
        let staleBackup = randomData(count: 1000)
        try write(staleBackup, to: backupDirectory.appendingPathComponent("A/DSC_0001.R3D"))
        let trash = root.appendingPathComponent("Trash")
        try FileManager.default.createDirectory(at: trash, withIntermediateDirectories: true)
        let controller = try makeController()
        controller.discardExistingOutput = { url in
            try FileManager.default.moveItem(at: url, to: trash.appendingPathComponent(UUID().uuidString))
        }
        controller.updateBackupDirectory(backupDirectory)
        controller.deleteOriginalAfterConversion = true
        await controller.addFiles(urls: [root.appendingPathComponent("A")])

        await controller.startConversion()

        let failed = try XCTUnwrap(controller.items.first)
        XCTAssertEqual(failed.status, .failed)
        XCTAssertTrue(failed.hasOutputConflict)
        XCTAssertEqual(failed.errorMessage?.hasPrefix(L10n.string(.errorBackup, "")), true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
        XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("A/DSC_0001.R3D")), data)
        XCTAssertEqual(try Data(contentsOf: backupDirectory.appendingPathComponent("A/DSC_0001.R3D")), staleBackup)

        await controller.overwriteExistingOutput(of: failed)

        XCTAssertEqual(controller.items.first?.status, .verified)
        XCTAssertEqual(try Data(contentsOf: backupDirectory.appendingPathComponent("A/DSC_0001.R3D")), data)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.path))
        // The output already matched, so only the stale backup went to the Trash.
        let trashed = try FileManager.default.contentsOfDirectory(at: trash, includingPropertiesForKeys: nil)
        XCTAssertEqual(try trashed.map { try Data(contentsOf: $0) }, [staleBackup])
    }

    @MainActor
    func testMissingBackupDriveBlocksStartingUntilRemoved() async throws {
        let unmounted = "/Volumes/NEV2R3D-Missing-\(UUID().uuidString)/Backup"
        defaults.set(unmounted, forKey: "backupDirectoryPath")
        try write(randomData(count: 1024), to: root.appendingPathComponent("A/DSC_0001.NEV"))
        let controller = try makeController()
        await controller.addFiles(urls: [root.appendingPathComponent("A")])

        XCTAssertEqual(controller.backupDirectory?.path, unmounted)
        XCTAssertTrue(controller.isBackupMissing)
        XCTAssertFalse(controller.canStart)

        await controller.startConversion()
        XCTAssertEqual(controller.items.first?.status, .pending)

        controller.updateBackupDirectory(nil)
        XCTAssertTrue(controller.canStart)
        XCTAssertNil(defaults.string(forKey: "backupDirectoryPath"))
    }

    @MainActor
    func testBackupIsRememberedAndIgnoredWhenItIsTheOutputFolder() async throws {
        try write(randomData(count: 4096), to: root.appendingPathComponent("A/DSC_0001.NEV"))
        try FileManager.default.createDirectory(at: backupDirectory, withIntermediateDirectories: true)
        let first = try makeController()
        first.updateBackupDirectory(backupDirectory)
        XCTAssertNotNil(first.backupPreflight)
        XCTAssertTrue(first.backupSharesOutputVolume)

        let controller = try makeController()
        XCTAssertEqual(controller.backupDirectory?.path, backupDirectory.path)
        controller.updateBackupDirectory(outputDirectory)
        await controller.addFiles(urls: [root.appendingPathComponent("A")])
        XCTAssertNil(controller.backupPreflight)

        await controller.startConversion()

        XCTAssertEqual(controller.items.first?.status, .verified)
        XCTAssertNil(controller.lastBatchSummary?.backupDirectory)
        XCTAssertEqual(try manifestLines().count, 2)
    }

    // MARK: - Memory cards

    func testCardInspectorCountsNEVClipsUnderDCIM() throws {
        let card = root.appendingPathComponent("Card")
        try write(randomData(count: 1000), to: card.appendingPathComponent("DCIM/100NIKON/DSC_0001.NEV"))
        try write(randomData(count: 500), to: card.appendingPathComponent("DCIM/100NIKON/DSC_0002.nev"))
        try write(randomData(count: 300), to: card.appendingPathComponent("DCIM/100NIKON/DSC_0003.NEF"))

        let detected = try XCTUnwrap(CardInspector.inspect(volumeURL: card))
        XCTAssertEqual(detected.clipCount, 2)
        XCTAssertEqual(detected.totalBytes, 1500)

        let photosOnly = root.appendingPathComponent("Photos")
        try write(randomData(count: 10), to: photosOnly.appendingPathComponent("DCIM/100NIKON/DSC_0004.NEF"))
        XCTAssertNil(CardInspector.inspect(volumeURL: photosOnly))
        XCTAssertNil(CardInspector.inspect(volumeURL: root.appendingPathComponent("A")))
    }

    // MARK: - Helpers

    private func sha256Hex(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private func manifestLines() throws -> [String] {
        try manifestLines(in: outputDirectory)
    }

    private func manifestLines(in directory: URL) throws -> [String] {
        let text = try String(
            contentsOf: directory.appendingPathComponent(ConversionManifestWriter.fileName),
            encoding: .utf8
        )
        return text.split(separator: "\n").map(String.init)
    }

    private var outputDirectory: URL {
        root.appendingPathComponent("Output")
    }

    private var backupDirectory: URL {
        root.appendingPathComponent("Backup")
    }

    @MainActor
    private func makeController() throws -> ConversionController {
        let controller = ConversionController(defaults: defaults)
        controller.updateOutputDirectory(outputDirectory)
        return controller
    }

    private func write(_ data: Data, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url)
    }

    private func randomData(count: Int) -> Data {
        var data = Data(count: count)
        data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, count) }
        return data
    }

    private func relativeOutputPath(_ url: URL) -> String {
        String(url.standardizedFileURL.path.dropFirst(outputDirectory.standardizedFileURL.path.count + 1))
    }

    private func assertThrowsCancellation(
        _ operation: () async throws -> Void,
        file: StaticString = #filePath,
        line: UInt = #line
    ) async {
        do {
            try await operation()
            XCTFail("Expected cancellation", file: file, line: line)
        } catch is CancellationError {
        } catch {
            XCTFail("Expected cancellation, got \(error)", file: file, line: line)
        }
    }
}
