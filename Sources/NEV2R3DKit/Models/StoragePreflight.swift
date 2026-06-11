import Foundation

public struct StoragePreflight: Sendable {
    public let requiredBytes: Int64
    public let availableBytes: Int64?

    public var remainingBytes: Int64? {
        guard let availableBytes else { return nil }
        return availableBytes - requiredBytes
    }

    public var hasEnoughSpace: Bool {
        guard let availableBytes else { return true }
        return availableBytes >= requiredBytes
    }

    public init(requiredBytes: Int64, availableBytes: Int64?) {
        self.requiredBytes = requiredBytes
        self.availableBytes = availableBytes
    }
}
