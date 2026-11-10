import CryptoKit
import Foundation
import Observation

package struct LUTEntry: Identifiable, Codable, Sendable, Equatable {
    package let id: String
    package let name: String

    package var label: String {
        "\(name) · \(id.prefix(6))"
    }
}

package struct LUTLibraryState: Codable, Sendable, Equatable {
    package var entries: [LUTEntry] = []
    package var selectedID: String?
    package var enabled = false
}

package struct LUTImportResult: Sendable {
    package let state: LUTLibraryState
    package let addedCount: Int
    package let duplicateCount: Int
    package let failures: [String]
}

package actor LUTLibraryStore {
    private let directory: URL
    private var cache: [String: CubeLUT] = [:]

    package init(directory: URL) {
        self.directory = directory
    }

    package func load() throws -> LUTLibraryState {
        let url = directory.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return LUTLibraryState() }

        var state = try JSONDecoder().decode(LUTLibraryState.self, from: Data(contentsOf: url))
        guard state.entries.allSatisfy({ Self.isContentID($0.id) }) else {
            throw LUTError.invalid
        }
        if !state.entries.contains(where: { $0.id == state.selectedID }) {
            state.selectedID = nil
            state.enabled = false
        }
        return state
    }

    package func save(_ state: LUTLibraryState) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(state).write(to: directory.appendingPathComponent("index.json"), options: .atomic)
    }

    package func cube(id: String) throws -> CubeLUT {
        if let cached = cache[id] {
            return cached
        }
        let cube = try CubeLUT.parse(Data(contentsOf: fileURL(id)))
        cache = [id: cube]
        return cube
    }

    package func remove(_ entry: LUTEntry, state: LUTLibraryState) throws {
        try save(state)
        cache.removeValue(forKey: entry.id)
        // The index is authoritative; an orphaned copy can be overwritten on reimport.
        try? FileManager.default.removeItem(at: fileURL(entry.id))
    }

    /// Copies valid .cube files into the library under their SHA-256, so the same LUT imported
    /// twice is stored once and the library keeps working after the originals move.
    package func importFiles(_ urls: [URL], state: LUTLibraryState) throws -> LUTImportResult {
        var updated = state
        var addedCount = 0
        var duplicateCount = 0
        var failures: [String] = []

        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)

        for url in cubeFiles(in: urls, failures: &failures).sorted(by: { $0.path < $1.path }) {
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                _ = try CubeLUT.parse(data)
                let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()

                if updated.entries.contains(where: { $0.id == id }) {
                    duplicateCount += 1
                    continue
                }

                try data.write(to: fileURL(id), options: .atomic)
                updated.entries.append(LUTEntry(id: id, name: url.deletingPathExtension().lastPathComponent))
                addedCount += 1
            } catch {
                failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }

        updated.entries.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        try save(updated)
        return LUTImportResult(
            state: updated,
            addedCount: addedCount,
            duplicateCount: duplicateCount,
            failures: failures
        )
    }

    private func cubeFiles(in urls: [URL], failures: inout [String]) -> [URL] {
        var files: [URL] = []
        var enumerationFailures: [String] = []

        for url in urls {
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
                files.append(url)
                continue
            }

            let enumerator = FileManager.default.enumerator(
                at: url,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
            ) { failedURL, error in
                enumerationFailures.append("\(failedURL.lastPathComponent): \(error.localizedDescription)")
                return true
            }

            while let child = enumerator?.nextObject() as? URL {
                let isRegularFile = (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
                if child.pathExtension.lowercased() == "cube" && isRegularFile {
                    files.append(child)
                }
            }
        }

        failures.append(contentsOf: enumerationFailures)
        return files
    }

    private func fileURL(_ id: String) -> URL {
        directory.appendingPathComponent(id).appendingPathExtension("cube")
    }

    private static func isContentID(_ id: String) -> Bool {
        id.count == 64 && id.allSatisfy { "0123456789abcdef".contains($0) }
    }
}

@MainActor
@Observable
package final class LUTLibraryController {
    package private(set) var state = LUTLibraryState()
    package private(set) var isBusy = true
    package private(set) var message: String?
    package let store: LUTLibraryStore
    package var onChange: (() -> Void)?

    package init(directory: URL = LUTLibraryController.defaultDirectory) {
        store = LUTLibraryStore(directory: directory)
        Task {
            do {
                state = try await store.load()
            } catch {
                message = error.localizedDescription
            }
            isBusy = false
            onChange?()
        }
    }

    package nonisolated static var defaultDirectory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("com.jiguang.NEV2R3D/LUTs", isDirectory: true)
    }

    /// For the LUT toggle: switching on only sticks once a LUT is selected.
    package var isEnabled: Bool {
        get { state.enabled }
        set { setEnabled(newValue) }
    }

    package func matchingEntries(_ search: String) -> [LUTEntry] {
        guard !search.isEmpty else { return state.entries }
        return state.entries.filter { $0.label.localizedStandardContains(search) }
    }

    package func select(_ id: String) {
        guard !isBusy else { return }
        var updated = state
        updated.selectedID = id
        updated.enabled = true
        persist(updated)
    }

    package func setEnabled(_ enabled: Bool) {
        guard !isBusy else { return }
        var updated = state
        updated.enabled = enabled && state.selectedID != nil
        persist(updated)
    }

    package func importFiles(_ urls: [URL]) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            do {
                let result = try await store.importFiles(urls, state: state)
                state = result.state
                message = L10n.string(.lutImportSummary, result.addedCount, result.duplicateCount, result.failures.count)
                    + (result.failures.isEmpty ? "" : "\n" + result.failures.joined(separator: "\n"))
            } catch {
                message = error.localizedDescription
            }
            isBusy = false
        }
    }

    package func remove(_ entry: LUTEntry) {
        guard !isBusy else { return }
        var updated = state
        updated.entries.removeAll { $0.id == entry.id }
        if updated.selectedID == entry.id {
            updated.selectedID = nil
            updated.enabled = false
        }

        isBusy = true
        Task {
            do {
                try await store.remove(entry, state: updated)
                state = updated
                onChange?()
            } catch {
                message = error.localizedDescription
            }
            isBusy = false
        }
    }

    private func persist(_ updated: LUTLibraryState) {
        isBusy = true
        Task {
            do {
                try await store.save(updated)
                state = updated
                onChange?()
            } catch {
                message = error.localizedDescription
            }
            isBusy = false
        }
    }
}
