import AVKit
import SwiftUI

@MainActor
public struct MediaBrowserView: View {
    @ObservedObject private var controller: MediaBrowserController
    @State private var isManagingLUTs = false
    @State private var isChoosingLUT = false
    @State private var expandedVideoIDs: Set<UUID> = []
    private let isActive: Bool
    private let queuedSourcePaths: Set<String>
    private let convertedSourcePaths: Set<String>
    private let addToConversion: ([URL]) -> Void

    /// `queuedSourcePaths` and `convertedSourcePaths` mark clips already in the conversion list.
    public init(
        controller: MediaBrowserController,
        isActive: Bool,
        queuedSourcePaths: Set<String> = [],
        convertedSourcePaths: Set<String> = [],
        addToConversion: @escaping ([URL]) -> Void
    ) {
        _controller = ObservedObject(wrappedValue: controller)
        self.isActive = isActive
        self.queuedSourcePaths = queuedSourcePaths
        self.convertedSourcePaths = convertedSourcePaths
        self.addToConversion = addToConversion
    }

    public var body: some View {
        NavigationSplitView {
            sidebar
                .navigationSplitViewColumnWidth(min: 220, ideal: 270, max: 360)
        } detail: {
            detail
        }
        .toolbar(removing: .title)
        .toolbar {
            toolbarContent
        }
        .background(
            MediaKeyboardShortcutView(isActive: isActive && !isManagingLUTs && !isChoosingLUT) { key in
                handleKeyboardShortcut(key)
            }
        )
    }

    @ViewBuilder
    private var sidebar: some View {
        if controller.folderURL == nil {
            ContentUnavailableView {
                Label(L10n.string(.mediaFolderPlaceholder), systemImage: "folder")
            } actions: {
                Button(L10n.string(.mediaSelectFolder)) {
                    selectFolder()
                }
                .buttonStyle(.glass)
            }
        } else if controller.visibleVideos.isEmpty {
            if controller.isScanning {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ContentUnavailableView(L10n.string(.mediaEmpty), systemImage: "film")
            }
        } else {
            List(selection: selection) {
                Section {
                    ForEach(controller.visibleVideos) { video in
                        MediaVideoRow(
                            video: video,
                            proxyVideo: controller.proxyVideo(for: video),
                            isExpanded: expandedVideoIDs.contains(video.id),
                            marker: marker(for: video)
                        ) {
                            toggleProxyExpansion(for: video)
                        }
                        .tag(video.id)
                    }
                } header: {
                    HStack(spacing: 8) {
                        Text(verbatim: listHeader)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 4)

                        if !clipsToAdd.isEmpty {
                            Button(L10n.string(.mediaAddAll, clipsToAdd.count)) {
                                addToConversion(clipsToAdd)
                            }
                            .buttonStyle(.borderless)
                            .controlSize(.small)
                            .help(L10n.string(.mediaAddAll, clipsToAdd.count))
                        }
                    }
                }
            }
            .listStyle(.sidebar)
        }
    }

    @ViewBuilder
    private var detail: some View {
        if controller.selectedVideo == nil {
            ContentUnavailableView(L10n.string(.mediaNoSelection), systemImage: "film")
        } else {
            ZStack {
                PlayerPreviewView(player: controller.player)
                    .background(Color.black)
                    .backgroundExtensionEffect()

                // Top trailing: AVPlayerView keeps its own controls in the top-leading corner.
                VStack(alignment: .trailing, spacing: 8) {
                    clipNavigation
                    previewStatusBadge
                }
                .padding(14)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)

                if controller.isLoadingPreview {
                    ProgressView()
                        .controlSize(.large)
                        .padding(18)
                        .glassEffect(.regular, in: .circle)
                }
            }
        }
    }

    private var clipNavigation: some View {
        HStack(spacing: 4) {
            Button {
                controller.selectPrevious()
            } label: {
                Image(systemName: "chevron.up")
                    .frame(width: 24, height: 24)
            }
            .disabled(!controller.canSelectPrevious)
            .help(L10n.string(.mediaPrevious))
            .accessibilityLabel(L10n.string(.mediaPrevious))

            Text(verbatim: positionText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)

            Button {
                controller.selectNext()
            } label: {
                Image(systemName: "chevron.down")
                    .frame(width: 24, height: 24)
            }
            .disabled(!controller.canSelectNext)
            .help(L10n.string(.mediaNext))
            .accessibilityLabel(L10n.string(.mediaNext))
        }
        .buttonStyle(.borderless)
        .padding(.horizontal, 6)
        .padding(.vertical, 3)
        .glassEffect(.regular.interactive(), in: .capsule)
    }

    private var previewStatusBadge: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label {
                Text(verbatim: previewStatusText)
                    .lineLimit(1)
                    .truncationMode(.middle)
            } icon: {
                Image(systemName: previewStatusIcon)
            }

            if let error = controller.lutError {
                Text(verbatim: error)
                    .foregroundStyle(.red)
            } else if controller.previewSource != nil && !controller.supportsLUT {
                Text(verbatim: L10n.string(.lutNotApplicable))
                    .foregroundStyle(.secondary)
            }
        }
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
        .glassEffect(.regular, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button {
                selectFolder()
            } label: {
                Label(L10n.string(.mediaSelectFolder), systemImage: "folder")
            }
            .help(controller.folderURL?.path(percentEncoded: false) ?? L10n.string(.mediaSelectFolder))

            Button {
                Task {
                    await controller.refresh()
                }
            } label: {
                Label(L10n.string(.mediaRefresh), systemImage: "arrow.clockwise")
            }
            .help(L10n.string(.mediaRefresh))
            .disabled(controller.folderURL == nil || controller.isScanning)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            LUTToggle(library: controller.lutLibrary)
            LUTPickerButton(
                library: controller.lutLibrary,
                isChoosing: $isChoosingLUT,
                isManaging: $isManagingLUTs
            )
        }

        ToolbarSpacer(.fixed, placement: .primaryAction)

        ToolbarItem(placement: .primaryAction) {
            Button {
                if let selectedVideo = controller.selectedVideo {
                    addToConversion([selectedVideo.url])
                }
            } label: {
                Label(L10n.string(.mediaAddSelected), systemImage: "plus")
                    .labelStyle(.titleAndIcon)
            }
            .buttonStyle(.glassProminent)
            .disabled(controller.selectedVideo?.isConvertibleSource != true)
        }
    }

    private var selection: Binding<UUID?> {
        Binding {
            controller.selectedVideoID
        } set: { newValue in
            controller.selectVideo(id: newValue)
        }
    }

    /// NEV clips in this folder that aren't in the conversion list yet.
    private var clipsToAdd: [URL] {
        controller.visibleVideos
            .filter { $0.isConvertibleSource && !queuedSourcePaths.contains($0.url.path) }
            .map(\.url)
    }

    private func marker(for video: VideoItem) -> ClipMarker? {
        if convertedSourcePaths.contains(video.url.path) {
            return .converted
        }
        return queuedSourcePaths.contains(video.url.path) ? .queued : nil
    }

    private var listHeader: String {
        let count = L10n.string(.mediaCount, controller.visibleVideos.count)
        guard let folderURL = controller.folderURL else { return count }
        return "\(folderURL.lastPathComponent) · \(count)"
    }

    private var positionText: String {
        let index = controller.selectedIndex.map { $0 + 1 } ?? 0
        return L10n.string(.progressFormat, index, controller.visibleVideos.count)
    }

    private var previewStatusText: String {
        if controller.isLoadingPreview {
            return L10n.string(.mediaPreviewLoading)
        }

        guard let previewSource = controller.previewSource else {
            return L10n.string(.mediaNoSelection)
        }

        switch previewSource.kind {
        case .original:
            return L10n.string(.mediaPreviewOriginal)
        case .proxy:
            return L10n.string(.mediaPreviewProxy, previewSource.url.lastPathComponent)
        case .temporaryR3D:
            return L10n.string(.mediaPreviewR3D)
        }
    }

    private var previewStatusIcon: String {
        if controller.isLoadingPreview {
            return "hourglass"
        }

        guard let previewSource = controller.previewSource else { return "film" }

        switch previewSource.kind {
        case .original:
            return "film"
        case .proxy:
            return "rectangle.on.rectangle"
        case .temporaryR3D:
            return "link"
        }
    }

    private func selectFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.canCreateDirectories = false

        if panel.runModal() == .OK, let url = panel.url {
            Task {
                await controller.scanFolder(url)
            }
        }
    }

    private func handleKeyboardShortcut(_ key: MediaKeyboardShortcut) {
        switch key {
        case .space:
            controller.togglePlayback()
        case .up:
            controller.selectPrevious()
        case .down:
            controller.selectNext()
        }
    }

    private func toggleProxyExpansion(for video: VideoItem) {
        if expandedVideoIDs.contains(video.id) {
            expandedVideoIDs.remove(video.id)
        } else {
            expandedVideoIDs.insert(video.id)
        }
    }
}

private enum ClipMarker {
    case queued
    case converted
}

@MainActor
private struct MediaVideoRow: View {
    let video: VideoItem
    let proxyVideo: VideoItem?
    let isExpanded: Bool
    let marker: ClipMarker?
    let toggleExpansion: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            disclosureButton
                .frame(width: 12)

            ClipThumbnail(url: thumbnailURL)

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(video.url.lastPathComponent)
                        .font(.body)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    if let marker {
                        Text(verbatim: L10n.string(marker == .converted ? .mediaConverted : .cardAdded))
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(marker == .converted ? Color.green : Color.secondary)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(
                                (marker == .converted ? Color.green : Color.secondary).opacity(0.15),
                                in: Capsule()
                            )
                    }
                }

                HStack(spacing: 6) {
                    Text(video.url.deletingLastPathComponent().lastPathComponent)
                        .lineLimit(1)
                        .truncationMode(.middle)

                    Text(FileListView.sizeFormatter.string(fromByteCount: video.fileSize))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let proxyVideo, isExpanded {
                    HStack(spacing: 6) {
                        Image(systemName: "rectangle.on.rectangle")
                            .font(.caption2)

                        Text(verbatim: "\(L10n.string(.mediaProxyLabel)): \(proxyVideo.url.lastPathComponent)")
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Text(FileListView.sizeFormatter.string(fromByteCount: proxyVideo.fileSize))
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
            }
        }
        .padding(.vertical, 3)
    }

    // NEV itself can't be decoded here, so its proxy stands in.
    private var thumbnailURL: URL? {
        if let proxyVideo {
            return proxyVideo.url
        }
        return ["mov", "mp4", "m4v"].contains(video.url.pathExtension.lowercased()) ? video.url : nil
    }

    @ViewBuilder
    private var disclosureButton: some View {
        if proxyVideo == nil {
            Color.clear
        } else {
            Button {
                toggleExpansion()
            } label: {
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .help(L10n.string(.mediaProxyLabel))
        }
    }
}

@MainActor
private struct ClipThumbnail: View {
    let url: URL?
    @State private var thumbnail: VideoThumbnail?

    var body: some View {
        RoundedRectangle(cornerRadius: 6, style: .continuous)
            .fill(Color.secondary.opacity(0.18))
            .overlay {
                if let image = thumbnail?.image {
                    Image(decorative: image, scale: 1)
                        .resizable()
                        .aspectRatio(contentMode: .fill)
                } else {
                    Image(systemName: "film")
                        .foregroundStyle(.secondary)
                }
            }
            .overlay(alignment: .bottomTrailing) {
                if let duration = thumbnail?.duration {
                    Text(Duration.seconds(duration).formatted(.time(pattern: .minuteSecond)))
                        .font(.system(size: 9, weight: .semibold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 1)
                        .background(.black.opacity(0.55), in: Capsule())
                        .padding(3)
                }
            }
            .frame(width: 64, height: 36)
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .task(id: url) {
                thumbnail = nil
                if let url {
                    thumbnail = await VideoThumbnailProvider.shared.thumbnail(for: url)
                }
            }
            .accessibilityHidden(true)
    }
}

private struct PlayerPreviewView: NSViewRepresentable {
    let player: AVPlayer

    func makeNSView(context: Context) -> AVPlayerView {
        let view = AVPlayerView()
        view.controlsStyle = .default
        view.videoGravity = .resizeAspect
        view.player = player
        return view
    }

    func updateNSView(_ nsView: AVPlayerView, context: Context) {
        if nsView.player !== player {
            nsView.player = player
        }
    }

    static func dismantleNSView(_ nsView: AVPlayerView, coordinator: ()) {
        nsView.player?.pause()
        nsView.player = nil
    }
}

private enum MediaKeyboardShortcut {
    case space
    case up
    case down
}

private struct MediaKeyboardShortcutView: NSViewRepresentable {
    let isActive: Bool
    let action: (MediaKeyboardShortcut) -> Void

    func makeNSView(context: Context) -> ShortcutMonitorView {
        let view = ShortcutMonitorView()
        view.isActive = isActive
        view.action = action
        return view
    }

    func updateNSView(_ nsView: ShortcutMonitorView, context: Context) {
        nsView.isActive = isActive
        nsView.action = action
    }

    static func dismantleNSView(_ nsView: ShortcutMonitorView, coordinator: ()) {
        nsView.stopMonitoring()
    }
}

private final class ShortcutMonitorView: NSView {
    var isActive = false
    var action: ((MediaKeyboardShortcut) -> Void)?
    private var monitor: Any?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()

        if window == nil {
            stopMonitoring()
        } else {
            startMonitoring()
        }
    }

    func stopMonitoring() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }

    private func startMonitoring() {
        guard monitor == nil else { return }

        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self,
                  self.isActive,
                  self.window != nil,
                  NSApp.keyWindow === self.window,
                  !(self.window?.firstResponder is NSTextView),
                  self.window?.attachedSheet == nil,
                  event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
                  let shortcut = MediaKeyboardShortcut(event: event)
            else {
                return event
            }

            self.action?(shortcut)
            return nil
        }
    }
}

private extension MediaKeyboardShortcut {
    init?(event: NSEvent) {
        switch event.keyCode {
        case 49:
            self = .space
        case 126:
            self = .up
        case 125:
            self = .down
        default:
            return nil
        }
    }
}
