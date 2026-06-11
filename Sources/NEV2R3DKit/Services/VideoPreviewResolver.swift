import Foundation

public struct VideoPreviewSource: Sendable {
    public enum Kind: Sendable {
        case original
        case proxy
        case temporaryR3D
    }

    public let url: URL
    public let kind: Kind
}

public struct VideoPreviewIndex: Sendable {
    public let visibleVideos: [VideoItem]
    public let proxyVideosBySourcePath: [String: VideoItem]
}

public enum VideoPreviewResolver {
    public static func resolvePreviewSource(
        for video: VideoItem,
        in videos: [VideoItem],
        temporaryDirectory: URL
    ) -> VideoPreviewSource {
        guard video.isConvertibleSource else {
            return VideoPreviewSource(url: video.url, kind: .original)
        }

        if let proxyVideo = proxyVideo(for: video, in: videos) {
            return VideoPreviewSource(url: proxyVideo.url, kind: .proxy)
        }

        if let r3dURL = makeTemporaryR3DLink(for: video.url, in: temporaryDirectory) {
            return VideoPreviewSource(url: r3dURL, kind: .temporaryR3D)
        }

        return VideoPreviewSource(url: video.url, kind: .original)
    }

    public static func resolvePreviewSource(
        for video: VideoItem,
        proxyVideo: VideoItem?,
        temporaryDirectory: URL
    ) -> VideoPreviewSource {
        guard video.isConvertibleSource else {
            return VideoPreviewSource(url: video.url, kind: .original)
        }

        if let proxyVideo {
            return VideoPreviewSource(url: proxyVideo.url, kind: .proxy)
        }

        if let r3dURL = makeTemporaryR3DLink(for: video.url, in: temporaryDirectory) {
            return VideoPreviewSource(url: r3dURL, kind: .temporaryR3D)
        }

        return VideoPreviewSource(url: video.url, kind: .original)
    }

    public static func makePreviewIndex(for videos: [VideoItem]) -> VideoPreviewIndex {
        let proxyCandidates = videos.filter {
            !$0.isConvertibleSource && playableProxyExtensions.contains($0.url.pathExtension.lowercased())
        }
        let candidatesByDirectory = Dictionary(grouping: proxyCandidates) {
            $0.url.deletingLastPathComponent().standardizedFileURL.path
        }

        var proxyVideosBySourcePath: [String: VideoItem] = [:]

        for source in videos where source.isConvertibleSource {
            let sourcePath = source.url.standardizedFileURL.path
            let sourceDirectoryPath = source.url.deletingLastPathComponent().standardizedFileURL.path
            let sourceKey = matchingKey(for: source.url)
            let proxyVideo = candidatesByDirectory[sourceDirectoryPath]?
                .map { candidate in
                    (candidate, proxyScore(candidateURL: candidate.url, sourceURL: source.url, sourceKey: sourceKey))
                }
                .filter { $0.1 > 0 }
                .sorted {
                    if $0.1 == $1.1 {
                        return $0.0.fileSize < $1.0.fileSize
                    }
                    return $0.1 > $1.1
                }
                .first?
                .0

            if let proxyVideo {
                proxyVideosBySourcePath[sourcePath] = proxyVideo
            }
        }

        let foldedProxyPaths = Set(proxyVideosBySourcePath.values.map { $0.url.standardizedFileURL.path })
        let visibleVideos = videos.filter { !foldedProxyPaths.contains($0.url.standardizedFileURL.path) }

        return VideoPreviewIndex(
            visibleVideos: visibleVideos,
            proxyVideosBySourcePath: proxyVideosBySourcePath
        )
    }

    public static func proxyVideo(for video: VideoItem, in videos: [VideoItem]) -> VideoItem? {
        guard video.isConvertibleSource else { return nil }

        let sourceDirectory = video.url.deletingLastPathComponent().standardizedFileURL
        let sourceKey = matchingKey(for: video.url)

        return videos
            .filter { candidate in
                !candidate.isConvertibleSource
                    && playableProxyExtensions.contains(candidate.url.pathExtension.lowercased())
                    && candidate.url.deletingLastPathComponent().standardizedFileURL == sourceDirectory
            }
            .map { candidate in
                (candidate, proxyScore(candidateURL: candidate.url, sourceURL: video.url, sourceKey: sourceKey))
            }
            .filter { $0.1 > 0 }
            .sorted {
                if $0.1 == $1.1 {
                    return $0.0.fileSize < $1.0.fileSize
                }
                return $0.1 > $1.1
            }
            .first?
            .0
    }

    public static func isFoldedProxy(_ candidate: VideoItem, in videos: [VideoItem]) -> Bool {
        guard !candidate.isConvertibleSource,
              playableProxyExtensions.contains(candidate.url.pathExtension.lowercased())
        else {
            return false
        }

        return videos
            .filter(\.isConvertibleSource)
            .contains { source in
                proxyVideo(for: source, in: videos)?.url == candidate.url
            }
    }

    private static func proxyScore(candidateURL: URL, sourceURL: URL, sourceKey: String) -> Int {
        let candidateKey = matchingKey(for: candidateURL)
        let candidateStem = candidateURL.deletingPathExtension().lastPathComponent.lowercased()
        let sourceStem = sourceURL.deletingPathExtension().lastPathComponent.lowercased()
        var score = 0

        if candidateKey == sourceKey {
            score += 100
        }
        if candidateStem.contains("proxy") {
            score += 30
        }
        if sourceStem.contains(candidateStem) || candidateStem.contains(sourceStem) {
            score += 10
        }

        return score
    }

    private static func matchingKey(for url: URL) -> String {
        url.deletingPathExtension()
            .lastPathComponent
            .lowercased()
            .split { character in
                character == "_" || character == "-" || character == "." || character == " "
            }
            .filter { !ignoredStemTokens.contains(String($0)) }
            .joined()
    }

    private static func makeTemporaryR3DLink(for sourceURL: URL, in temporaryDirectory: URL) -> URL? {
        let fm = FileManager.default
        let directory = temporaryDirectory.appendingPathComponent("Links", isDirectory: true)
        let outputURL = directory
            .appendingPathComponent(temporaryR3DStem(for: sourceURL))
            .appendingPathExtension("R3D")

        do {
            try fm.createDirectory(at: directory, withIntermediateDirectories: true)
            if fm.fileExists(atPath: outputURL.path) {
                return outputURL
            }

            do {
                try fm.linkItem(at: sourceURL, to: outputURL)
            } catch {
                try fm.createSymbolicLink(at: outputURL, withDestinationURL: sourceURL)
            }
            return outputURL
        } catch {
            try? fm.removeItem(at: directory)
            return nil
        }
    }

    private static func temporaryR3DStem(for sourceURL: URL) -> String {
        "\(sourceURL.deletingPathExtension().lastPathComponent)-\(stablePathToken(for: sourceURL))"
    }

    private static func stablePathToken(for url: URL) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in url.standardizedFileURL.path.utf8 {
            hash ^= UInt64(byte)
            hash &*= 1_099_511_628_211
        }
        return String(hash, radix: 16)
    }

    private static let playableProxyExtensions: Set<String> = [
        "mov", "mp4", "m4v", "avi", "mkv", "mts", "m2ts"
    ]

    private static let ignoredStemTokens: Set<String> = [
        "proxy", "preview", "prores", "h264", "h265", "hevc", "sdr", "hdr", "hlg", "raw"
    ]
}
