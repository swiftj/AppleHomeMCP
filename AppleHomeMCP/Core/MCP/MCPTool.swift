import Foundation

/// One MCP tool: what `tools/list` advertises plus the code that runs it.
struct MCPTool {
    /// Takes the validated `arguments` object and returns the JSON object to send back.
    /// Throw `MCPToolError` (or any error) to report a failure.
    typealias Handler = (_ arguments: [String: Any]) async throws -> [String: Any]

    /// Used when a tool does not set its own timeout, in seconds.
    static let defaultTimeout: TimeInterval = 15

    let name: String
    let description: String
    /// JSON Schema for the arguments, as a JSONSerialization-compatible dictionary.
    let inputSchema: [String: Any]
    let riskTier: RiskTier
    /// Seconds the handler may run before the call is answered with an error.
    let timeout: TimeInterval
    let handler: Handler

    init(
        name: String,
        description: String,
        inputSchema: [String: Any] = MCPTool.emptySchema,
        riskTier: RiskTier,
        timeout: TimeInterval = MCPTool.defaultTimeout,
        handler: @escaping Handler
    ) {
        self.name = name
        self.description = description
        self.inputSchema = inputSchema
        self.riskTier = riskTier
        self.timeout = timeout
        self.handler = handler
    }

    /// Schema for a tool that takes no arguments.
    static var emptySchema: [String: Any] {
        ["type": "object", "properties": [String: Any](), "required": [String]()]
    }
}

/// An error a tool handler throws to fail a call with a message and, optionally,
/// extra JSON fields for the client (for example the candidates for an ambiguous name).
struct MCPToolError: Error, LocalizedError {
    let message: String
    /// Merged into the error body next to `error` and `success`. Must be valid JSON.
    let extra: [String: Any]

    init(_ message: String, extra: [String: Any] = [:]) {
        self.message = message
        self.extra = extra
    }

    var errorDescription: String? { message }
}
