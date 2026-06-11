import AppKit
import NEV2R3DKit
import SwiftUI

@main
struct NEV2R3DApp: App {
    @NSApplicationDelegateAdaptor(NEV2R3DAppDelegate.self) private var appDelegate
    @StateObject private var controller = ConversionController()

    var body: some Scene {
        WindowGroup(L10n.string(.appTitle)) {
            MainView(controller: controller)
        }
        .windowResizability(.contentSize)
        .defaultSize(width: WindowMetrics.defaultWidth, height: WindowMetrics.defaultHeight)
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

final class NEV2R3DAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }
}
