import AVFoundation
import CoreImage

package enum LUTVideoComposition {
    package static func filter(_ image: CIImage, cube: CubeLUT) throws -> CIImage {
        let scale = SIMD3<Float>(repeating: 1) / (cube.maximum - cube.minimum)
        let bias = -cube.minimum * scale
        let normalized = image.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": CIVector(x: CGFloat(scale.x), y: 0, z: 0, w: 0),
            "inputGVector": CIVector(x: 0, y: CGFloat(scale.y), z: 0, w: 0),
            "inputBVector": CIVector(x: 0, y: 0, z: CGFloat(scale.z), w: 0),
            "inputBiasVector": CIVector(x: CGFloat(bias.x), y: CGFloat(bias.y), z: CGFloat(bias.z), w: 0)
        ])
        guard let filter = CIFilter(name: "CIColorCube", parameters: [
            kCIInputImageKey: normalized,
            "inputCubeDimension": cube.dimension,
            "inputCubeData": cube.data
        ]), let output = filter.outputImage else { throw LUTError.render }
        return output.cropped(to: image.extent)
    }

    package static func make(asset: AVAsset, cube: CubeLUT, onFailure: @escaping @Sendable () -> Void) async throws -> AVVideoComposition {
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LUTError.render }
        let duration = try await asset.load(.duration)
        let size = try await track.load(.naturalSize)
        let transform = try await track.load(.preferredTransform)
        let rate = try await track.load(.nominalFrameRate)
        let bounds = CGRect(origin: .zero, size: size).applying(transform)
        let composition = AVMutableVideoComposition()
        composition.customVideoCompositorClass = LUTCompositor.self
        composition.renderSize = CGSize(width: abs(bounds.width), height: abs(bounds.height))
        composition.frameDuration = CMTime(seconds: 1 / Double(rate > 0 ? rate : 30), preferredTimescale: 60000)
        composition.sourceTrackIDForFrameTiming = track.trackID
        composition.instructions = [LUTInstruction(
            timeRange: CMTimeRange(start: .zero, duration: duration), trackID: track.trackID,
            transform: transform.concatenating(CGAffineTransform(translationX: -bounds.minX, y: -bounds.minY)),
            cube: cube, onFailure: onFailure
        )]
        // Leave composition color properties unset: setting them converts source pixels before the LUT.
        // The compositor tags only the finished output as Rec.709.
        return composition
    }
}

private final class LUTInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = false
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    var requiredSourceTrackIDs: [NSValue]? { [NSNumber(value: trackID)] }
    let trackID: CMPersistentTrackID
    let transform: CGAffineTransform
    let cube: CubeLUT
    let onFailure: @Sendable () -> Void

    init(timeRange: CMTimeRange, trackID: CMPersistentTrackID, transform: CGAffineTransform, cube: CubeLUT, onFailure: @escaping @Sendable () -> Void) {
        self.timeRange = timeRange
        self.trackID = trackID
        self.transform = transform
        self.cube = cube
        self.onFailure = onFailure
    }
}

private final class LUTCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "com.jiguang.NEV2R3D.lut-render")
    private let lock = NSLock()
    private var generation = 0
    private let context = CIContext(options: [.workingColorSpace: NSNull(), .outputColorSpace: NSNull()])

    var supportsWideColorSourceFrames: Bool { true }
    var supportsHDRSourceFrames: Bool { true }
    var sourcePixelBufferAttributes: [String: any Sendable]? {
        [kCVPixelBufferPixelFormatTypeKey as String: [
            kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr10BiPlanarFullRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
            kCVPixelFormatType_422YpCbCr10BiPlanarVideoRange,
            kCVPixelFormatType_32BGRA
        ]]
    }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] {
        [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
         kCVPixelBufferIOSurfacePropertiesKey as String: [String: String]()]
    }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func cancelAllPendingVideoCompositionRequests() {
        lock.withLock { generation += 1 }
    }

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let version = lock.withLock { generation }
        queue.async { [self] in
            guard lock.withLock({ generation == version }) else { request.finishCancelledRequest(); return }
            guard let instruction = request.videoCompositionInstruction as? LUTInstruction,
                  let source = request.sourceFrame(byTrackID: instruction.trackID),
                  let destination = request.renderContext.newPixelBuffer() else {
                request.finish(with: LUTError.render)
                (request.videoCompositionInstruction as? LUTInstruction)?.onFailure()
                return
            }
            do {
                let image = CIImage(cvPixelBuffer: source, options: [.colorSpace: NSNull()])
                let output = try LUTVideoComposition.filter(image, cube: instruction.cube).transformed(by: instruction.transform)
                context.render(output, to: destination, bounds: CGRect(origin: .zero, size: request.renderContext.size), colorSpace: nil)
                CVBufferSetAttachment(destination, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(destination, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
                CVBufferSetAttachment(destination, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
                guard lock.withLock({ generation == version }) else { request.finishCancelledRequest(); return }
                request.finish(withComposedVideoFrame: destination)
            } catch {
                request.finish(with: error)
                instruction.onFailure()
            }
        }
    }
}
