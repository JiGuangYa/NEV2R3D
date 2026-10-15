import Foundation

public struct ScannedFile: Sendable {
    public let url: URL
    public let sourceRootURL: URL?
    public let fileSize: Int64?
    public let volumeName: String?
    public let volumeURL: URL?
    public let creationDate: Date?

    public init(
        url: URL,
        sourceRootURL: URL?,
        fileSize: Int64? = nil,
        volumeName: String? = nil,
        volumeURL: URL? = nil,
        creationDate: Date? = nil
    ) {
        self.url = url
        self.sourceRootURL = sourceRootURL
        self.fileSize = fileSize
        self.volumeName = volumeName
        self.volumeURL = volumeURL
        self.creationDate = creationDate
    }
}

public enum FileScanner {

    public static func scanFiles(urls: [URL]) -> [ScannedFile] {
        var scannedFiles: [ScannedFile] = []
        var seenPaths = Set<String>()
        let fm = FileManager.default

        for url in urls {
            let standardizedURL = url.standardizedFileURL
            var isDirectory: ObjCBool = false
            guard fm.fileExists(atPath: standardizedURL.path, isDirectory: &isDirectory) else { continue }

            if isDirectory.boolValue {
                let sourceRootURL = standardizedURL.deletingLastPathComponent()
                guard let enumerator = fm.enumerator(
                    at: standardizedURL,
                    includingPropertiesForKeys: [.isRegularFileKey, .isDirectoryKey, .fileSizeKey, .creationDateKey],
                    options: [.skipsHiddenFiles]
                ) else { continue }

                for case let fileURL as URL in enumerator {
                    if isAcceptedFile(fileURL) && isRegularFile(fileURL) {
                        append(fileURL, sourceRootURL: sourceRootURL, to: &scannedFiles, seenPaths: &seenPaths)
                    }
                }
            } else if isAcceptedFile(standardizedURL) {
                append(standardizedURL, sourceRootURL: nil, to: &scannedFiles, seenPaths: &seenPaths)
            }
        }

        return scannedFiles.sorted {
            $0.url.path.localizedStandardCompare($1.url.path) == .orderedAscending
        }
    }

    private static func append(_ url: URL, sourceRootURL: URL?, to results: inout [ScannedFile], seenPaths: inout Set<String>) {
        let standardizedURL = url.standardizedFileURL
        guard seenPaths.insert(standardizedURL.path).inserted else { return }
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .volumeLocalizedNameKey, .volumeURLKey, .creationDateKey])
        results.append(ScannedFile(
            url: standardizedURL,
            sourceRootURL: sourceRootURL,
            fileSize: values?.fileSize.map(Int64.init),
            volumeName: values?.volumeLocalizedName,
            volumeURL: values?.volume,
            creationDate: values?.creationDate
        ))
    }

    private static func isAcceptedFile(_ url: URL) -> Bool {
        url.pathExtension.lowercased() == "nev"
    }

    private static func isRegularFile(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }
}
