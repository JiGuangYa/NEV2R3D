import SwiftUI

@MainActor
public struct MainView: View {
    @ObservedObject private var controller: ConversionController
    @StateObject private var mediaBrowserController: MediaBrowserController
    @StateObject private var cardMonitor: CardMonitor
    @State private var selectedTab: MainTab = .convert

    public init(controller: ConversionController) {
        _controller = ObservedObject(wrappedValue: controller)
        _mediaBrowserController = StateObject(wrappedValue: MediaBrowserController())
        _cardMonitor = StateObject(wrappedValue: CardMonitor())
    }

    public var body: some View {
        Group {
            switch selectedTab {
            case .convert:
                ConversionView(controller: controller, cardMonitor: cardMonitor)
            case .media:
                MediaBrowserView(controller: mediaBrowserController, isActive: true) { urls in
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
        .onAppear {
            CompletionNotifier.requestAuthorization()
            cardMonitor.start()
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

private enum MainTab: Hashable {
    case convert
    case media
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
