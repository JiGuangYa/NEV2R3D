import Foundation

public enum OutputLayout: String, CaseIterable, Sendable {
    /// Mirrors the folders below what was added; single files land at the top.
    case preserveStructure
    case flat
    /// One folder per source volume, i.e. per memory card.
    case byCard
    /// One folder per recording day, taken from the file's creation date.
    case byDate
}
