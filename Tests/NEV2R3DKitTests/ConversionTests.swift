import XCTest
@testable import NEV2R3DKit

final class ConversionTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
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
    func testDuplicateSourceNamesGetNumberedOutputNames() throws {
        let sources = [
            root.appendingPathComponent("A/DSC_0001.NEV"),
            root.appendingPathComponent("B/DSC_0001.NEV"),
            root.appendingPathComponent("C/dsc_0001.nev")
        ]
        for source in sources {
            try write(randomData(count: 16), to: source)
        }
        let controller = try makeController()

        controller.addFiles(urls: sources)

        XCTAssertEqual(
            controller.items.map(\.outputURL.lastPathComponent),
            ["DSC_0001.R3D", "DSC_0001-2.R3D", "dsc_0001-3.R3D"]
        )
        XCTAssertEqual(controller.items.map(\.isRenamed), [false, true, true])
    }

    @MainActor
    func testSameNamedFoldersFromTwoCardsDoNotCollide() throws {
        try write(randomData(count: 16), to: root.appendingPathComponent("CardA/DCIM/100NIKON/DSC_0001.NEV"))
        try write(randomData(count: 16), to: root.appendingPathComponent("CardB/DCIM/100NIKON/DSC_0001.NEV"))
        let controller = try makeController()

        controller.addFiles(urls: [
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
        controller.addFiles(urls: [first, second])

        await controller.startConversion()

        XCTAssertEqual(controller.items.map(\.status), [.verified, .verified])
        XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("DSC_0001.R3D")), firstData)
        XCTAssertEqual(try Data(contentsOf: outputDirectory.appendingPathComponent("DSC_0001-2.R3D")), secondData)

        let third = root.appendingPathComponent("C/DSC_0001.NEV")
        try write(randomData(count: 16), to: third)
        controller.addFiles(urls: [third])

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
        controller.addFiles(urls: [source])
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

        XCTAssertEqual(try Data(contentsOf: result), data)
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
        controller.addFiles(urls: [source])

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
        controller.addFiles(urls: [root.appendingPathComponent("A")])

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

    // MARK: - Helpers

    private var outputDirectory: URL {
        root.appendingPathComponent("Output")
    }

    @MainActor
    private func makeController() throws -> ConversionController {
        let controller = ConversionController()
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
