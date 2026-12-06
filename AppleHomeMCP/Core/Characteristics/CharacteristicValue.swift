import Foundation

/// Converts values between JSON and what a characteristic holds, and validates
/// a value against the characteristic's own metadata before it is written.
enum CharacteristicValue {
    /// The broad kind of a characteristic's value.
    enum Kind: Equatable {
        case bool, integer, float, string
        case unsupported(String)
    }

    /// The kind from HomeKit's metadata format string ("bool", "uint8", "float", ...),
    /// falling back to the catalogue when the accessory supplies no metadata.
    static func kind(metadataFormat: String?, catalogue: HAPCharacteristicEntry?) -> Kind? {
        if let format = metadataFormat?.lowercased() {
            switch format {
            case "bool": return .bool
            case "int", "uint8", "uint16", "uint32", "uint64": return .integer
            case "float": return .float
            case "string": return .string
            default: return .unsupported(format)
            }
        }
        guard let catalogue else { return nil }
        switch catalogue.format {
        case .bool: return .bool
        case .int: return .integer
        case .float: return .float
        case .string: return .string
        case .data, .tlv: return .unsupported(catalogue.format.rawValue)
        }
    }

    // MARK: - Presenting

    /// A characteristic value as JSON: booleans as booleans, numbers as numbers,
    /// binary data as base64, nil as null.
    static func json(_ value: Any?, kind: Kind?) -> Any {
        guard let value, !(value is NSNull) else { return NSNull() }
        switch kind {
        case .bool:
            if let bool = boolean(from: value) { return bool }
        case .integer:
            if let number = value as? NSNumber, let int = Int(exactly: number.doubleValue.rounded()) { return int }
        case .float:
            if let number = value as? NSNumber, number.doubleValue.isFinite { return number.doubleValue }
        case .string, .unsupported, .none:
            break
        }
        if let data = value as? Data { return data.base64EncodedString() }
        if let string = value as? String { return string }
        if let number = value as? NSNumber {
            if MCPJSON.isBoolean(number) { return number.boolValue }
            return number.doubleValue.isFinite ? number : NSNull()
        }
        if JSONSerialization.isValidJSONObject([value]) { return value }
        return String(describing: value)
    }

    /// True when two characteristic values are the same for read-back purposes.
    static func matches(_ lhs: Any?, _ rhs: Any?) -> Bool {
        switch (lhs, rhs) {
        case (nil, nil):
            return true
        case let (l as NSNumber, r as NSNumber):
            return abs(l.doubleValue - r.doubleValue) < 0.0001
        case let (l as String, r as String):
            return l == r
        default:
            return false
        }
    }

    // MARK: - Coercing and validating

    /// Turns a JSON value into the value to write, or throws `CharacteristicError.invalidValue`
    /// naming the reason and, where there is one, the nearest valid value.
    static func coerce(_ input: Any?, name: String, kind: Kind,
                       metadata: CharacteristicMetadata?, catalogue: HAPCharacteristicEntry?) throws -> Any {
        guard let input, !(input is NSNull) else {
            throw CharacteristicError.invalidValue(name: name, reason: "a value is required", fields: [:])
        }

        switch kind {
        case .bool:
            guard let bool = boolean(from: input) else {
                throw CharacteristicError.invalidValue(name: name, reason: "expected true or false", fields: [:])
            }
            return bool

        case .integer:
            let number = try integer(from: input, name: name, catalogue: catalogue)
            return try validated(Double(number), name: name, metadata: metadata, catalogue: catalogue, integral: true)

        case .float:
            guard let number = double(from: input) else {
                throw CharacteristicError.invalidValue(name: name, reason: "expected a number", fields: [:])
            }
            return try validated(number, name: name, metadata: metadata, catalogue: catalogue, integral: false)

        case .string:
            guard let string = input as? String else {
                throw CharacteristicError.invalidValue(name: name, reason: "expected a string", fields: [:])
            }
            return string

        case .unsupported(let format):
            throw CharacteristicError.unsupportedFormat(name: name, format: format)
        }
    }

    private static func boolean(from value: Any) -> Bool? {
        if let number = value as? NSNumber {
            if MCPJSON.isBoolean(number) { return number.boolValue }
            if number.doubleValue == 0 { return false }
            if number.doubleValue == 1 { return true }
            return nil
        }
        if let string = value as? String {
            switch string.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() {
            case "true", "on", "yes", "1": return true
            case "false", "off", "no", "0": return false
            default: return nil
            }
        }
        return nil
    }

    private static func double(from value: Any) -> Double? {
        if let number = value as? NSNumber, !MCPJSON.isBoolean(number) {
            return number.doubleValue.isFinite ? number.doubleValue : nil
        }
        if let string = value as? String {
            return Double(string.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap { $0.isFinite ? $0 : nil }
        }
        return nil
    }

    /// Accepts an integer, a whole-number string, true/false (as 1/0) or an enum label.
    private static func integer(from value: Any, name: String, catalogue: HAPCharacteristicEntry?) throws -> Int {
        if let number = value as? NSNumber, MCPJSON.isBoolean(number) {
            return number.boolValue ? 1 : 0
        }
        if let string = value as? String, let raw = catalogue?.rawValue(forLabel: string) {
            return raw
        }
        if let number = double(from: value) {
            if let int = Int(exactly: number) { return int }
            throw CharacteristicError.invalidValue(name: name, reason: "expected a whole number",
                                                   fields: ["nearest": Int(number.rounded())])
        }
        var fields: [String: Any] = [:]
        var reason = "expected a whole number"
        if let catalogue, catalogue.isEnum {
            fields["validValues"] = labelled(catalogue.enumLabels.keys.sorted(), catalogue: catalogue)
            reason += " or one of its labels"
        }
        throw CharacteristicError.invalidValue(name: name, reason: reason, fields: fields)
    }

    /// Checks range, step and valid values. Returns an `Int` when `integral`, else a `Double`.
    private static func validated(_ value: Double, name: String, metadata: CharacteristicMetadata?,
                                  catalogue: HAPCharacteristicEntry?, integral: Bool) throws -> Any {
        func out(_ number: Double) -> Any { integral ? Int(number.rounded()) as Any : number as Any }

        if let valid = metadata?.validValues, !valid.isEmpty {
            guard let int = Int(exactly: value), valid.contains(int) else {
                let nearest = valid.min { abs(Double($0) - value) < abs(Double($1) - value) }!
                throw CharacteristicError.invalidValue(
                    name: name, reason: "\(describe(value)) is not one of the valid values",
                    fields: ["validValues": labelled(valid, catalogue: catalogue), "nearest": nearest])
            }
            return out(value)
        }

        let minimum = metadata?.minimum
        let maximum = metadata?.maximum
        if let minimum, value < minimum {
            throw outOfRange(value, name: name, nearest: out(minimum), minimum: minimum, maximum: maximum, step: metadata?.step)
        }
        if let maximum, value > maximum {
            throw outOfRange(value, name: name, nearest: out(maximum), minimum: minimum, maximum: maximum, step: metadata?.step)
        }

        if let step = metadata?.step, step > 0 {
            let base = minimum ?? 0
            let steps = ((value - base) / step).rounded()
            var nearest = base + steps * step
            if let maximum, nearest > maximum { nearest -= step }
            if abs(nearest - value) > 0.0001 {
                var fields: [String: Any] = ["nearest": out(nearest), "step": step]
                if let minimum { fields["minimum"] = minimum }
                if let maximum { fields["maximum"] = maximum }
                throw CharacteristicError.invalidValue(
                    name: name, reason: "\(describe(value)) is not a multiple of the step \(describe(step))", fields: fields)
            }
        }
        return out(value)
    }

    private static func outOfRange(_ value: Double, name: String, nearest: Any,
                                   minimum: Double?, maximum: Double?, step: Double?) -> CharacteristicError {
        var fields: [String: Any] = ["nearest": nearest]
        if let minimum { fields["minimum"] = minimum }
        if let maximum { fields["maximum"] = maximum }
        if let step { fields["step"] = step }
        let range: String
        switch (minimum, maximum) {
        case let (min?, max?): range = "\(describe(min)) to \(describe(max))"
        case let (min?, nil): range = "\(describe(min)) or more"
        case let (nil, max?): range = "\(describe(max)) or less"
        default: range = "unknown"
        }
        return .invalidValue(name: name, reason: "\(describe(value)) is outside the valid range \(range)", fields: fields)
    }

    /// Valid values with their catalogue labels where known: `[{"value": 0, "label": "open"}]`.
    static func labelled(_ values: [Int], catalogue: HAPCharacteristicEntry?) -> [[String: Any]] {
        values.map { value in
            var item: [String: Any] = ["value": value]
            if let label = catalogue?.label(for: value) { item["label"] = label }
            return item
        }
    }

    private static func describe(_ number: Double) -> String {
        number == number.rounded() && abs(number) < 1e15 ? String(Int(number)) : String(number)
    }
}
