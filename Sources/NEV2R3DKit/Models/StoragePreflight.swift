import Foundation

public struct StoragePreflight: Sendable {
    public let requiredBytes: Int64
    public let availableBytes: Int64?
    public let totalBytes: Int64?

    public var remainingBytes: Int64? {
        guard let availableBytes else { return nil }
        return availableBytes - requiredBytes
    }

    public var hasEnoughSpace: Bool {
        guard let availableBytes else { return true }
        return availableBytes >= requiredBytes
    }

    /// Share of the volume already in use, for the capacity bar.
    package var usedFraction: Double? {
        guard let totalBytes, let availableBytes, totalBytes > 0 else { return nil }
        return min(max(Double(totalBytes - availableBytes) / Double(totalBytes), 0), 1)
    }

    /// Share of the volume this batch needs, capped at the free space so the bar never overflows.
    package var requiredFraction: Double? {
        guard let totalBytes, let availableBytes, totalBytes > 0 else { return nil }
        return Double(min(max(requiredBytes, 0), max(availableBytes, 0))) / Double(totalBytes)
    }

    public init(requiredBytes: Int64, availableBytes: Int64?, totalBytes: Int64? = nil) {
        self.requiredBytes = requiredBytes
        self.availableBytes = availableBytes
        self.totalBytes = totalBytes
    }
}
