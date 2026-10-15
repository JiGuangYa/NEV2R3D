import AppKit

package struct DetectedCard: Identifiable, Sendable, Equatable {
    package let volumeURL: URL
    package let name: String
    package let clipCount: Int
    package let totalBytes: Int64

    package var id: URL { volumeURL }
}

package enum CardInspector {
    /// Nikon cameras record into DCIM, so a volume counts as a card when NEV clips live there.
    package static func inspect(volumeURL: URL) -> DetectedCard? {
        let dcim = volumeURL.appendingPathComponent("DCIM", isDirectory: true)
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: dcim.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            return nil
        }

        let clips = FileScanner.scanFiles(urls: [dcim])
        guard !clips.isEmpty else { return nil }

        let name = (try? volumeURL.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
        return DetectedCard(
            volumeURL: volumeURL.standardizedFileURL,
            name: name ?? volumeURL.lastPathComponent,
            clipCount: clips.count,
            totalBytes: clips.reduce(Int64(0)) { $0 + ($1.fileSize ?? 0) }
        )
    }

    package static func isRemovable(_ volumeURL: URL) -> Bool {
        let values = try? volumeURL.resourceValues(forKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey])
        return values?.volumeIsRemovable == true || values?.volumeIsEjectable == true
    }
}

/// Watches for memory cards being inserted so their clips can be added in one click, and ejects
/// them afterwards.
@MainActor
package final class CardMonitor: ObservableObject {
    @Published package private(set) var cards: [DetectedCard] = []
    @Published package private(set) var importedCardIDs: Set<URL> = []
    @Published package private(set) var ejectingCardID: URL?
    @Published package var errorMessage: String?
    @Published package var isEnabled: Bool {
        didSet {
            defaults.set(isEnabled, forKey: Self.enabledKey)
            if isEnabled {
                scanMountedVolumes()
            } else {
                cards.removeAll()
            }
        }
    }

    private static let enabledKey = "promptsForCards"
    private let defaults: UserDefaults
    private var observers: [NSObjectProtocol] = []
    private var dismissedCardIDs: Set<URL> = []

    package init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        isEnabled = defaults.object(forKey: Self.enabledKey) as? Bool ?? true
    }

    package func start() {
        guard observers.isEmpty else { return }
        let center = NSWorkspace.shared.notificationCenter
        observers.append(center.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated {
                self?.inspect(volumeURL)
            }
        })
        observers.append(center.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] notification in
            guard let volumeURL = notification.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL else { return }
            MainActor.assumeIsolated {
                self?.forget(volumeURL.standardizedFileURL)
            }
        })
        scanMountedVolumes()
    }

    package func dismiss(_ card: DetectedCard) {
        dismissedCardIDs.insert(card.id)
        cards.removeAll { $0.id == card.id }
    }

    package func markImported(_ card: DetectedCard) {
        importedCardIDs.insert(card.id)
    }

    package func eject(_ card: DetectedCard) async {
        ejectingCardID = card.id
        errorMessage = nil
        defer {
            ejectingCardID = nil
        }

        do {
            let volumeURL = card.volumeURL
            try await ConversionController.runInBackground {
                try NSWorkspace.shared.unmountAndEjectDevice(at: volumeURL)
            }
            forget(card.id)
        } catch {
            errorMessage = L10n.string(.cardEjectFailed, card.name, error.localizedDescription)
        }
    }

    private func scanMountedVolumes() {
        let volumes = FileManager.default.mountedVolumeURLs(
            includingResourceValuesForKeys: [.volumeIsRemovableKey, .volumeIsEjectableKey],
            options: [.skipHiddenVolumes]
        ) ?? []
        volumes.forEach(inspect)
    }

    private func inspect(_ volumeURL: URL) {
        let volumeURL = volumeURL.standardizedFileURL
        guard isEnabled, !dismissedCardIDs.contains(volumeURL), CardInspector.isRemovable(volumeURL) else { return }

        Task {
            let found = try? await ConversionController.runInBackground {
                CardInspector.inspect(volumeURL: volumeURL)
            }
            guard let card = found ?? nil, isEnabled, !dismissedCardIDs.contains(card.id) else { return }
            cards.removeAll { $0.id == card.id }
            cards.append(card)
        }
    }

    /// A card that was removed and inserted again should be offered again.
    private func forget(_ volumeURL: URL) {
        cards.removeAll { $0.id == volumeURL }
        importedCardIDs.remove(volumeURL)
        dismissedCardIDs.remove(volumeURL)
    }
}
