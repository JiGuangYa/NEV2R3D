import Foundation
import os

public enum ConversionPhase: Sendable {
    case copying
    case verifying
}

public struct ConversionProgress: Sendable, Equatable {
    public let completed: Int
    public let total: Int
    public let currentFileName: String
    public let currentPhase: ConversionPhase?
    public let currentPhaseFraction: Double
    public let processedBytes: Int64
    public let totalBytes: Int64
    public let fractionCompleted: Double
    public let bytesPerSecond: Double?
    public let estimatedSecondsRemaining: Double?
    /// The current file is being written to, or checked in, the backup folder.
    public let isBackingUp: Bool

    public init(
        completed: Int,
        total: Int,
        currentFileName: String,
        currentPhase: ConversionPhase? = nil,
        currentPhaseFraction: Double = 0,
        processedBytes: Int64,
        totalBytes: Int64 = 0,
        fractionCompleted: Double = 0,
        bytesPerSecond: Double? = nil,
        estimatedSecondsRemaining: Double? = nil,
        isBackingUp: Bool = false
    ) {
        self.completed = completed
        self.total = total
        self.currentFileName = currentFileName
        self.currentPhase = currentPhase
        self.currentPhaseFraction = currentPhaseFraction
        self.processedBytes = processedBytes
        self.totalBytes = totalBytes
        self.fractionCompleted = fractionCompleted
        self.bytesPerSecond = bytesPerSecond
        self.estimatedSecondsRemaining = estimatedSecondsRemaining
        self.isBackingUp = isBackingUp
    }
}

public struct BatchSummary: Sendable, Equatable {
    public let converted: Int
    public let skipped: Int
    public let failed: Int
    /// Items left pending because the batch was cancelled.
    public let unfinished: Int
    public let convertedBytes: Int64
    public let duration: TimeInterval
    public let outputDirectory: URL
    public let backupDirectory: URL?

    public init(
        converted: Int,
        skipped: Int,
        failed: Int,
        unfinished: Int,
        convertedBytes: Int64,
        duration: TimeInterval,
        outputDirectory: URL,
        backupDirectory: URL? = nil
    ) {
        self.converted = converted
        self.skipped = skipped
        self.failed = failed
        self.unfinished = unfinished
        self.convertedBytes = convertedBytes
        self.duration = duration
        self.outputDirectory = outputDirectory
        self.backupDirectory = backupDirectory
    }
}

/// Written by the background copy for every block and read by the main actor a few times a
/// second, so the UI never has to keep up with per-megabyte callbacks.
package final class TransferCounter: Sendable {
    package struct Snapshot: Sendable {
        package var phase: ConversionPhase?
        package var copiedBytes: Int64 = 0
        package var verifiedBytes: Int64 = 0
    }

    private let state = OSAllocatedUnfairLock(initialState: Snapshot())

    package init() {}

    package var snapshot: Snapshot {
        state.withLock { $0 }
    }

    package func record(_ phase: ConversionPhase, bytes: Int64) {
        state.withLock { snapshot in
            snapshot.phase = phase
            switch phase {
            case .copying:
                snapshot.copiedBytes = bytes
            case .verifying:
                snapshot.verifiedBytes = bytes
            }
        }
    }
}

package struct ThroughputEstimator: Sendable {
    private struct Sample: Sendable {
        let time: TimeInterval
        let bytes: Int64
    }

    private let window: TimeInterval
    private var samples: [Sample] = []

    package init(window: TimeInterval = 5) {
        self.window = window
    }

    package mutating func record(bytes: Int64, at time: TimeInterval) {
        samples.append(Sample(time: time, bytes: bytes))
        samples.removeAll { time - $0.time > window }
    }

    package var bytesPerSecond: Double? {
        guard let first = samples.first, let last = samples.last, last.time - first.time >= 1 else {
            return nil
        }
        return Double(last.bytes - first.bytes) / (last.time - first.time)
    }
}
