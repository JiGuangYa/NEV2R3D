import Foundation

public enum FileConverter {
    public enum ConversionError: LocalizedError {
        case sourceNotFound(URL)
        case outputDirectoryNotWritable(URL)
        case outputAlreadyExists(URL)
        case verificationFailed(source: URL, output: URL, expectedBytes: Int64, actualBytes: Int64)
        case deleteOriginalFailed(URL, underlying: Error)
        case copyFailed(underlying: Error)

        public var errorDescription: String? {
            switch self {
            case .sourceNotFound(let url):
                return "Source file not found: \(url.lastPathComponent)"
            case .outputDirectoryNotWritable(let url):
                return "Output directory not writable: \(url.path)"
            case .outputAlreadyExists(let url):
                return "Output file already exists: \(url.lastPathComponent)"
            case .verificationFailed(_, let output, let expectedBytes, let actualBytes):
                return "Verification failed for \(output.lastPathComponent): expected \(expectedBytes) bytes, got \(actualBytes) bytes"
            case .deleteOriginalFailed(let url, let error):
                return "Failed to delete original file \(url.lastPathComponent): \(error.localizedDescription)"
            case .copyFailed(let error):
                return "Copy failed: \(error.localizedDescription)"
            }
        }
    }

    public static func convert(source: URL, outputDirectory: URL, verify: Bool = true) throws -> URL {
        let fm = FileManager.default

        guard fm.fileExists(atPath: source.path) else {
            throw ConversionError.sourceNotFound(source)
        }

        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fm.isWritableFile(atPath: outputDirectory.path)
        else {
            throw ConversionError.outputDirectoryNotWritable(outputDirectory)
        }

        let outputURL = outputDirectory
            .appendingPathComponent(source.deletingPathExtension().lastPathComponent)
            .appendingPathExtension("R3D")

        return try convert(source: source, outputURL: outputURL, outputRootDirectory: outputDirectory, verify: verify)
    }

    public static func convert(source: URL, outputURL: URL, outputRootDirectory: URL, verify: Bool = true) throws -> URL {
        let fm = FileManager.default
        let sourceURL = source.standardizedFileURL
        let destinationURL = outputURL.standardizedFileURL

        guard fm.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceNotFound(sourceURL)
        }

        try validateOutputDirectory(outputRootDirectory)

        let outputParentURL = destinationURL.deletingLastPathComponent()

        do {
            try fm.createDirectory(at: outputParentURL, withIntermediateDirectories: true)
        } catch {
            throw ConversionError.copyFailed(underlying: error)
        }

        guard !fm.fileExists(atPath: destinationURL.path) else {
            throw ConversionError.outputAlreadyExists(destinationURL)
        }

        do {
            try fm.copyItem(at: sourceURL, to: destinationURL)
        } catch {
            throw ConversionError.copyFailed(underlying: error)
        }

        if verify {
            try verifyCopiedFile(source: sourceURL, output: destinationURL)
        }

        return destinationURL
    }

    public static func deleteOriginal(source: URL) throws {
        let sourceURL = source.standardizedFileURL
        let fm = FileManager.default

        guard fm.fileExists(atPath: sourceURL.path) else {
            throw ConversionError.sourceNotFound(sourceURL)
        }

        do {
            try fm.removeItem(at: sourceURL)
        } catch {
            throw ConversionError.deleteOriginalFailed(sourceURL, underlying: error)
        }
    }

    public static func verifyCopiedFile(source: URL, output: URL) throws {
        let sourceURL = source.standardizedFileURL
        let outputURL = output.standardizedFileURL
        let sourceSize = try fileSize(at: sourceURL)
        let outputSize = try fileSize(at: outputURL)

        guard sourceSize == outputSize else {
            throw ConversionError.verificationFailed(
                source: sourceURL,
                output: outputURL,
                expectedBytes: sourceSize,
                actualBytes: outputSize
            )
        }
    }

    private static func validateOutputDirectory(_ outputDirectory: URL) throws {
        let fm = FileManager.default
        var isDirectory: ObjCBool = false
        guard fm.fileExists(atPath: outputDirectory.path, isDirectory: &isDirectory),
              isDirectory.boolValue,
              fm.isWritableFile(atPath: outputDirectory.path)
        else {
            throw ConversionError.outputDirectoryNotWritable(outputDirectory)
        }
    }

    private static func fileSize(at url: URL) throws -> Int64 {
        let fm = FileManager.default
        guard fm.fileExists(atPath: url.path) else {
            throw ConversionError.sourceNotFound(url)
        }

        let attributes = try fm.attributesOfItem(atPath: url.path)
        return (attributes[.size] as? NSNumber)?.int64Value ?? 0
    }
}
