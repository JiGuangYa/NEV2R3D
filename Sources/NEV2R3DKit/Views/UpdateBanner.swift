import AppKit
import SwiftUI

/// Shown above the file list once a newer build has been downloaded and verified.
@MainActor
package struct UpdateBanner: View {
    let update: StagedUpdate
    let currentVersion: String
    let needsPassword: Bool
    let canRestart: Bool
    let restart: () -> Void
    let dismiss: () -> Void

    package var body: some View {
        GlassEffectContainer(spacing: 10) {
            HStack(spacing: 10) {
                HStack(spacing: 10) {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.title3)
                        .foregroundStyle(.tint)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(verbatim: L10n.string(.updateReady, update.manifest.version))
                            .font(.callout.weight(.semibold))
                            .lineLimit(1)
                        Text(verbatim: L10n.string(needsPassword ? .updatePasswordDetail : .updateReadyDetail, currentVersion))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .glassEffect(.regular, in: .capsule)
                .help(update.manifest.notes ?? "")

                Spacer(minLength: 0)

                Button(action: restart) {
                    Label(L10n.string(.updateRestart), systemImage: "arrow.clockwise")
                }
                .buttonStyle(.glassProminent)
                .disabled(!canRestart)

                Button(action: dismiss) {
                    Image(systemName: "xmark")
                }
                .buttonStyle(.glass)
                .buttonBorderShape(.circle)
                .help(L10n.string(.cardDismiss))
                .accessibilityLabel(L10n.string(.cardDismiss))
            }
            .controlSize(.large)
        }
    }
}

@MainActor
package enum UpdateAlerts {
    package static func confirmRestart(for update: StagedUpdate, needsPassword: Bool) -> Bool {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateReady, update.manifest.version)
        var message = L10n.string(needsPassword ? .updateReadyPasswordMessage : .updateReadyMessage)
        if let notes = update.manifest.notes, !notes.isEmpty {
            message += "\n\n" + notes
        }
        alert.informativeText = message
        alert.addButton(withTitle: L10n.string(.updateRestart))
        alert.addButton(withTitle: L10n.string(.updateLater))
        return alert.runModal() == .alertFirstButtonReturn
    }

    package static func showUpToDate(version: String) {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateUpToDateTitle)
        alert.informativeText = L10n.string(.updateUpToDateMessage, version)
        alert.runModal()
    }

    package static func showMoveToApplications() {
        let alert = NSAlert()
        alert.messageText = L10n.string(.updateFailedTitle)
        alert.informativeText = L10n.string(.updateMoveToApplications)
        alert.runModal()
    }

    package static func showFailure(_ error: Error) {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.string(.updateFailedTitle)
        alert.informativeText = error.localizedDescription
        alert.runModal()
    }
}
