import Foundation

/// A JSON value that is not an array or object: what a characteristic value looks like in the change log.
enum JSONScalar: Equatable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)

    /// Wraps a value as JSONSerialization or a tool handler holds it. Nil and NSNull become
    /// `.null`, as does a number that is not finite. Returns nil for arrays, objects and
    /// anything else that is not a scalar.
    init?(any value: Any?) {
        guard let value, !(value is NSNull) else {
            self = .null
            return
        }
        if let string = value as? String {
            self = .string(string)
        } else if let number = value as? NSNumber {
            if MCPJSON.isBoolean(number) {
                self = .bool(number.boolValue)
            } else if let int = Int(exactly: number) {
                self = .int(int)
            } else {
                self = number.doubleValue.isFinite ? .double(number.doubleValue) : .null
            }
        } else {
            return nil
        }
    }

    /// The value for JSONSerialization.
    var jsonValue: Any {
        switch self {
        case .null: return NSNull()
        case .bool(let value): return value
        case .int(let value): return value
        case .double(let value): return value.isFinite ? value : NSNull()
        case .string(let value): return value
        }
    }

    /// Numbers compare by value, so `.int(21)` equals `.double(21.0)`: JSON does not tell
    /// them apart, and a whole double comes back from a file as an int.
    static func == (lhs: JSONScalar, rhs: JSONScalar) -> Bool {
        switch (lhs, rhs) {
        case (.null, .null): return true
        case let (.bool(l), .bool(r)): return l == r
        case let (.string(l), .string(r)): return l == r
        case let (.int(l), .int(r)): return l == r
        case let (.double(l), .double(r)): return l == r
        case let (.int(l), .double(r)), let (.double(r), .int(l)): return Double(l) == r
        default: return false
        }
    }
}

extension JSONScalar: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() {
            self = .null
        } else if let value = try? container.decode(Bool.self) {
            self = .bool(value)
        } else if let value = try? container.decode(Int.self) {
            self = .int(value)
        } else if let value = try? container.decode(Double.self) {
            self = .double(value)
        } else if let value = try? container.decode(String.self) {
            self = .string(value)
        } else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Expected a JSON scalar")
        }
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .int(let value): try container.encode(value)
        case .double(let value):
            if value.isFinite { try container.encode(value) } else { try container.encodeNil() }
        case .string(let value): try container.encode(value)
        }
    }
}
