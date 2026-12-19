import Foundation

/// Single Source of Truth (SSOT) for Vellum's 4-color annotation palette specification and HEX codec.
public struct RGBTuple: Equatable, Sendable {
    public let r: Double
    public let g: Double
    public let b: Double

    public init(r: Double, g: Double, b: Double) {
        self.r = min(1, max(0, r))
        self.g = min(1, max(0, g))
        self.b = min(1, max(0, b))
    }
}

public enum AnnotationPaletteSlot: String, CaseIterable, Sendable {
    case cyan
    case yellow
    case green
    case pink

    /// Spec-mandated ordered default HEX values: 73FDFF, FFFC79, 04E472, FF8AD8.
    public var defaultHex: String {
        switch self {
        case .cyan: return "73FDFF"
        case .yellow: return "FFFC79"
        case .green: return "04E472"
        case .pink: return "FF8AD8"
        }
    }

    public var defaultRGB: RGBTuple {
        // Safe because defaultHex is a compile-time 6-digit hex constant covered by unit tests.
        AnnotationPaletteCodec.parseHex(defaultHex)!
    }
}

public enum AnnotationPaletteCodec {
    /// Parses a 6-digit RGB HEX string (optional leading `#`). Rejects malformed lengths or non-hex chars fail-closed.
    public static func parseHex(_ raw: String) -> RGBTuple? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = trimmed.hasPrefix("#") ? String(trimmed.dropFirst()) : trimmed
        guard stripped.count == 6,
              stripped.allSatisfy({ $0.isHexDigit }),
              let value = UInt32(stripped, radix: 16) else {
            return nil
        }
        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0
        return RGBTuple(r: r, g: g, b: b)
    }

    /// Formats an RGBTuple to uppercase 6-digit HEX without leading `#`.
    public static func formatHex(_ rgb: RGBTuple) -> String {
        let ri = Int((min(1, max(0, rgb.r)) * 255.0).rounded())
        let gi = Int((min(1, max(0, rgb.g)) * 255.0).rounded())
        let bi = Int((min(1, max(0, rgb.b)) * 255.0).rounded())
        return String(format: "%02X%02X%02X", ri, gi, bi)
    }
}
