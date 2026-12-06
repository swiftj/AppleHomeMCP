import Foundation

/// Checks a tool call's arguments against the tool's input schema before the handler runs.
///
/// This covers only what the tools need: every `required` key is present, and each
/// argument whose property declares a `type` of string, integer, number, boolean,
/// object or array has that type. Properties without a `type`, unknown type names and
/// arguments the schema does not mention are accepted. A null argument counts as absent.
enum MCPArgumentValidator {
    /// Throws an `MCPToolError` describing the first problem found.
    static func validate(_ arguments: [String: Any], against schema: [String: Any]) throws {
        let required = schema["required"] as? [String] ?? []
        let missing = required.filter { isAbsent(arguments[$0]) }
        if !missing.isEmpty {
            let names = missing.map { "'\($0)'" }.joined(separator: ", ")
            throw MCPToolError(
                "Missing required argument\(missing.count == 1 ? "" : "s"): \(names)",
                extra: ["missing": missing]
            )
        }

        let properties = schema["properties"] as? [String: Any] ?? [:]
        for key in arguments.keys.sorted() {
            guard let value = arguments[key], !isAbsent(value),
                  let property = properties[key] as? [String: Any],
                  let type = property["type"] as? String,
                  !matches(value, type: type) else { continue }
            throw MCPToolError(
                "Argument '\(key)' must be \(article(type)) \(type)",
                extra: ["argument": key, "expected": type]
            )
        }
    }

    private static func isAbsent(_ value: Any?) -> Bool {
        value == nil || value is NSNull
    }

    private static func matches(_ value: Any, type: String) -> Bool {
        switch type {
        case "string":
            return value is String
        case "boolean":
            return MCPJSON.isBoolean(value)
        case "number":
            return value is NSNumber && !MCPJSON.isBoolean(value)
        case "integer":
            guard let number = value as? NSNumber, !MCPJSON.isBoolean(number) else { return false }
            return Int(exactly: number) != nil
        case "object":
            return value is [String: Any]
        case "array":
            return value is [Any]
        default:
            return true
        }
    }

    private static func article(_ type: String) -> String {
        ["integer", "object", "array"].contains(type) ? "an" : "a"
    }
}
