import XCTest
import CoreImage
import AVFoundation
@testable import NEV2R3DKit

final class LUTTests: XCTestCase {
    private func fixture(size: Int = 2, domain: String = "", invert: Bool = false) -> Data {
        var text = "TITLE \"Test\"\n# identity cube\nLUT_3D_SIZE \(size)\n\(domain)"
        for b in 0..<size {
            for g in 0..<size {
                for r in 0..<size {
                    let values = [r, g, b].map { Float($0) / Float(size - 1) }.map { invert ? 1 - $0 : $0 }
                    text += "\(values[0]) \(values[1]) \(values[2])\n"
                }
            }
        }
        return Data(text.utf8)
    }

    func testDimensionsAndOrdering() throws {
        for dimension in [2, 17, 33, 65] {
            let cube = try CubeLUT.parse(fixture(size: dimension))
            XCTAssertEqual(cube.dimension, dimension)
            XCTAssertEqual(cube.data.count, dimension * dimension * dimension * 16)
            let values = cube.data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) }
            XCTAssertEqual(values[4], 1 / Float(dimension - 1))
            XCTAssertEqual(values[5], 0)
            XCTAssertEqual(values[dimension * 4 + 1], 1 / Float(dimension - 1))
        }
    }

    func testRejectMalformedFiles() {
        let invalid = [
            "LUT_1D_SIZE 2\n0 0 0\n1 1 1",
            "LUT_3D_SIZE 66\n", "LUT_3D_SIZE 1\n", "LUT_3D_SIZE 2\n0 0 0\n",
            String(decoding: fixture(), as: UTF8.self) + "0 0 0\n",
            String(decoding: fixture(), as: UTF8.self).replacingOccurrences(of: "0.0 0.0 0.0", with: "nan 0 0"),
            String(decoding: fixture(domain: "DOMAIN_MIN 1 0 0\nDOMAIN_MAX 0 1 1\n"), as: UTF8.self)
        ]
        for text in invalid { XCTAssertThrowsError(try CubeLUT.parse(Data(text.utf8))) }
    }

    func testIdentityInversionAndDomainRendering() throws {
        try assertPixel(cube: CubeLUT.parse(fixture()), input: [0.2, 0.4, 0.8, 1], expected: [0.2, 0.4, 0.8, 1])
        try assertPixel(cube: CubeLUT.parse(fixture(invert: true)), input: [0.2, 0.4, 0.8, 1], expected: [0.8, 0.6, 0.2, 1])
        try assertPixel(cube: CubeLUT.parse(fixture(domain: "DOMAIN_MIN 0.1 0.2 0.3\nDOMAIN_MAX 0.5 0.6 0.7\n")), input: [0.3, 0.3, 0.6, 1], expected: [0.5, 0.25, 0.75, 1])
    }

    private func assertPixel(cube: CubeLUT, input: [Float], expected: [Float]) throws {
        let data = input.withUnsafeBytes { Data($0) }
        let image = CIImage(bitmapData: data, bytesPerRow: 16, size: CGSize(width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        let output = try LUTVideoComposition.filter(image, cube: cube)
        var pixel = [Float](repeating: 0, count: 4)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        pixel.withUnsafeMutableBytes {
            context.render(output, toBitmap: $0.baseAddress!, rowBytes: 16, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        }
        for i in 0..<4 { XCTAssertEqual(pixel[i], expected[i], accuracy: 0.003) }
    }

    @MainActor
    func testLibraryImportPersistenceAndRemoval() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let sources = root.appendingPathComponent("sources")
        let nested = sources.appendingPathComponent("nested")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        try fixture().write(to: sources.appendingPathComponent("same.cube"))
        try fixture().write(to: sources.appendingPathComponent("duplicate.CUBE"))
        try fixture(invert: true).write(to: nested.appendingPathComponent("same.cube"))
        try Data("bad".utf8).write(to: sources.appendingPathComponent("bad.cube"))
        let destination = root.appendingPathComponent("library")
        let store = LUTLibraryStore(directory: destination)
        let result = try await store.importFiles([sources], state: LUTLibraryState())
        XCTAssertEqual(result.addedCount, 2)
        XCTAssertEqual(result.duplicateCount, 1)
        XCTAssertEqual(result.failures.count, 1)
        XCTAssertEqual(Set(result.state.entries.map(\.id)).count, 2)
        var state = result.state
        state.selectedID = state.entries[0].id
        state.enabled = true
        try await store.save(state)
        try FileManager.default.removeItem(at: sources)
        let reopened = LUTLibraryStore(directory: destination)
        let loaded = try await reopened.load()
        XCTAssertEqual(loaded.selectedID, state.selectedID)
        XCTAssertTrue(loaded.enabled)
        let cube = try await reopened.cube(id: state.selectedID!)
        XCTAssertEqual(cube.dimension, 2)
        let entry = state.entries.removeFirst()
        state.selectedID = nil
        state.enabled = false
        try await reopened.remove(entry, state: state)
        let after = try await reopened.load()
        XCTAssertNil(after.selectedID)
        XCTAssertFalse(after.enabled)
        XCTAssertEqual(after.entries.count, 1)
    }

    @MainActor
    func testLibraryControllerSelectionAndDelete() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let source = root.appendingPathComponent("test.cube")
        try fixture().write(to: source)
        let directory = root.appendingPathComponent("library")
        let library = LUTLibraryController(directory: directory)
        try await waitForLibrary(library)
        XCTAssertFalse(library.state.enabled)
        library.importFiles([source])
        try await waitForLibrary(library)
        let entry = try XCTUnwrap(library.state.entries.first)
        library.select(entry.id)
        try await waitForLibrary(library)
        XCTAssertTrue(library.state.enabled)
        library.setEnabled(false)
        try await waitForLibrary(library)
        XCTAssertEqual(library.state.selectedID, entry.id)
        let restored = LUTLibraryController(directory: directory)
        try await waitForLibrary(restored)
        XCTAssertEqual(restored.state.selectedID, entry.id)
        XCTAssertFalse(restored.state.enabled)
        restored.setEnabled(true)
        try await waitForLibrary(restored)
        restored.remove(entry)
        try await waitForLibrary(restored)
        XCTAssertNil(restored.state.selectedID)
        XCTAssertFalse(restored.state.enabled)
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.path))
    }

    @MainActor
    private func waitForLibrary(_ library: LUTLibraryController) async throws {
        for _ in 0..<200 {
            if !library.isBusy { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        XCTFail("Library operation timed out")
    }

    @MainActor
    func testVideoCompositionPipeline() async throws {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString).appendingPathExtension("mov")
        defer { try? FileManager.default.removeItem(at: url) }
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: 64, AVVideoHeightKey: 64,
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_2020,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_2020
            ]
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 64
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)
        var buffer: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferPoolCreatePixelBuffer(nil, adaptor.pixelBufferPool!, &buffer), kCVReturnSuccess)
        let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])
        let color = CIImage(color: CIColor(red: 0.2, green: 0.4, blue: 0.8)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 64))
        context.render(color, to: buffer!, bounds: color.extent, colorSpace: nil)
        for frame in 0..<3 {
            while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(10)) }
            XCTAssertTrue(adaptor.append(buffer!, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        let asset = AVURLAsset(url: url)
        let composition = try await LUTVideoComposition.make(asset: asset, cube: CubeLUT.parse(fixture(invert: true))) {}
        XCTAssertNil(composition.colorPrimaries)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        let result = try await generator.image(at: .zero)
        let image = CIImage(cgImage: result.image, options: [.colorSpace: NSNull()])
        var pixel = [Float](repeating: 0, count: 4)
        pixel.withUnsafeMutableBytes {
            context.render(image, toBitmap: $0.baseAddress!, rowBytes: 16, bounds: CGRect(x: 32, y: 32, width: 1, height: 1), format: .RGBAf, colorSpace: nil)
        }
        for (value, expected) in zip(pixel, [Float(0.8), 0.6, 0.2, 1]) { XCTAssertEqual(value, expected, accuracy: 0.04) }
    }

    func testLocalizationCompleteness() {
        for language in ["en", "zh-Hans"] {
            let path = L10n.bundle.path(forResource: language, ofType: "lproj")!
            let bundle = Bundle(path: path)!
            for key in LocalizationKey.allCases {
                XCTAssertNotEqual(bundle.localizedString(forKey: key.rawValue, value: nil, table: nil), key.rawValue)
            }
        }
    }
}
