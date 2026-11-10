import Foundation

public struct ConversionItem: Identifiable, Sendable, Equatable {
    public let id: UUID
    public let sourceURL: URL
    public let sourceRootURL: URL?
    package let volumeName: String?
    package let volumeURL: URL?
    package let captureDate: Date?
    public var outputURL: URL
    public var status: ConversionStatus
    public var fileSize: Int64
    public var errorMessage: String?
    /// SHA-256 of the verified output, recorded in the manifest.
    public var sha256: String?
    package var hasOutputConflict = false
    /// How `outputURL` was derived, so the same file can be placed in the backup folder.
    package private(set) var layout: OutputLayout
    package private(set) var duplicateIndex = 1

    public init(
        sourceURL: URL,
        outputDirectory: URL,
        sourceRootURL: URL? = nil,
        fileSize: Int64? = nil,
        volumeName: String? = nil,
        volumeURL: URL? = nil,
        captureDate: Date? = nil,
        layout: OutputLayout = .preserveStructure
    ) {
        self.id = UUID()
        self.sourceURL = sourceURL.standardizedFileURL
        self.sourceRootURL = sourceRootURL?.standardizedFileURL
        self.volumeName = volumeName
        self.volumeURL = volumeURL?.standardizedFileURL
        self.captureDate = captureDate
        self.layout = layout
        self.outputURL = Self.makeOutputURL(
            sourceURL: self.sourceURL,
            outputDirectory: outputDirectory,
            sourceRootURL: self.sourceRootURL,
            volumeName: volumeName,
            captureDate: captureDate,
            layout: layout
        )
        self.status = .pending
        self.fileSize = fileSize
            ?? (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64)
            ?? 0
        self.errorMessage = nil
    }

    public mutating func updateOutputDirectory(
        _ outputDirectory: URL,
        duplicateIndex: Int = 1,
        layout: OutputLayout = .preserveStructure
    ) {
        self.layout = layout
        self.duplicateIndex = duplicateIndex
        outputURL = outputURL(in: outputDirectory)
    }

    /// Where this file goes below another root, such as the backup folder.
    package func outputURL(in directory: URL) -> URL {
        Self.makeOutputURL(
            sourceURL: sourceURL,
            outputDirectory: directory,
            sourceRootURL: sourceRootURL,
            volumeName: volumeName,
            captureDate: captureDate,
            layout: layout,
            duplicateIndex: duplicateIndex
        )
    }

    package static func dayFolderName(for date: Date, calendar: Calendar = .current) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    package var fileName: String {
        sourceURL.lastPathComponent
    }

    package var isRenamed: Bool {
        outputURL.deletingPathExtension().lastPathComponent != sourceURL.deletingPathExtension().lastPathComponent
    }

    private static func makeOutputURL(
        sourceURL: URL,
        outputDirectory: URL,
        sourceRootURL: URL?,
        volumeName: String?,
        captureDate: Date?,
        layout: OutputLayout,
        duplicateIndex: Int = 1
    ) -> URL {
        let folder: URL
        switch layout {
        case .preserveStructure:
            if let relativePath = relativePath(from: sourceRootURL, to: sourceURL) {
                folder = outputDirectory.appendingPathComponent(relativePath).deletingLastPathComponent()
            } else {
                folder = outputDirectory
            }
        case .flat:
            folder = outputDirectory
        case .byCard:
            folder = volumeName.map { outputDirectory.appendingPathComponent($0, isDirectory: true) } ?? outputDirectory
        case .byDate:
            folder = captureDate.map { outputDirectory.appendingPathComponent(dayFolderName(for: $0), isDirectory: true) }
                ?? outputDirectory
        }

        // "-2", not "_002": RED names spanned clip segments with a trailing "_001", "_002"…
        let baseStem = sourceURL.deletingPathExtension().lastPathComponent
        let stem = duplicateIndex > 1 ? "\(baseStem)-\(duplicateIndex)" : baseStem
        return folder
            .appendingPathComponent(stem)
            .appendingPathExtension("R3D")
    }

    private static func relativePath(from sourceRootURL: URL?, to sourceURL: URL) -> String? {
        guard let sourceRootURL else { return nil }

        let sourcePath = sourceURL.standardizedFileURL.path
        var rootPath = sourceRootURL.standardizedFileURL.path
        if !rootPath.hasSuffix("/") {
            rootPath += "/"
        }

        guard sourcePath.hasPrefix(rootPath) else { return nil }

        let relativePath = String(sourcePath.dropFirst(rootPath.count))
        return relativePath.isEmpty ? nil : relativePath
    }
}

extension ConversionItem {
    /// Labels each item with its parent folder. Items sharing a file name get the shortest folder
    /// path that tells them apart, since cards often repeat the same DCIM/100NIKON layout.
    package static func sourceFolderLabels(for items: [ConversionItem]) -> [UUID: String] {
        let itemsByName = Dictionary(grouping: items) { $0.sourceURL.lastPathComponent.lowercased() }
        var labels: [UUID: String] = [:]

        for group in itemsByName.values {
            let folders = group.map {
                $0.sourceURL.deletingLastPathComponent().pathComponents.filter { $0 != "/" }
            }
            let deepest = folders.map(\.count).max() ?? 0
            var depth = 1
            while depth < deepest && Set(folders.map { Array($0.suffix(depth)) }).count < group.count {
                depth += 1
            }

            for (item, components) in zip(group, folders) {
                labels[item.id] = components.suffix(depth).joined(separator: "/")
            }
        }

        return labels
    }
}
