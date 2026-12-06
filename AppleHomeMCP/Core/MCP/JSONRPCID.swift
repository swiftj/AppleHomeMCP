import Foundation

/// A JSON-RPC request id. The protocol allows strings and integers, and a reply
/// must echo the id back with the same type it arrived with.
enum JSONRPCID: Equatable {
    case string(String)
    case int(Int)

    /// Reads the `id` member of a decoded JSON-RPC message. Returns nil when the
    /// value is absent, null, or not a string or whole number.
    init?(json value: Any?) {
        if let string = value as? String {
            self = .string(string)
        } else if let number = value as? NSNumber, !MCPJSON.isBoolean(number),
                  let int = Int(exactly: number) {
            self = .int(int)
        } else {
            return nil
        }
    }

    /// The value to put back into a reply for JSONSerialization.
    var jsonValue: Any {
        switch self {
        case .string(let string): return string
        case .int(let int): return int
        }
    }
}

/// The JSON-RPC error codes this server uses.
enum JSONRPCErrorCode {
    static let invalidRequest = -32600
    static let methodNotFound = -32601
    static let invalidParams = -32602
}

/// Small helpers for values decoded by JSONSerialization.
enum MCPJSON {
    /// JSONSerialization decodes `true` and `1` to NSNumber alike; this tells them apart.
    static func isBoolean(_ value: Any) -> Bool {
        guard let number = value as? NSNumber else { return false }
        return CFGetTypeID(number) == CFBooleanGetTypeID()
    }

    /// Pretty-printed JSON with sorted keys, the text format tool results use.
    /// Returns nil when the object holds something JSON cannot represent.
    static func prettyString(_ object: [String: Any]) -> String? {
        guard JSONSerialization.isValidJSONObject(object),
              let data = try? JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: data, encoding: .utf8)
    }
}
