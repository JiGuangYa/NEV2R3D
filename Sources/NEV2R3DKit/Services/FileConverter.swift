import Darwin
import Foundation

public enum FileConverter {
    public enum ConversionError: LocalizedError {
        case sourceNotFound(URL)
        case outputDirectoryNotWritable(URL)
        case outputAlreadyExists(URL)
        case existingOutputDiffers(URL)
        case verificationFailed(source: URL, output: URL, expectedBytes: Int64, actualBytes: Int64)
        case contentMismatch(output: URL)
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
            case .existingOutputDiffers(let url):
                return "A different file already exists at the output: \(url.lastPathComponent)"
            case .verificationFailed(_, let output, let expectedBytes, let actualBytes):
                return "Verification failed for \(output.lastPathComponent): expected \(expectedBytes) bytes, got \(actualBytes) bytes"
            case .contentMismatch(let output):
                return "Verification failed for \(output.lastPathComponent): contents differ from the source"
            case .deleteOriginalFailed(let url, let error):
                return "Failed to delete original file \(url.lastPathComponent): \(error.localizedDescription)"
            case .copyFailed(let error):
                return "Copy failed: \(error.localizedDescription)"
            }
        }
    }

    package static let partialFileSuffix = "nev2r3d-partial"
    private static let comparisonChunkSize = 8 * 1024 * 1024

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

    /// Copies through a hidden partial file that is only renamed to `outputURL` once it is
    /// complete, synced and verified, so a failed or interrupted copy never sits under the
    /// final name where a later "skip existing" run would trust it.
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

        try Task.checkCancellation()

        let partialURL = partialURL(for: destinationURL)
        try? fm.removeItem(at: partialURL)

        do {
            let wasCloned = try copyFile(from: sourceURL.resolvingSymlinksInPath(), to: partialURL)
            try synchronize(partialURL)

            if verify {
                try compare(
                    source: sourceURL,
                    candidate: partialURL,
                    reportedOutput: destinationURL,
                    compareContents: !wasCloned
                )
            }

            do {
                try fm.moveItem(at: partialURL, to: destinationURL)
            } catch {
                if fm.fileExists(atPath: destinationURL.path) {
                    throw ConversionError.outputAlreadyExists(destinationURL)
                }
                throw ConversionError.copyFailed(underlying: error)
            }
        } catch {
            try? fm.removeItem(at: partialURL)
            throw error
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

    public static func verifyCopiedFile(source: URL, output: URL, compareContents: Bool = true) throws {
        let outputURL = output.standardizedFileURL
        try compare(
            source: source.standardizedFileURL,
            candidate: outputURL,
            reportedOutput: outputURL,
            compareContents: compareContents
        )
    }

    package static func partialURL(for outputURL: URL) -> URL {
        outputURL.deletingLastPathComponent()
            .appendingPathComponent(".\(outputURL.lastPathComponent).\(partialFileSuffix)")
    }

    /// Returns whether the copy was an APFS clone, which shares the source's blocks and needs no
    /// content comparison.
    @discardableResult
    package static func copyFile(from source: URL, to destination: URL, allowClone: Bool = true) throws -> Bool {
        guard let state = copyfile_state_alloc() else {
            throw ConversionError.copyFailed(underlying: POSIXError(.ENOMEM))
        }
        defer {
            copyfile_state_free(state)
        }

        // Runs synchronously on the copying thread, which is still inside the calling task.
        let callback: copyfile_callback_t = { _, _, _, _, _, _ in
            Task.isCancelled ? COPYFILE_QUIT : COPYFILE_CONTINUE
        }
        copyfile_state_set(state, UInt32(COPYFILE_STATE_STATUS_CB), unsafeBitCast(callback, to: UnsafeRawPointer.self))

        var flags = COPYFILE_ALL | COPYFILE_EXCL
        if allowClone {
            flags |= COPYFILE_CLONE
        }

        guard copyfile(source.path, destination.path, state, copyfile_flags_t(flags)) == 0 else {
            let code = errno
            if code == ECANCELED {
                throw CancellationError()
            }
            throw ConversionError.copyFailed(underlying: POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO))
        }

        var wasCloned = false
        copyfile_state_get(state, UInt32(COPYFILE_STATE_WAS_CLONED), &wasCloned)
        return wasCloned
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

    private static func synchronize(_ url: URL) throws {
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer {
                try? handle.close()
            }
            // F_FULLFSYNC also flushes the drive's write cache; volumes that lack it fall back to fsync.
            if fcntl(handle.fileDescriptor, F_FULLFSYNC) == -1 {
                try handle.synchronize()
            }
        } catch {
            throw ConversionError.copyFailed(underlying: error)
        }
    }

    private static func compare(source: URL, candidate: URL, reportedOutput: URL, compareContents: Bool) throws {
        let sourceSize = try fileSize(at: source)
        let candidateSize = try fileSize(at: candidate)

        guard sourceSize == candidateSize else {
            throw ConversionError.verificationFailed(
                source: source,
                output: reportedOutput,
                expectedBytes: sourceSize,
                actualBytes: candidateSize
            )
        }

        if compareContents, try !contentsEqual(source, candidate) {
            throw ConversionError.contentMismatch(output: reportedOutput)
        }
    }

    private static func contentsEqual(_ first: URL, _ second: URL) throws -> Bool {
        let firstHandle = try FileHandle(forReadingFrom: first)
        defer {
            try? firstHandle.close()
        }
        let secondHandle = try FileHandle(forReadingFrom: second)
        defer {
            try? secondHandle.close()
        }

        // Keep multi-gigabyte comparisons from evicting everything else in the page cache.
        _ = fcntl(firstHandle.fileDescriptor, F_NOCACHE, 1)
        _ = fcntl(secondHandle.fileDescriptor, F_NOCACHE, 1)

        while true {
            try Task.checkCancellation()
            let firstChunk = try firstHandle.read(upToCount: comparisonChunkSize) ?? Data()
            let secondChunk = try secondHandle.read(upToCount: comparisonChunkSize) ?? Data()

            guard firstChunk == secondChunk else { return false }
            if firstChunk.isEmpty { return true }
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
