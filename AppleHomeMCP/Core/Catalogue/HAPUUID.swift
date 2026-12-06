import Foundation

/// Normalises HomeKit Accessory Protocol type UUIDs.
///
/// Apple-defined services and characteristics share one base UUID and differ only in
/// the first eight hex digits, so `000000D8-0000-1000-8000-0026BB765291` is usually
/// written as `D8`. Vendor types use unrelated UUIDs and are left exactly as given.
enum HAPUUID {
    /// Everything after the first eight hex digits of an Apple-defined type.
    static let baseSuffix = "-0000-1000-8000-0026BB765291"

    /// True for a full UUID on Apple's base (any case) or a short hex form.
    static func isAppleDefined(_ value: String) -> Bool {
        appleHex(value) != nil
    }

    /// The full upper-case UUID for an Apple-defined type given in full or short form
    /// ("D8", "0xD8", "113"). Any other string, such as a vendor UUID, is returned unchanged.
    static func normalize(_ value: String) -> String {
        guard let hex = appleHex(value) else { return value }
        return hex + baseSuffix
    }

    /// The short hex form of an Apple-defined type ("D8", "113"), or nil for anything else.
    static func short(_ value: String) -> String? {
        guard let hex = appleHex(value) else { return nil }
        let trimmed = hex.drop { $0 == "0" }
        return trimmed.isEmpty ? "0" : String(trimmed)
    }

    /// The eight upper-case hex digits that identify an Apple-defined type.
    private static func appleHex(_ value: String) -> String? {
        let text = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.count == 36 {
            let upper = text.uppercased()
            guard upper.hasSuffix(baseSuffix) else { return nil }
            let head = String(upper.prefix(8))
            return head.allSatisfy(isHex) ? head : nil
        }
        var hex = Substring(text)
        if hex.hasPrefix("0x") || hex.hasPrefix("0X") {
            hex = hex.dropFirst(2)
        }
        guard (1...8).contains(hex.count), hex.allSatisfy(isHex) else { return nil }
        return String(repeating: "0", count: 8 - hex.count) + hex.uppercased()
    }

    private static func isHex(_ character: Character) -> Bool {
        character.isASCII && character.isHexDigit
    }
}
