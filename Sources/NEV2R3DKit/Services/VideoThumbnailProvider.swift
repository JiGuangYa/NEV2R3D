import AVFoundation

package struct VideoThumbnail: @unchecked Sendable {
    package let image: CGImage
    package let duration: Double?
}

/// Generates and caches one small frame per clip for the media browser.
package actor VideoThumbnailProvider {
    package static let shared = VideoThumbnailProvider()

    private var cache: [URL: VideoThumbnail] = [:]
    private var unreadable: Set<URL> = []

    package init() {}

    package func thumbnail(for url: URL, maximumSize: CGSize = CGSize(width: 320, height: 180)) async -> VideoThumbnail? {
        if let cached = cache[url] {
            return cached
        }
        guard !unreadable.contains(url) else { return nil }

        let asset = AVURLAsset(url: url)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = maximumSize

        do {
            let duration = try? await asset.load(.duration).seconds
            let time = CMTime(seconds: min(0.5, (duration ?? 0) / 2), preferredTimescale: 600)
            let (image, _) = try await generator.image(at: time)
            let thumbnail = VideoThumbnail(image: image, duration: duration.flatMap { $0.isFinite ? $0 : nil })
            cache[url] = thumbnail
            return thumbnail
        } catch {
            unreadable.insert(url)
            return nil
        }
    }
}
