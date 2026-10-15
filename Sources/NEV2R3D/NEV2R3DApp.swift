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
                .onAppear {
                    appDelegate.controller = controller
                }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultSize(width: WindowMetrics.defaultWidth, height: WindowMetrics.defaultHeight)
        .commands {
            CommandGroup(replacing: .appSettings) {}
        }
    }
}

final class NEV2R3DAppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: ConversionController?

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MediaBrowserController.removeTemporaryPreviewLinks()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MediaBrowserController.removeTemporaryPreviewLinks()
    }

    // Cancelling first lets the running copy remove its partial file before the app exits.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let controller, controller.isConverting else { return .terminateNow }
        guard QuitConfirmation.confirmQuittingDuringConversion() else { return .terminateCancel }

        Task {
            await controller.cancelConversionAndWait()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
