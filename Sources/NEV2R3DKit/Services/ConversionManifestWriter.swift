import Foundation

public struct ConversionManifestEntry: Sendable {
    public let timestamp: Date
    public let batchID: UUID
    public let sourcePath: String
    public let outputPath: String
    public let status: ConversionStatus
    public let fileSize: Int64
    public let message: String?
    public let sha256: String?

    public init(item: ConversionItem, batchID: UUID, timestamp: Date = Date()) {
        self.init(
            sourceURL: item.sourceURL,
            outputURL: item.outputURL,
            status: item.status,
            fileSize: item.fileSize,
            message: item.errorMessage,
            sha256: item.sha256,
            batchID: batchID,
            timestamp: timestamp
        )
    }

    public init(
        sourceURL: URL,
        outputURL: URL,
        status: ConversionStatus,
        fileSize: Int64,
        message: String?,
        sha256: String?,
        batchID: UUID,
        timestamp: Date = Date()
    ) {
        self.timestamp = timestamp
        self.batchID = batchID
        self.sourcePath = sourceURL.path
        self.outputPath = outputURL.path
        self.status = status
        self.fileSize = fileSize
        self.message = message
        self.sha256 = sha256
    }
}

public enum ConversionManifestWriter {
    public static let fileName = "NEV2R3D_manifest.csv"

    public static func append(entries: [ConversionManifestEntry], outputDirectory: URL) throws -> URL {
        let manifestURL = outputDirectory.appendingPathComponent(fileName)
        guard !entries.isEmpty else { return manifestURL }

        let fm = FileManager.default
        let headerNeeded = !fm.fileExists(atPath: manifestURL.path) || fileSize(at: manifestURL) == 0
        let rows = entries.map(csvRow(for:)).joined(separator: "\n")
        let content = (headerNeeded ? "\(header)\n" : "") + rows + "\n"
        let data = Data(content.utf8)

        if fm.fileExists(atPath: manifestURL.path) {
            try upgradeHeaderIfNeeded(at: manifestURL)
            let handle = try FileHandle(forWritingTo: manifestURL)
            defer {
                try? handle.close()
            }
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
        } else {
            try data.write(to: manifestURL, options: .atomic)
        }

        return manifestURL
    }

    private static let header = [
        "timestamp",
        "batch_id",
        "source_path",
        "output_path",
        "status",
        "file_size_bytes",
        "message",
        "sha256"
    ].joined(separator: ",")

    /// Manifests written before the checksum column existed keep their rows; only the header
    /// gains the new column name so later rows line up.
    private static func upgradeHeaderIfNeeded(at url: URL) throws {
        let contents = try String(contentsOf: url, encoding: .utf8)
        guard let newline = contents.firstIndex(of: "\n") else { return }
        let firstLine = contents[..<newline]
        guard firstLine != header, header.hasPrefix(firstLine) else { return }
        try (header + contents[newline...]).write(to: url, atomically: true, encoding: .utf8)
    }

    private static func csvRow(for entry: ConversionManifestEntry) -> String {
        [
            csvField(timestampFormatter.string(from: entry.timestamp)),
            csvField(entry.batchID.uuidString),
            csvField(entry.sourcePath),
            csvField(entry.outputPath),
            csvField(entry.status.rawValue),
            String(entry.fileSize),
            csvField(entry.message ?? ""),
            entry.sha256 ?? ""
        ].joined(separator: ",")
    }

    private static func csvField(_ value: String) -> String {
        "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
    }

    private static var timestampFormatter: ISO8601DateFormatter {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter
    }

    private static func fileSize(at url: URL) -> Int64 {
        let attributes = try? FileManager.default.attributesOfItem(atPath: url.path)
        return (attributes?[.size] as? NSNumber)?.int64Value ?? 0
    }
}
