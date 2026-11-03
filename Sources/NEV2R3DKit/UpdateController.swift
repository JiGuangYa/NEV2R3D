import AppKit
import Foundation

/// Checks the update server at launch and every few hours, downloads and verifies a newer build in
/// the background, and swaps it in when the app quits or the user restarts.
@MainActor
public final class UpdateController: ObservableObject {
    @Published package private(set) var isChecking = false
    @Published package private(set) var readyUpdate: StagedUpdate?
    @Published package var isBannerDismissed = false

    package let appURL: URL
    package let currentVersion: String
    private let bundleIdentifier: String?
    private let currentBuild: Int?
    private let feedURL: URL
    private let updatesDirectory: URL
    private let session = URLSession(configuration: .ephemeral)
    private var periodicCheck: Task<Void, Never>?

    public init(bundle: Bundle = .main, defaults: UserDefaults = .standard) {
        appURL = bundle.bundleURL
        bundleIdentifier = bundle.bundleIdentifier
        currentVersion = bundle.infoDictionary?["CFBundleShortVersionString"] as? String ?? ""
        currentBuild = (bundle.infoDictionary?["CFBundleVersion"] as? String).flatMap(Int.init)
        feedURL = Self.feedOverride(in: defaults) ?? UpdateConfiguration.feedURL
        updatesDirectory = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent(bundle.bundleIdentifier ?? "NEV2R3D", isDirectory: true)
            .appendingPathComponent("Updates", isDirectory: true)
    }

    /// Only a packaged app has a version to compare and a bundle to replace.
    package var isEnabled: Bool {
        appURL.pathExtension == "app" && bundleIdentifier != nil && currentBuild != nil
    }

    package var needsPassword: Bool {
        !UpdateInstaller.canReplaceWithoutAuthorization(appURL)
    }

    public func start() {
        guard isEnabled, periodicCheck == nil else { return }
        // A staged build from a previous run was never installed; start over from the server.
        try? FileManager.default.removeItem(at: updatesDirectory)
        try? FileManager.default.removeItem(at: UpdateInstaller.swapURL(for: appURL))

        periodicCheck = Task { [weak self] in
            try? await Task.sleep(for: .seconds(5))
            while !Task.isCancelled {
                await self?.check(userInitiated: false)
                try? await Task.sleep(for: UpdateConfiguration.checkInterval)
            }
        }
    }

    public func checkForUpdates() {
        Task {
            await check(userInitiated: true)
        }
    }

    package func restartToUpdate() {
        guard let update = readyUpdate else { return }
        do {
            if needsPassword {
                try UpdateInstaller.installWithAdministratorPrivileges(update, replacing: appURL)
            } else {
                try UpdateInstaller.install(update, replacing: appURL)
            }
            readyUpdate = nil
            try UpdateInstaller.relaunch(appURL)
            NSApp.terminate(nil)
        } catch is CancellationError {
            return
        } catch {
            UpdateAlerts.showFailure(error)
        }
    }

    /// Quitting installs a ready update unless that would ask for a password on the way out.
    public func installReadyUpdateOnQuit() {
        guard let update = readyUpdate, !needsPassword else { return }
        readyUpdate = nil
        try? UpdateInstaller.install(update, replacing: appURL)
    }

    private func check(userInitiated: Bool) async {
        guard isEnabled, !isChecking, let bundleIdentifier, let currentBuild else { return }
        isChecking = true
        defer {
            isChecking = false
        }

        do {
            let manifest = try await fetchManifest()
            let newestBuild = max(currentBuild, readyUpdate?.manifest.build ?? 0)
            guard manifest.build > newestBuild, manifest.runsOnThisSystem else {
                if userInitiated {
                    if let readyUpdate {
                        offerRestart(for: readyUpdate)
                    } else {
                        UpdateAlerts.showUpToDate(version: currentVersion)
                    }
                }
                return
            }
            guard UpdateInstaller.canUpdate(appURL) else {
                if userInitiated {
                    UpdateAlerts.showMoveToApplications()
                }
                return
            }

            let archive = try await download(manifest)
            let directory = updatesDirectory.appendingPathComponent(String(manifest.build), isDirectory: true)
            let update = try await ConversionController.runInBackground {
                defer {
                    try? FileManager.default.removeItem(at: archive)
                }
                return try UpdateInstaller.stage(
                    archive: archive,
                    manifest: manifest,
                    into: directory,
                    bundleIdentifier: bundleIdentifier,
                    currentBuild: currentBuild
                )
            }
            if let previous = readyUpdate {
                try? FileManager.default.removeItem(at: previous.bundleURL.deletingLastPathComponent())
            }
            readyUpdate = update
            isBannerDismissed = false
            if userInitiated {
                offerRestart(for: update)
            }
        } catch {
            if userInitiated {
                UpdateAlerts.showFailure(error)
            }
        }
    }

    private func offerRestart(for update: StagedUpdate) {
        if UpdateAlerts.confirmRestart(for: update, needsPassword: needsPassword) {
            restartToUpdate()
        }
    }

    private func fetchManifest() async throws -> UpdateManifest {
        let request = URLRequest(url: feedURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 30)
        let (data, response) = try await session.data(for: request)
        try Self.checkStatus(of: response)
        return try JSONDecoder().decode(UpdateManifest.self, from: data)
    }

    private func download(_ manifest: UpdateManifest) async throws -> URL {
        guard let url = manifest.archiveURL(relativeTo: feedURL) else { throw UpdateInstaller.UpdateError.invalidArchive }
        let (temporaryURL, response) = try await session.download(for: URLRequest(url: url, timeoutInterval: 60))
        try Self.checkStatus(of: response)

        try FileManager.default.createDirectory(at: updatesDirectory, withIntermediateDirectories: true)
        let archive = updatesDirectory.appendingPathComponent(manifest.archive)
        try? FileManager.default.removeItem(at: archive)
        try FileManager.default.moveItem(at: temporaryURL, to: archive)
        return archive
    }

    private static func checkStatus(of response: URLResponse) throws {
        guard let status = (response as? HTTPURLResponse)?.statusCode, status == 200 else {
            throw URLError(.badServerResponse)
        }
    }

    /// `-UpdateFeedURL http://127.0.0.1:PORT/update.json` on the command line points a packaged app at a
    /// local test server. Updates still have to carry the real signature.
    private static func feedOverride(in defaults: UserDefaults) -> URL? {
        guard let value = defaults.string(forKey: "UpdateFeedURL"),
              let url = URL(string: value),
              url.scheme == "https" || (url.scheme == "http" && ["127.0.0.1", "localhost"].contains(url.host)) else {
            return nil
        }
        return url
    }
}
