import CryptoKit
import Foundation

package struct LUTEntry: Identifiable, Codable, Sendable, Equatable {
    package let id: String
    package let name: String
    package var label: String { "\(name) · \(id.prefix(6))" }
}

package struct LUTLibraryState: Codable, Sendable {
    package var entries: [LUTEntry] = []
    package var selectedID: String?
    package var enabled = false
}

package actor LUTLibraryStore {
    private let directory: URL
    private var cache: [String: CubeLUT] = [:]

    package init(directory: URL) { self.directory = directory }

    package func load() throws -> LUTLibraryState {
        let url = directory.appendingPathComponent("index.json")
        guard FileManager.default.fileExists(atPath: url.path) else { return LUTLibraryState() }
        var state = try JSONDecoder().decode(LUTLibraryState.self, from: Data(contentsOf: url))
        guard state.entries.allSatisfy({ $0.id.count == 64 && $0.id.allSatisfy({ "0123456789abcdef".contains($0) }) }) else { throw LUTError.invalid }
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
        if let value = cache[id] { return value }
        let value = try CubeLUT.parse(Data(contentsOf: fileURL(id)))
        cache = [id: value]
        return value
    }

    private func fileURL(_ id: String) -> URL {
        directory.appendingPathComponent(id).appendingPathExtension("cube")
    }

    package func remove(_ entry: LUTEntry, state: LUTLibraryState) throws {
        try save(state)
        cache.removeValue(forKey: entry.id)
        // The index is authoritative; an orphaned copy can be overwritten on reimport.
        try? FileManager.default.removeItem(at: fileURL(entry.id))
    }

    package func importFiles(_ urls: [URL], state: LUTLibraryState) throws -> (LUTLibraryState, Int, Int, [String]) {
        var updated = state
        var added = 0
        var duplicates = 0
        var failures: [String] = []
        var files: [URL] = []
        for url in urls {
            if (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true {
                let enumerator = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles], errorHandler: { url, error in
                    failures.append("\(url.lastPathComponent): \(error.localizedDescription)")
                    return true
                })
                while let child = enumerator?.nextObject() as? URL {
                    if child.pathExtension.lowercased() == "cube", (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { files.append(child) }
                }
            } else { files.append(url) }
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for url in files.sorted(by: { $0.path < $1.path }) {
            do {
                let data = try Data(contentsOf: url, options: .mappedIfSafe)
                _ = try CubeLUT.parse(data)
                let id = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
                if updated.entries.contains(where: { $0.id == id }) { duplicates += 1; continue }
                try data.write(to: fileURL(id), options: .atomic)
                updated.entries.append(LUTEntry(id: id, name: url.deletingPathExtension().lastPathComponent))
                added += 1
            } catch { failures.append("\(url.lastPathComponent): \(error.localizedDescription)") }
        }
        updated.entries.sort { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        try save(updated)
        return (updated, added, duplicates, failures)
    }
}

@MainActor
package final class LUTLibraryController: ObservableObject {
    @Published package private(set) var state = LUTLibraryState()
    @Published package private(set) var isBusy = true
    @Published package private(set) var message: String?
    package let store: LUTLibraryStore
    package var onChange: (() -> Void)?

    package init(directory: URL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("com.jiguang.NEV2R3D/LUTs", isDirectory: true)) {
        store = LUTLibraryStore(directory: directory)
        Task {
            do { state = try await store.load() } catch { message = error.localizedDescription }
            isBusy = false
            onChange?()
        }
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

    private func persist(_ updated: LUTLibraryState) {
        isBusy = true
        Task {
            do { try await store.save(updated); state = updated; onChange?() }
            catch { message = error.localizedDescription }
            isBusy = false
        }
    }

    package func importFiles(_ urls: [URL]) {
        guard !isBusy else { return }
        isBusy = true
        Task {
            do {
                let result = try await store.importFiles(urls, state: state)
                state = result.0
                message = L10n.string(.lutImportSummary, result.1, result.2, result.3.count)
                    + (result.3.isEmpty ? "" : "\n" + result.3.joined(separator: "\n"))
            } catch { message = error.localizedDescription }
            isBusy = false
        }
    }

    package func remove(_ entry: LUTEntry) {
        guard !isBusy else { return }
        var updated = state
        updated.entries.removeAll { $0.id == entry.id }
        if updated.selectedID == entry.id { updated.selectedID = nil; updated.enabled = false }
        isBusy = true
        Task {
            do {
                try await store.remove(entry, state: updated)
                state = updated
                onChange?()
            } catch { message = error.localizedDescription }
            isBusy = false
        }
    }
}
