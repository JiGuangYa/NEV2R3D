import AVFoundation
import CoreImage
import XCTest
@testable import NEV2R3DKit

final class ThumbnailTests: XCTestCase {
    private var root: URL!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    func testThumbnailHasAFrameAndDuration() async throws {
        let clip = root.appendingPathComponent("clip.mov")
        try await writeClip(to: clip, frames: 12)
        let provider = VideoThumbnailProvider()

        let result = await provider.thumbnail(for: clip)
        let thumbnail = try XCTUnwrap(result)

        XCTAssertEqual(thumbnail.image.width, 64)
        XCTAssertEqual(try XCTUnwrap(thumbnail.duration), 0.4, accuracy: 0.05)
    }

    func testUnreadableFileHasNoThumbnail() async throws {
        let garbage = root.appendingPathComponent("broken.mov")
        try Data(repeating: 0x5A, count: 4096).write(to: garbage)
        let provider = VideoThumbnailProvider()

        let first = await provider.thumbnail(for: garbage)
        let second = await provider.thumbnail(for: garbage)

        XCTAssertNil(first)
        XCTAssertNil(second)
    }

    func testPreviewLinksAreRemoved() throws {
        let links = root.appendingPathComponent("NEV2R3DPreview/Links")
        try FileManager.default.createDirectory(at: links, withIntermediateDirectories: true)
        try Data([1]).write(to: links.appendingPathComponent("clip.R3D"))

        MediaBrowserController.removeTemporaryPreviewLinks(in: root.appendingPathComponent("NEV2R3DPreview"))

        XCTAssertFalse(FileManager.default.fileExists(atPath: links.path))
    }

    private func writeClip(to url: URL, frames: Int) async throws {
        let writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.proRes422,
            AVVideoWidthKey: 64,
            AVVideoHeightKey: 36
        ])
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferWidthKey as String: 64,
            kCVPixelBufferHeightKey as String: 36
        ])
        writer.add(input)
        XCTAssertTrue(writer.startWriting())
        writer.startSession(atSourceTime: .zero)

        var buffer: CVPixelBuffer?
        CVPixelBufferPoolCreatePixelBuffer(nil, try XCTUnwrap(adaptor.pixelBufferPool), &buffer)
        let pixelBuffer = try XCTUnwrap(buffer)
        let color = CIImage(color: CIColor(red: 0.9, green: 0.4, blue: 0.2)).cropped(to: CGRect(x: 0, y: 0, width: 64, height: 36))
        CIContext().render(color, to: pixelBuffer)

        for frame in 0..<frames {
            while !input.isReadyForMoreMediaData {
                try await Task.sleep(for: .milliseconds(5))
            }
            XCTAssertTrue(adaptor.append(pixelBuffer, withPresentationTime: CMTime(value: Int64(frame), timescale: 30)))
        }
        input.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
    }
}
