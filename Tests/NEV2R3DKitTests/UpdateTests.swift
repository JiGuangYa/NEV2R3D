import CryptoKit
import XCTest
@testable import NEV2R3DKit

final class UpdateTests: XCTestCase {
    private static let bundleIdentifier = "com.jiguang.NEV2R3D"
    private var root: URL!
    private let key = Curve25519.Signing.PrivateKey()

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }

    // MARK: - Manifest

    func testManifestDecodesAndResolvesItsArchiveNextToTheFeed() throws {
        let json = """
        {"version":"1.3.0","build":45,"minimumSystemVersion":"26.0","archive":"NEV2R3D-1.3.0-45.zip",
         "length":123,"signature":"c2ln","notes":"New updater"}
        """
        let manifest = try JSONDecoder().decode(UpdateManifest.self, from: Data(json.utf8))
        let feed = URL(string: "https://apps.jiguang.fun/updates/nev2r3d/update.json")!

        XCTAssertEqual(manifest.build, 45)
        XCTAssertEqual(manifest.notes, "New updater")
        XCTAssertEqual(
            manifest.archiveURL(relativeTo: feed)?.absoluteString,
            "https://apps.jiguang.fun/updates/nev2r3d/NEV2R3D-1.3.0-45.zip"
        )
        XCTAssertTrue(manifest.runsOnThisSystem)
    }

    func testManifestRejectsArchivesOutsideItsFolderAndFutureSystems() {
        let feed = URL(string: "https://apps.jiguang.fun/updates/nev2r3d/update.json")!
        for archive in ["../other.zip", "sub/NEV2R3D.zip", ".hidden.zip", "NEV2R3D.dmg", ""] {
            XCTAssertNil(manifest(archive: archive).archiveURL(relativeTo: feed), archive)
        }
        XCTAssertFalse(manifest(minimumSystemVersion: "99.0").runsOnThisSystem)
        XCTAssertFalse(manifest(minimumSystemVersion: "next").runsOnThisSystem)
    }

    // MARK: - Signature

    func testSignatureMustMatchTheKeyAndTheContents() throws {
        let data = Data("archive".utf8)
        let signature = try key.signature(for: data).base64EncodedString()
        let publicKey = key.publicKey.rawRepresentation.base64EncodedString()
        let otherKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()

        XCTAssertTrue(UpdateInstaller.isValidSignature(signature, of: data, publicKey: publicKey))
        XCTAssertFalse(UpdateInstaller.isValidSignature(signature, of: Data("archivE".utf8), publicKey: publicKey))
        XCTAssertFalse(UpdateInstaller.isValidSignature(signature, of: data, publicKey: otherKey))
        XCTAssertFalse(UpdateInstaller.isValidSignature("not base64", of: data, publicKey: publicKey))
    }

    // MARK: - Staging

    func testStagingAcceptsASignedNewerBuildOfThisApp() throws {
        let (archive, manifest) = try makeUpdate(build: 45)

        let update = try stage(archive, manifest, currentBuild: 44)

        XCTAssertEqual(update.manifest, manifest)
        XCTAssertEqual(update.bundleURL.lastPathComponent, "NEV2R3D.app")
        XCTAssertEqual(Bundle(url: update.bundleURL)?.infoDictionary?["CFBundleVersion"] as? String, "45")
    }

    func testStagingRejectsATamperedArchive() throws {
        let (archive, manifest) = try makeUpdate(build: 45)
        var data = try Data(contentsOf: archive)
        data[data.count / 2] ^= 0xFF
        try data.write(to: archive)

        XCTAssertThrowsError(try stage(archive, manifest, currentBuild: 44)) { error in
            guard case UpdateInstaller.UpdateError.invalidSignature = error else {
                return XCTFail("Unexpected error: \(error)")
            }
        }
    }

    func testStagingRejectsAnArchiveSignedWithAnotherKey() throws {
        let (archive, manifest) = try makeUpdate(build: 45)
        XCTAssertThrowsError(try UpdateInstaller.stage(
            archive: archive,
            manifest: manifest,
            publicKey: Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString(),
            into: root.appendingPathComponent("staged"),
            bundleIdentifier: Self.bundleIdentifier,
            currentBuild: 44
        ))
    }

    func testStagingRejectsOlderOtherOrUnsignedApps() throws {
        // A genuine old build must not be offered as new, even under a manifest that claims it is.
        let (old, oldManifest) = try makeUpdate(build: 40)
        XCTAssertThrowsError(try stage(old, oldManifest, currentBuild: 44))

        let (mislabeled, mislabeledManifest) = try makeUpdate(build: 45, manifestBuild: 46)
        XCTAssertThrowsError(try stage(mislabeled, mislabeledManifest, currentBuild: 44))

        let (other, otherManifest) = try makeUpdate(build: 45, bundleIdentifier: "com.example.Other")
        XCTAssertThrowsError(try stage(other, otherManifest, currentBuild: 44))

        let (unsigned, unsignedManifest) = try makeUpdate(build: 45, codesign: false)
        XCTAssertThrowsError(try stage(unsigned, unsignedManifest, currentBuild: 44))
    }

    // MARK: - Installing

    func testInstallSwapsTheNewBundleInAndRemovesTheOldOne() throws {
        let (archive, manifest) = try makeUpdate(build: 45)
        let update = try stage(archive, manifest, currentBuild: 44)
        let installed = root.appendingPathComponent("Applications/NEV2R3D.app")
        try makeApp(at: installed, build: 44)

        try UpdateInstaller.install(update, replacing: installed)

        XCTAssertEqual(Bundle(url: installed)?.infoDictionary?["CFBundleVersion"] as? String, "45")
        XCTAssertFalse(FileManager.default.fileExists(atPath: UpdateInstaller.swapURL(for: installed).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: update.bundleURL.path))
        XCTAssertTrue(UpdateInstaller.canReplaceWithoutAuthorization(installed))
        XCTAssertTrue(UpdateInstaller.canUpdate(installed))
    }

    func testTranslocatedAppsCannotUpdate() {
        let url = URL(fileURLWithPath: "/private/var/folders/xy/AppTranslocation/ABC/d/NEV2R3D.app")
        XCTAssertFalse(UpdateInstaller.canUpdate(url))
    }

    // MARK: - Helpers

    private func stage(_ archive: URL, _ manifest: UpdateManifest, currentBuild: Int) throws -> StagedUpdate {
        try UpdateInstaller.stage(
            archive: archive,
            manifest: manifest,
            publicKey: key.publicKey.rawRepresentation.base64EncodedString(),
            into: root.appendingPathComponent("staged"),
            bundleIdentifier: Self.bundleIdentifier,
            currentBuild: currentBuild
        )
    }

    private func makeUpdate(
        build: Int,
        manifestBuild: Int? = nil,
        bundleIdentifier: String = UpdateTests.bundleIdentifier,
        codesign: Bool = true
    ) throws -> (URL, UpdateManifest) {
        let source = root.appendingPathComponent("build-\(UUID().uuidString)/NEV2R3D.app")
        try makeApp(at: source, bundleIdentifier: bundleIdentifier, build: build, codesign: codesign)
        let archive = root.appendingPathComponent("NEV2R3D-\(UUID().uuidString).zip")
        try run("/usr/bin/ditto", "-c", "-k", "--keepParent", source.path, archive.path)

        let data = try Data(contentsOf: archive)
        return (archive, UpdateManifest(
            version: "1.\(build).0",
            build: manifestBuild ?? build,
            minimumSystemVersion: "26.0",
            archive: archive.lastPathComponent,
            length: Int64(data.count),
            signature: try key.signature(for: data).base64EncodedString()
        ))
    }

    private func makeApp(
        at url: URL,
        bundleIdentifier: String = UpdateTests.bundleIdentifier,
        build: Int,
        codesign: Bool = true
    ) throws {
        let macOS = url.appendingPathComponent("Contents/MacOS")
        try FileManager.default.createDirectory(at: macOS, withIntermediateDirectories: true)
        try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: macOS.appendingPathComponent("NEV2R3D").path)
        let info: [String: Any] = [
            "CFBundleExecutable": "NEV2R3D",
            "CFBundleIdentifier": bundleIdentifier,
            "CFBundlePackageType": "APPL",
            "CFBundleShortVersionString": "1.\(build).0",
            "CFBundleVersion": String(build)
        ]
        let plist = try PropertyListSerialization.data(fromPropertyList: info, format: .xml, options: 0)
        try plist.write(to: url.appendingPathComponent("Contents/Info.plist"))
        if codesign {
            try run("/usr/bin/codesign", "--force", "--sign", "-", url.path)
        } else {
            try run("/usr/bin/codesign", "--remove-signature", macOS.appendingPathComponent("NEV2R3D").path)
        }
    }

    private func manifest(archive: String = "NEV2R3D.zip", minimumSystemVersion: String = "26.0") -> UpdateManifest {
        UpdateManifest(
            version: "1.3.0",
            build: 45,
            minimumSystemVersion: minimumSystemVersion,
            archive: archive,
            length: 1,
            signature: ""
        )
    }

    private func run(_ executable: String, _ arguments: String...) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        XCTAssertEqual(process.terminationStatus, 0, "\(executable) \(arguments)")
    }
}
