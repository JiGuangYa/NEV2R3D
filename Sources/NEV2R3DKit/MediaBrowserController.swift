import AVFoundation
import Foundation

@MainActor
public final class MediaBrowserController: ObservableObject {
    @Published public private(set) var folderURL: URL?
    @Published public private(set) var videos: [VideoItem] = []
    @Published public private(set) var visibleVideos: [VideoItem] = []
    @Published public private(set) var selectedVideoID: UUID?
    @Published public private(set) var isScanning = false
    @Published public private(set) var isLoadingPreview = false
    @Published public private(set) var errorMessage: String?
    @Published public private(set) var previewSource: VideoPreviewSource?
    public let player = AVPlayer()

    private var scanTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var proxyVideosBySourcePath: [String: VideoItem] = [:]
    private let previewTemporaryDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NEV2R3DPreview", isDirectory: true)

    public init() {}

    public var selectedVideo: VideoItem? {
        guard let selectedVideoID else { return nil }
        return visibleVideos.first { $0.id == selectedVideoID }
    }

    public var selectedIndex: Int? {
        guard let selectedVideoID else { return nil }
        return visibleVideos.firstIndex { $0.id == selectedVideoID }
    }

    public var canSelectPrevious: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex > visibleVideos.startIndex
    }

    public var canSelectNext: Bool {
        guard let selectedIndex else { return false }
        return selectedIndex < visibleVideos.index(before: visibleVideos.endIndex)
    }

    public var isPlaying: Bool {
        player.rate != 0
    }

    public func scanFolder(_ url: URL) async {
        scanTask?.cancel()
        previewTask?.cancel()
        player.pause()
        player.replaceCurrentItem(with: nil)
        folderURL = url
        videos = []
        visibleVideos = []
        proxyVideosBySourcePath = [:]
        selectedVideoID = nil
        errorMessage = nil
        previewSource = nil
        isLoadingPreview = false
        isScanning = true
        await clearTemporaryPreviewLinks()

        let task = Task { [weak self] in
            let scanResult = await Task.detached(priority: .utility) {
                let items = VideoScanner.scan(directory: url)
                let index = VideoPreviewResolver.makePreviewIndex(for: items)
                return (items, index)
            }.value

            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.finishScan(items: scanResult.0, previewIndex: scanResult.1)
        }

        scanTask = task
        await task.value
    }

    public func refresh() async {
        guard let folderURL else { return }
        await scanFolder(folderURL)
    }

    public func selectVideo(id: UUID?) {
        guard selectedVideoID != id else { return }
        let shouldContinuePlaying = isPlaying
        selectedVideoID = id
        loadSelectedVideo(autoplay: shouldContinuePlaying)
    }

    public func selectPrevious() {
        guard canSelectPrevious, let selectedIndex else { return }
        selectVideo(id: visibleVideos[visibleVideos.index(before: selectedIndex)].id)
    }

    public func selectNext() {
        guard canSelectNext, let selectedIndex else { return }
        selectVideo(id: visibleVideos[visibleVideos.index(after: selectedIndex)].id)
    }

    public func togglePlayback() {
        guard player.currentItem != nil else { return }

        if isPlaying {
            player.pause()
        } else {
            player.play()
        }
    }

    public func proxyVideo(for video: VideoItem) -> VideoItem? {
        proxyVideosBySourcePath[video.url.standardizedFileURL.path]
    }

    private func finishScan(items: [VideoItem], previewIndex: VideoPreviewIndex) {
        videos = items
        visibleVideos = previewIndex.visibleVideos
        proxyVideosBySourcePath = previewIndex.proxyVideosBySourcePath
        selectedVideoID = visibleVideos.first?.id
        isScanning = false

        if visibleVideos.isEmpty {
            errorMessage = L10n.string(.mediaEmpty)
        }

        loadSelectedVideo(autoplay: false)
    }

    private func loadSelectedVideo(autoplay: Bool) {
        previewTask?.cancel()
        player.pause()

        guard let selectedVideo else {
            player.replaceCurrentItem(with: nil)
            previewSource = nil
            isLoadingPreview = false
            return
        }

        player.replaceCurrentItem(with: nil)
        previewSource = nil
        isLoadingPreview = true

        let proxyVideo = proxyVideo(for: selectedVideo)
        let temporaryDirectory = previewTemporaryDirectory
        let selectedVideoID = selectedVideo.id

        let task = Task { [weak self] in
            let source = await Task.detached(priority: .userInitiated) {
                VideoPreviewResolver.resolvePreviewSource(
                    for: selectedVideo,
                    proxyVideo: proxyVideo,
                    temporaryDirectory: temporaryDirectory
                )
            }.value

            guard !Task.isCancelled else { return }
            guard let self else { return }
            self.applyPreviewSource(source, selectedVideoID: selectedVideoID, autoplay: autoplay)
        }
        previewTask = task
    }

    private func applyPreviewSource(_ source: VideoPreviewSource, selectedVideoID: UUID, autoplay: Bool) {
        guard self.selectedVideoID == selectedVideoID else { return }

        previewSource = source
        player.replaceCurrentItem(with: AVPlayerItem(url: source.url))
        player.seek(to: .zero)
        isLoadingPreview = false

        if autoplay {
            player.play()
        }
    }

    private func clearTemporaryPreviewLinks() async {
        let previewTemporaryDirectory = previewTemporaryDirectory
        await Task.detached(priority: .utility) {
            try? FileManager.default.removeItem(at: previewTemporaryDirectory)
        }.value
    }
}
