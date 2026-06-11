import Foundation

public struct ConversionItem: Identifiable, Sendable {
    public let id: UUID
    public let sourceURL: URL
    public let sourceRootURL: URL?
    public var outputURL: URL
    public var status: ConversionStatus
    public var fileSize: Int64
    public var errorMessage: String?

    public init(sourceURL: URL, outputDirectory: URL, sourceRootURL: URL? = nil) {
        self.id = UUID()
        self.sourceURL = sourceURL.standardizedFileURL
        self.sourceRootURL = sourceRootURL?.standardizedFileURL
        self.outputURL = Self.makeOutputURL(
            sourceURL: self.sourceURL,
            outputDirectory: outputDirectory,
            sourceRootURL: self.sourceRootURL
        )
        self.status = .pending
        self.fileSize = (try? FileManager.default.attributesOfItem(atPath: sourceURL.path)[.size] as? Int64) ?? 0
        self.errorMessage = nil
    }

    public mutating func updateOutputDirectory(_ outputDirectory: URL) {
        outputURL = Self.makeOutputURL(
            sourceURL: sourceURL,
            outputDirectory: outputDirectory,
            sourceRootURL: sourceRootURL
        )
    }

    private static func makeOutputURL(sourceURL: URL, outputDirectory: URL, sourceRootURL: URL?) -> URL {
        if let relativePath = relativePath(from: sourceRootURL, to: sourceURL) {
            return outputDirectory
                .appendingPathComponent(relativePath)
                .deletingPathExtension()
                .appendingPathExtension("R3D")
        }

        return outputDirectory
            .appendingPathComponent(sourceURL.deletingPathExtension().lastPathComponent)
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
