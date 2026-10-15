import AppKit

package enum QuitConfirmation {
    @MainActor
    package static func confirmQuittingDuringConversion() -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string(.quitTitle)
        alert.informativeText = L10n.string(.quitMessage)
        alert.addButton(withTitle: L10n.string(.quitContinue))
        let quitButton = alert.addButton(withTitle: L10n.string(.quitConfirm))
        quitButton.hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
    }
}
