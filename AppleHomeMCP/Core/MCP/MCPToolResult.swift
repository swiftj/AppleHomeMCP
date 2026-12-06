import Foundation

/// Builds the `result` object of a `tools/call` reply.
///
/// Success is `{"content":[{"type":"text","text":<JSON>}]}` where the text is the
/// handler's output as pretty-printed JSON with sorted keys. A failure has the same
/// shape plus `"isError": true`, and its JSON text holds `error` (the message),
/// `success: false` and any extra fields the error carried.
enum MCPToolResult {
    static func success(_ output: [String: Any]) -> [String: Any] {
        guard let text = MCPJSON.prettyString(output) else {
            return failure("Tool returned a value that cannot be encoded as JSON")
        }
        return ["content": [["type": "text", "text": text]]]
    }

    static func failure(_ message: String, extra: [String: Any] = [:]) -> [String: Any] {
        var body = extra
        body["error"] = message
        body["success"] = false
        // Fall back to the bare message if the extra fields are not valid JSON.
        let text = MCPJSON.prettyString(body)
            ?? MCPJSON.prettyString(["error": message, "success": false])
            ?? "{}"
        return ["content": [["type": "text", "text": text]], "isError": true]
    }

    static func failure(_ error: Error) -> [String: Any] {
        if let toolError = error as? MCPToolError {
            return failure(toolError.message, extra: toolError.extra)
        }
        return failure(error.localizedDescription)
    }
}
