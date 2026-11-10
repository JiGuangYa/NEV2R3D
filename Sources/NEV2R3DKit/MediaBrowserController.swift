import AVFoundation
import Foundation
import Observation

@MainActor
@Observable
public final class MediaBrowserController {
    public private(set) var folderURL: URL?
    public private(set) var visibleVideos: [VideoItem] = []
    public private(set) var selectedVideoID: UUID?
    public private(set) var isScanning = false
    public private(set) var isLoadingPreview = false
    public private(set) var errorMessage: String?
    public private(set) var previewSource: VideoPreviewSource?
    public let player = AVPlayer()
    package let lutLibrary = LUTLibraryController()
    package private(set) var lutError: String?
    private var lutTask: Task<Void, Never>?
    private var lutRevision = UUID()
    private var playerObservation: NSKeyValueObservation?

    package var supportsLUT: Bool {
        guard let source = previewSource else { return false }
        return ["mp4", "mov", "m4v"].contains(source.url.pathExtension.lowercased())
    }

    private var scanTask: Task<Void, Never>?
    private var previewTask: Task<Void, Never>?
    private var proxyVideosBySourcePath: [String: VideoItem] = [:]
    private let previewTemporaryDirectory = MediaBrowserController.previewTemporaryDirectory

    package nonisolated static let previewTemporaryDirectory = FileManager.default.temporaryDirectory
        .appendingPathComponent("NEV2R3DPreview", isDirectory: true)

    /// Preview links can be hard links, which would keep a deleted original's space in use, so
    /// they are removed at launch and quit rather than left for the system to purge.
    package nonisolated static func removeTemporaryPreviewLinks(in directory: URL = previewTemporaryDirectory) {
        try? FileManager.default.removeItem(at: directory)
    }

    public init() {
        lutLibrary.onChange = { [weak self] in self?.updateLUT() }
    }

    private func updateLUT() {
        lutTask?.cancel()
        lutRevision = UUID()
        let revision = lutRevision
        lutError = nil
        guard let item = player.currentItem else { return }
        guard supportsLUT, lutLibrary.state.enabled, let id = lutLibrary.state.selectedID else {
            item.videoComposition = nil
            refreshPausedFrame(item)
            return
        }
        lutTask = Task { [weak self] in
            guard let self else { return }
            do {
                let cube = try await lutLibrary.store.cube(id: id)
                guard !Task.isCancelled, lutRevision == revision, player.currentItem === item else { return }
                let composition = try await LUTVideoComposition.make(asset: item.asset, cube: cube) { [weak self] in
                    Task { @MainActor [weak self] in self?.handleLUTFailure(revision: revision) }
                }
                guard !Task.isCancelled, lutRevision == revision, player.currentItem === item else { return }
                item.videoComposition = composition
                refreshPausedFrame(item)
            } catch {
                guard lutRevision == revision else { return }
                item.videoComposition = nil
                lutError = error.localizedDescription
                refreshPausedFrame(item)
            }
        }
    }

    private func refreshPausedFrame(_ item: AVPlayerItem) {
        guard player.rate == 0 else { return }
        let time = item.currentTime()
        if time.isNumeric { item.seek(to: time, toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil) }
    }

    private func handleLUTFailure(revision: UUID) {
        guard lutRevision == revision, let item = player.currentItem else { return }
        lutRevision = UUID()
        item.videoComposition = nil
        lutError = L10n.string(.lutRenderError)
        refreshPausedFrame(item)
    }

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
        lutTask?.cancel()
        lutRevision = UUID()
        player.pause()
        player.replaceCurrentItem(with: nil)
        folderURL = url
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

    /// The sidebar list's selection; choosing a row loads it like `selectVideo(id:)`.
    package var listSelection: UUID? {
        get { selectedVideoID }
        set { selectVideo(id: newValue) }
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
        lutTask?.cancel()
        lutRevision = UUID()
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
        let item = AVPlayerItem(url: source.url)
        player.replaceCurrentItem(with: item)
        playerObservation = item.observe(\.status, options: [.new]) { [weak self] item, _ in
            guard item.status == .failed else { return }
            Task { @MainActor [weak self] in
                guard let self, self.player.currentItem === item else { return }
                self.lutError = item.error?.localizedDescription ?? L10n.string(.lutRenderError)
                if item.videoComposition != nil {
                    let replacement = AVPlayerItem(url: source.url)
                    let time = item.currentTime()
                    let rate = self.player.rate
                    self.player.replaceCurrentItem(with: replacement)
                    if time.isNumeric { self.player.seek(to: time) }
                    if rate != 0 { self.player.playImmediately(atRate: rate) }
                }
            }
        }
        updateLUT()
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
