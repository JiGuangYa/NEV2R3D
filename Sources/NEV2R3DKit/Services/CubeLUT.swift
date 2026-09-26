import Foundation

package struct CubeLUT: Sendable {
    package let dimension: Int
    package let data: Data
    package let minimum: SIMD3<Float>
    package let maximum: SIMD3<Float>

    package static func parse(_ data: Data) throws -> CubeLUT {
        guard data.count <= 64 * 1024 * 1024,
              let text = String(data: data, encoding: .utf8) else { throw LUTError.invalid }
        var dimension: Int?
        var minimum = SIMD3<Float>(repeating: 0)
        var maximum = SIMD3<Float>(repeating: 1)
        var values: [Float] = []
        var headers: Set<String> = []
        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let first = parts.first else { continue }
            if first == "TITLE" { continue }
            if first == "LUT_3D_SIZE" || first == "DOMAIN_MIN" || first == "DOMAIN_MAX" {
                guard values.isEmpty, headers.insert(String(first)).inserted else { throw LUTError.invalid }
                if first == "LUT_3D_SIZE" {
                    guard parts.count == 2, let size = Int(parts[1]), (2...65).contains(size) else { throw LUTError.invalid }
                    dimension = size
                } else {
                    guard parts.count == 4 else { throw LUTError.invalid }
                    let numbers = parts.dropFirst().compactMap { Float($0) }
                    guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else { throw LUTError.invalid }
                    let vector = SIMD3<Float>(numbers)
                    if first == "DOMAIN_MIN" { minimum = vector } else { maximum = vector }
                }
            } else {
                if first.hasPrefix("LUT_") { throw LUTError.unsupported }
                guard let dimension, parts.count == 3, values.count < dimension * dimension * dimension * 4 else { throw LUTError.invalid }
                let numbers = parts.compactMap { Float($0) }
                guard numbers.count == 3, numbers.allSatisfy(\.isFinite) else { throw LUTError.invalid }
                values.append(contentsOf: numbers)
                values.append(1)
            }
        }
        guard let dimension, values.count == dimension * dimension * dimension * 4,
              (0..<3).allSatisfy({ maximum[$0] > minimum[$0] }) else { throw LUTError.invalid }
        return CubeLUT(dimension: dimension, data: values.withUnsafeBytes { Data($0) }, minimum: minimum, maximum: maximum)
    }
}

package enum LUTError: LocalizedError {
    case invalid, unsupported, render

    package var errorDescription: String? {
        switch self {
        case .invalid: L10n.string(.lutInvalid)
        case .unsupported: L10n.string(.lutUnsupported)
        case .render: L10n.string(.lutRenderError)
        }
    }
}
