import SwiftUI

@MainActor
public struct MainView: View {
    @ObservedObject private var controller: ConversionController
    @ObservedObject private var updater: UpdateController
    @StateObject private var mediaBrowserController: MediaBrowserController
    @StateObject private var cardMonitor: CardMonitor
    @State private var selectedTab: MainTab = .convert

    public init(controller: ConversionController, updater: UpdateController) {
        _controller = ObservedObject(wrappedValue: controller)
        _updater = ObservedObject(wrappedValue: updater)
        _mediaBrowserController = StateObject(wrappedValue: MediaBrowserController())
        _cardMonitor = StateObject(wrappedValue: CardMonitor())
    }

    public var body: some View {
        Group {
            switch selectedTab {
            case .convert:
                ConversionView(controller: controller, cardMonitor: cardMonitor, updater: updater)
            case .media:
                MediaBrowserView(
                    controller: mediaBrowserController,
                    isActive: true,
                    queuedSourcePaths: Set(controller.items.map(\.sourceURL.path)),
                    convertedSourcePaths: Set(
                        controller.items
                            .filter { $0.status == .verified || $0.status == .completed || $0.status == .skipped }
                            .map(\.sourceURL.path)
                    )
                ) { urls in
                    Task {
                        await controller.addFiles(urls: urls)
                    }
                    selectedTab = .convert
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .principal) {
                tabPicker
            }
        }
        .frame(
            minWidth: WindowMetrics.minimumWidth,
            idealWidth: WindowMetrics.defaultWidth,
            maxWidth: .infinity,
            minHeight: WindowMetrics.minimumHeight,
            idealHeight: WindowMetrics.defaultHeight,
            maxHeight: .infinity
        )
        .background(WindowCloseGuard(isClosable: !controller.isConverting))
        .focusedSceneValue(\.mainTab, $selectedTab)
        .onAppear {
            CompletionNotifier.requestAuthorization()
            cardMonitor.start()
        }
        // Connecting or ejecting a drive can bring the output or backup back, or take it away.
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didMountNotification)) { _ in
            controller.refreshStoragePreflight()
        }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didUnmountNotification)) { _ in
            controller.refreshStoragePreflight()
        }
    }

    @ViewBuilder
    private var tabPicker: some View {
        let picker = Picker(selection: $selectedTab) {
            Label(L10n.string(.tabConvert), systemImage: "arrow.triangle.2.circlepath")
                .labelStyle(.titleAndIcon)
                .tag(MainTab.convert)
            Label(L10n.string(.tabMedia), systemImage: "film.stack")
                .labelStyle(.titleAndIcon)
                .tag(MainTab.media)
        } label: {
            Text(verbatim: L10n.string(.appTitle))
        }
        .labelsHidden()

        if #available(macOS 27, *) {
            picker.pickerStyle(.tabs)
        } else {
            picker.pickerStyle(.segmented)
        }
    }
}

package enum MainTab: Hashable {
    case convert
    case media
}

extension FocusedValues {
    @Entry package var mainTab: Binding<MainTab>?
}

/// ⌘1 / ⌘2 in the View menu, so the pages can be switched from the keyboard.
package struct MainTabCommands: Commands {
    @FocusedBinding(\.mainTab) private var mainTab

    package init() {}

    package var body: some Commands {
        CommandGroup(before: .toolbar) {
            Button(L10n.string(.tabConvert)) {
                mainTab = .convert
            }
            .keyboardShortcut("1")
            .disabled(mainTab == nil)

            Button(L10n.string(.tabMedia)) {
                mainTab = .media
            }
            .keyboardShortcut("2")
            .disabled(mainTab == nil)

            Divider()
        }
    }
}

/// Closing the window quits the app, so it is disabled while a conversion is running; ⌘Q still
/// works and asks first.
private struct WindowCloseGuard: NSViewRepresentable {
    let isClosable: Bool

    func makeNSView(context: Context) -> CloseGuardView {
        let view = CloseGuardView()
        view.isClosable = isClosable
        return view
    }

    func updateNSView(_ nsView: CloseGuardView, context: Context) {
        nsView.isClosable = isClosable
    }
}

private final class CloseGuardView: NSView {
    var isClosable = true {
        didSet {
            apply()
        }
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        apply()
    }

    private func apply() {
        guard let window else { return }
        if isClosable {
            window.styleMask.insert(.closable)
        } else {
            window.styleMask.remove(.closable)
        }
    }
}
