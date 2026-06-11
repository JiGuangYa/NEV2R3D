import Foundation

public enum VideoScanner {
    public static func scan(directory: URL) -> [VideoItem] {
        var results: [URL] = []
        var seenPaths = Set<String>()
        let fm = FileManager.default

        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: directory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              let enumerator = fm.enumerator(
                at: directory,
                includingPropertiesForKeys: [.isRegularFileKey],
                options: [.skipsHiddenFiles]
              )
        else {
            return []
        }

        for case let fileURL as URL in enumerator {
            guard isVideoFile(fileURL), isRegularFile(fileURL) else { continue }
            let standardizedURL = fileURL.standardizedFileURL
            guard seenPaths.insert(standardizedURL.path).inserted else { continue }
            results.append(standardizedURL)
        }

        return results
            .sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            .map(VideoItem.init(url:))
    }

    public static func isVideoFile(_ url: URL) -> Bool {
        switch url.pathExtension.lowercased() {
        case "nev", "r3d", "mov", "mp4", "m4v", "avi", "mkv", "mts", "m2ts", "hevc", "h264", "h265":
            return true
        default:
            return false
        }
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
