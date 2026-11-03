import AppKit
import CryptoKit
import Darwin
import Foundation
import Security

package enum UpdateConfiguration {
    package static let feedURL = URL(string: "https://apps.jiguang.fun/updates/nev2r3d/update.json")!
    /// Public half of the key kept by `scripts/update_signing.swift`; `publish_update.sh` checks they match.
    package static let publicKey = "4fXINYl193K+5PIVLjMtOci6KcZRm9n//zyszlKovsk="
    package static let checkInterval: Duration = .seconds(4 * 60 * 60)
}

/// A verified copy of the next build, unpacked and waiting to be swapped in.
package struct StagedUpdate: Sendable, Equatable {
    package let manifest: UpdateManifest
    package let bundleURL: URL
}

package enum UpdateInstaller {
    package enum UpdateError: LocalizedError {
        case invalidSignature
        case invalidArchive
        case installFailed(String)

        package var errorDescription: String? {
            switch self {
            case .invalidSignature:
                return L10n.string(.updateInvalidSignature)
            case .invalidArchive:
                return L10n.string(.updateInvalidArchive)
            case .installFailed(let message):
                return L10n.string(.updateInstallFailed, message)
            }
        }
    }

    package static func isValidSignature(_ signature: String, of data: Data, publicKey: String) -> Bool {
        guard let signatureData = Data(base64Encoded: signature),
              let keyData = Data(base64Encoded: publicKey),
              let key = try? Curve25519.Signing.PublicKey(rawRepresentation: keyData) else {
            return false
        }
        return key.isValidSignature(signatureData, for: data)
    }

    /// Unpacks `archive` into `directory` once its signature checks out, and accepts the app inside
    /// only if it is a correctly signed, newer build of this app.
    package static func stage(
        archive: URL,
        manifest: UpdateManifest,
        publicKey: String = UpdateConfiguration.publicKey,
        into directory: URL,
        bundleIdentifier: String,
        currentBuild: Int
    ) throws -> StagedUpdate {
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        guard Int64(data.count) == manifest.length else { throw UpdateError.invalidArchive }
        guard isValidSignature(manifest.signature, of: data, publicKey: publicKey) else {
            throw UpdateError.invalidSignature
        }

        let fileManager = FileManager.default
        try? fileManager.removeItem(at: directory)
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
        try run("/usr/bin/ditto", ["-x", "-k", archive.path, directory.path])

        let apps = try fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "app" }
        guard apps.count == 1, let bundleURL = apps.first,
              let info = Bundle(url: bundleURL)?.infoDictionary,
              info["CFBundleIdentifier"] as? String == bundleIdentifier,
              let build = (info["CFBundleVersion"] as? String).flatMap(Int.init),
              build == manifest.build, build > currentBuild,
              hasValidCodeSignature(bundleURL) else {
            throw UpdateError.invalidArchive
        }
        return StagedUpdate(manifest: manifest, bundleURL: bundleURL)
    }

    /// Whether the app can be replaced without an administrator password. Copies installed from the
    /// .pkg belong to root.
    package static func canReplaceWithoutAuthorization(_ appURL: URL) -> Bool {
        access(appURL.deletingLastPathComponent().path, W_OK) == 0 && access(appURL.path, W_OK) == 0
    }

    /// An app run from the disk image or translocated by Gatekeeper can't be replaced in place.
    package static func canUpdate(_ appURL: URL) -> Bool {
        guard !appURL.path.contains("/AppTranslocation/") else { return false }
        let values = try? appURL.resourceValues(forKeys: [.volumeIsReadOnlyKey])
        return values?.volumeIsReadOnly != true
    }

    /// The hidden name the new bundle takes next to the app before the swap, and the old one after it.
    package static func swapURL(for appURL: URL) -> URL {
        appURL.deletingLastPathComponent().appendingPathComponent(".\(appURL.lastPathComponent).update")
    }

    /// Swaps the staged bundle in with one atomic rename, so the app is never missing or half-written.
    package static func install(_ update: StagedUpdate, replacing appURL: URL) throws {
        let fileManager = FileManager.default
        let swapURL = swapURL(for: appURL)
        try? fileManager.removeItem(at: swapURL)
        do {
            try fileManager.moveItem(at: update.bundleURL, to: swapURL)
        } catch {
            throw UpdateError.installFailed(error.localizedDescription)
        }
        guard renamex_np(swapURL.path, appURL.path, UInt32(RENAME_SWAP)) == 0 else {
            let message = String(cString: strerror(errno))
            try? fileManager.removeItem(at: swapURL)
            throw UpdateError.installFailed(message)
        }
        try? fileManager.removeItem(at: swapURL)
    }

    /// Runs the swap as root after macOS asks for an administrator password. The new bundle keeps the
    /// user as owner, so later updates need no password.
    @MainActor
    package static func installWithAdministratorPrivileges(_ update: StagedUpdate, replacing appURL: URL) throws {
        let app = shellQuoted(appURL.path)
        let old = shellQuoted(swapURL(for: appURL).path)
        let new = shellQuoted(update.bundleURL.path)
        let command = "/bin/rm -rf \(old) && /bin/mv \(app) \(old) && "
            + "{ /bin/mv \(new) \(app) || { /bin/mv \(old) \(app); exit 1; }; } && /bin/rm -rf \(old)"
        let escaped = command.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        var errorInfo: NSDictionary?
        NSAppleScript(source: "do shell script \"\(escaped)\" with administrator privileges")?
            .executeAndReturnError(&errorInfo)
        if let errorInfo {
            if errorInfo[NSAppleScript.errorNumber] as? Int == Int(userCanceledErr) {
                throw CancellationError()
            }
            throw UpdateError.installFailed(errorInfo[NSAppleScript.errorMessage] as? String ?? "")
        }
    }

    /// Opens the app again once this process has exited.
    package static func relaunch(_ appURL: URL) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = [
            "-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"",
            "sh", String(getpid()), appURL.path
        ]
        try process.run()
    }

    private static func hasValidCodeSignature(_ bundleURL: URL) -> Bool {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(bundleURL as CFURL, [], &code) == errSecSuccess, let code else {
            return false
        }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        return SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess
    }

    private static func run(_ executable: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.invalidArchive }
    }

    private static func shellQuoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
