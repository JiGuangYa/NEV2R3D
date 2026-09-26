import AVKit
import SwiftUI

@MainActor
public struct MediaBrowserView: View {
    @ObservedObject private var controller: MediaBrowserController
    @State private var isManagingLUTs = false
    @State private var isChoosingLUT = false
    @State private var expandedVideoIDs: Set<UUID> = []
    private let isActive: Bool
    private let addToConversion: ([URL]) -> Void

    public init(
        controller: MediaBrowserController,
        isActive: Bool,
        addToConversion: @escaping ([URL]) -> Void
    ) {
        _controller = ObservedObject(wrappedValue: controller)
        self.isActive = isActive
        self.addToConversion = addToConversion
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            folderBar
            LUTToolbar(library: controller.lutLibrary, isManaging: $isManagingLUTs, isChoosing: $isChoosingLUT)
            if let error = controller.lutError {
                Text(verbatim: error).font(.caption).foregroundStyle(.red)
            } else if controller.previewSource != nil && !controller.supportsLUT {
                Text(verbatim: L10n.string(.lutNotApplicable)).font(.caption).foregroundStyle(.secondary)
            }
            browserBody
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(
            MediaKeyboardShortcutView(isActive: isActive && !isManagingLUTs && !isChoosingLUT) { key in
                handleKeyboardShortcut(key)
            }
        )
    }

    private var header: some View {
        Text(verbatim: L10n.string(.mediaTitle))
            .font(.title2.weight(.semibold))
            .foregroundStyle(.primary)
    }

    private var folderBar: some View {
        HStack(spacing: 8) {
            Text(verbatim: L10n.string(.mediaFolderLabel))
                .font(.body.weight(.medium))

            if let folderURL = controller.folderURL {
                Text(folderURL.path(percentEncoded: false))
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.head)
            } else {
                Text(verbatim: L10n.string(.mediaFolderPlaceholder))
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }

            Spacer(minLength: 8)

            if controller.isScanning {
                ProgressView()
                    .controlSize(.small)
            }

            Button {
                Task {
                    await controller.refresh()
                }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.bordered)
            .help(L10n.string(.mediaRefresh))
            .disabled(controller.folderURL == nil || controller.isScanning)

            Button(L10n.string(.mediaSelectFolder)) {
                selectFolder()
            }
            .buttonStyle(.bordered)
        }
    }

    @ViewBuilder
    private var browserBody: some View {
        if controller.folderURL == nil {
            emptyState(text: L10n.string(.mediaFolderPlaceholder), systemImage: "folder")
        } else if controller.visibleVideos.isEmpty && !controller.isScanning {
            emptyState(text: L10n.string(.mediaEmpty), systemImage: "film")
        } else {
            HStack(spacing: 14) {
                clipList
                    .frame(width: 270)

                VStack(spacing: 10) {
                    previewPane
                    previewStatus
                    controlBar
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .frame(maxHeight: .infinity)
        }
    }

    private var clipList: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: L10n.string(.mediaCount, controller.visibleVideos.count))
                .font(.body.weight(.medium))

            List(selection: selection) {
                ForEach(controller.visibleVideos) { video in
                    let proxyVideo = controller.proxyVideo(for: video)
                    MediaVideoRow(
                        video: video,
                        proxyVideo: proxyVideo,
                        isExpanded: expandedVideoIDs.contains(video.id)
                    ) {
                        toggleProxyExpansion(for: video)
                    }
                    .tag(video.id)
                }
            }
            .listStyle(.inset(alternatesRowBackgrounds: true))
        }
        .frame(maxHeight: .infinity)
    }

    private var previewPane: some View {
        ZStack {
            Rectangle()
                .fill(Color.black)

            if controller.selectedVideo == nil {
                VStack(spacing: 10) {
                    Image(systemName: "film")
                        .font(.system(size: 34))
                    Text(verbatim: L10n.string(.mediaNoSelection))
                        .font(.body)
                }
                .foregroundStyle(.secondary)
            } else {
                PlayerPreviewView(player: controller.player)

                if controller.isLoadingPreview {
                    ProgressView()
                        .controlSize(.large)
                        .padding(16)
                        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.secondary.opacity(0.2))
        )
        .aspectRatio(16 / 9, contentMode: .fit)
        .frame(maxWidth: .infinity, minHeight: 320)
    }

    private var previewStatus: some View {
        HStack {
            Image(systemName: previewStatusIcon)
                .frame(width: 16)

            Text(verbatim: previewStatusText)
                .lineLimit(1)
                .truncationMode(.middle)

            Spacer()
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private var controlBar: some View {
        HStack(spacing: 10) {
            Button {
                controller.selectPrevious()
            } label: {
                Label(L10n.string(.mediaPrevious), systemImage: "chevron.left")
            }
            .buttonStyle(.bordered)
            .disabled(!controller.canSelectPrevious)

            Text(positionText)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(minWidth: 64)

            Button {
                controller.selectNext()
            } label: {
                Label(L10n.string(.mediaNext), systemImage: "chevron.right")
            }
            .buttonStyle(.bordered)
            .disabled(!controller.canSelectNext)

            Spacer()

            if let selectedVideo = controller.selectedVideo, selectedVideo.isConvertibleSource {
                Button {
                    addToConversion([selectedVideo.url])
                } label: {
                    Label(L10n.string(.mediaAddSelected), systemImage: "plus")
                }
                .buttonStyle(.borderedProminent)
            }
        }
    }

    private var selection: Binding<UUID?> {
        Binding {
            controller.selectedVideoID
        } set: { newValue in
            controller.selectVideo(id: newValue)
        }
    }

    private var positionText: String {
        guard let selectedIndex = controller.selectedIndex, !controller.visibleVideos.isEmpty else {
            return L10n.string(.progressFormat, 0, controller.visibleVideos.count)
        }

        return L10n.string(.progressFormat, selectedIndex + 1, controller.visibleVideos.count)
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

    private func emptyState(text: String, systemImage: String) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(.regularMaterial)

            VStack(spacing: 10) {
                Image(systemName: systemImage)
                    .font(.system(size: 34))
                Text(verbatim: text)
                    .font(.body)
            }
            .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, minHeight: 360, maxHeight: .infinity)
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

@MainActor
private struct MediaVideoRow: View {
    let video: VideoItem
    let proxyVideo: VideoItem?
    let isExpanded: Bool
    let toggleExpansion: () -> Void

    var body: some View {
        HStack(spacing: 8) {
            disclosureButton
                .frame(width: 18)

            Image(systemName: "film")
                .foregroundStyle(.secondary)
                .frame(width: 18)

            VStack(alignment: .leading, spacing: 2) {
                Text(video.url.lastPathComponent)
                    .font(.body)
                    .lineLimit(1)
                    .truncationMode(.middle)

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

                        Text("\(L10n.string(.mediaProxyLabel)): \(proxyVideo.url.lastPathComponent)")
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
        .padding(.vertical, 2)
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
