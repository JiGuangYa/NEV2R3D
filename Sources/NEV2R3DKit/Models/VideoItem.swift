import Foundation

public struct VideoItem: Identifiable, Sendable, Equatable, Hashable {
    public let id: UUID
    public let url: URL
    public let fileSize: Int64

    public init(url: URL) {
        self.id = UUID()
        self.url = url.standardizedFileURL
        self.fileSize = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int64) ?? 0
    }

    public var isConvertibleSource: Bool {
        switch url.pathExtension.lowercased() {
        case "nev":
            return true
        default:
            return false
        }
    }
}
