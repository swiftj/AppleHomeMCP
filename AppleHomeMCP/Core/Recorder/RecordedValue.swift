import Foundation

/// A characteristic value as the recorder stores it. Each case round-trips through
/// the database with its type intact, so `true` does not come back as `1`.
enum RecordedValue: Equatable {
    case null
    case bool(Bool)
    case integer(Int)
    case double(Double)
    case string(String)
    case data(Data)

    /// Wraps a value as HomeKit or JSON delivers it. Anything that is not a boolean,
    /// number, string or `Data` is stored as its description.
    init(_ value: Any?) {
        guard let value, !(value is NSNull) else {
            self = .null
            return
        }
        if let recorded = value as? RecordedValue {
            self = recorded
        } else if let string = value as? String {
            self = .string(string)
        } else if let data = value as? Data {
            self = .data(data)
        } else if let number = value as? NSNumber {
            if MCPJSON.isBoolean(number) {
                self = .bool(number.boolValue)
            } else if !CFNumberIsFloatType(number), let int = Int(exactly: number) {
                self = .integer(int)
            } else {
                // A non-finite number has no JSON form and no meaning as a reading.
                self = number.doubleValue.isFinite ? .double(number.doubleValue) : .null
            }
        } else {
            self = .string(String(describing: value))
        }
    }

    /// The value as JSON: null, boolean, number, string, or base64 for binary data.
    var json: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .integer(let value): return value
        case .double(let value): return value.isFinite ? value : NSNull()
        case .string(let value): return value
        case .data(let value): return value.base64EncodedString()
        }
    }

    /// The value as a number, for integers and floats only. Booleans are not numeric:
    /// a minimum and maximum of an on/off state says nothing.
    var numeric: Double? {
        switch self {
        case .integer(let value): return Double(value)
        case .double(let value): return value.isFinite ? value : nil
        case .null, .bool, .string, .data: return nil
        }
    }

    /// True when two values are the same reading, as `CharacteristicValue.matches` judges
    /// it: numbers within 0.0001 of each other, and a boolean equal to 0 or 1. HomeKit
    /// reports a written `true` back as `1` on some accessories.
    func matches(_ other: RecordedValue) -> Bool {
        if let lhs = comparableNumber, let rhs = other.comparableNumber {
            return abs(lhs - rhs) < 0.0001
        }
        return self == other
    }

    private var comparableNumber: Double? {
        if case .bool(let value) = self { return value ? 1 : 0 }
        return numeric
    }
}
