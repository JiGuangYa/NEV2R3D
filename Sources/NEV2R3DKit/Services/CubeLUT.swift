import Foundation

package struct CubeLUT: Sendable {
    package let dimension: Int
    package let data: Data
    package let minimum: SIMD3<Float>
    package let maximum: SIMD3<Float>

    /// Parses a 3D .cube file. Header keywords must come before the table, each at most once;
    /// 1D and other LUT_ variants are rejected as unsupported rather than invalid.
    package static func parse(_ data: Data) throws -> CubeLUT {
        guard data.count <= 64 * 1024 * 1024, let text = String(data: data, encoding: .utf8) else {
            throw LUTError.invalid
        }

        var dimension: Int?
        var minimum = SIMD3<Float>(repeating: 0)
        var maximum = SIMD3<Float>(repeating: 1)
        var values: [Float] = []
        var headers: Set<String> = []

        for rawLine in text.split(whereSeparator: \.isNewline) {
            let line = rawLine.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            let parts = line.split(whereSeparator: \.isWhitespace)
            guard let keyword = parts.first, keyword != "TITLE" else { continue }

            switch keyword {
            case "LUT_3D_SIZE", "DOMAIN_MIN", "DOMAIN_MAX":
                guard values.isEmpty, headers.insert(String(keyword)).inserted else {
                    throw LUTError.invalid
                }
                if keyword == "LUT_3D_SIZE" {
                    guard parts.count == 2, let size = Int(parts[1]), (2...65).contains(size) else {
                        throw LUTError.invalid
                    }
                    dimension = size
                } else {
                    let vector = try triple(parts.dropFirst())
                    if keyword == "DOMAIN_MIN" {
                        minimum = vector
                    } else {
                        maximum = vector
                    }
                }
            default:
                if keyword.hasPrefix("LUT_") {
                    throw LUTError.unsupported
                }
                guard let dimension, values.count < dimension * dimension * dimension * 4 else {
                    throw LUTError.invalid
                }
                let color = try triple(parts[...])
                values.append(contentsOf: [color.x, color.y, color.z, 1])
            }
        }

        guard let dimension,
              values.count == dimension * dimension * dimension * 4,
              (0..<3).allSatisfy({ maximum[$0] > minimum[$0] })
        else {
            throw LUTError.invalid
        }

        return CubeLUT(
            dimension: dimension,
            data: values.withUnsafeBytes { Data($0) },
            minimum: minimum,
            maximum: maximum
        )
    }

    private static func triple(_ parts: ArraySlice<Substring>) throws -> SIMD3<Float> {
        let numbers = parts.compactMap { Float($0) }
        guard parts.count == 3, numbers.count == 3, numbers.allSatisfy(\.isFinite) else {
            throw LUTError.invalid
        }
        return SIMD3<Float>(numbers)
    }
}

package enum LUTError: LocalizedError {
    case invalid
    case unsupported
    case render

    package var errorDescription: String? {
        switch self {
        case .invalid: L10n.string(.lutInvalid)
        case .unsupported: L10n.string(.lutUnsupported)
        case .render: L10n.string(.lutRenderError)
        }
    }
}
