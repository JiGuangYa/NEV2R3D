import AppKit
import NEV2R3DKit
import SwiftUI

@main
struct NEV2R3DApp: App {
    @NSApplicationDelegateAdaptor(NEV2R3DAppDelegate.self) private var appDelegate
    @StateObject private var controller = ConversionController()
    @StateObject private var updater = UpdateController()

    var body: some Scene {
        Window(L10n.string(.appTitle), id: "main") {
            MainView(controller: controller, updater: updater)
                .onAppear {
                    appDelegate.controller = controller
                    appDelegate.updater = updater
                    updater.start()
                }
        }
        .windowToolbarStyle(.unified)
        .windowResizability(.contentMinSize)
        .defaultSize(width: WindowMetrics.defaultWidth, height: WindowMetrics.defaultHeight)
        .commands {
            CommandGroup(replacing: .appSettings) {}
            CommandGroup(after: .appInfo) {
                Button(L10n.string(.updateCheck)) {
                    updater.checkForUpdates()
                }
                .disabled(!updater.isEnabled || updater.isChecking)
            }
            MainTabCommands()
            CommandGroup(replacing: .newItem) {
                Button(L10n.string(.dropZoneSelectFiles)) {
                    addFiles(FilePanels.chooseFiles())
                }
                .keyboardShortcut("o")

                Button(L10n.string(.dropZoneSelectFolder)) {
                    addFiles(FilePanels.chooseFolders())
                }
                .keyboardShortcut("o", modifiers: [.command, .shift])
            }
        }
    }

    private func addFiles(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        Task {
            await controller.addFiles(urls: urls)
        }
    }
}

final class NEV2R3DAppDelegate: NSObject, NSApplicationDelegate {
    weak var controller: ConversionController? {
        didSet {
            addPendingOpenedFiles()
        }
    }
    weak var updater: UpdateController?

    // Files opened from Finder or dropped on the Dock icon can arrive before the window exists.
    private var pendingOpenedFiles: [URL] = []

    func application(_ application: NSApplication, open urls: [URL]) {
        pendingOpenedFiles.append(contentsOf: urls)
        addPendingOpenedFiles()
    }

    private func addPendingOpenedFiles() {
        guard let controller, !pendingOpenedFiles.isEmpty else { return }
        let urls = pendingOpenedFiles
        pendingOpenedFiles.removeAll()
        Task {
            await controller.addFiles(urls: urls)
        }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        true
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        MediaBrowserController.removeTemporaryPreviewLinks()
    }

    func applicationWillTerminate(_ notification: Notification) {
        MediaBrowserController.removeTemporaryPreviewLinks()
        updater?.installReadyUpdateOnQuit()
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
