import Foundation

/// Turns one decoded JSON-RPC message into the reply to send, running tools from a registry.
///
/// The dispatcher does no I/O: the caller reads a line, decodes it, awaits `handle`,
/// and writes the returned message if there is one.
final class MCPDispatcher {
    /// MCP protocol revisions this core speaks, oldest first.
    static let defaultSupportedProtocolVersions = ["2024-11-05", "2025-03-26", "2025-06-18"]

    let serverName: String
    let serverVersion: String
    /// Oldest first; the last entry is offered when the client asks for an unknown revision.
    let supportedProtocolVersions: [String]
    let registry: MCPToolRegistry

    init(
        serverName: String,
        serverVersion: String,
        registry: MCPToolRegistry,
        supportedProtocolVersions: [String] = MCPDispatcher.defaultSupportedProtocolVersions
    ) {
        precondition(!supportedProtocolVersions.isEmpty, "At least one protocol version is required")
        self.serverName = serverName
        self.serverVersion = serverVersion
        self.registry = registry
        self.supportedProtocolVersions = supportedProtocolVersions
    }

    /// Handles one message. Returns the reply, or nil when none is due: notifications
    /// (messages without an id) and responses are never answered.
    func handle(_ message: [String: Any]) async -> [String: Any]? {
        let rawID = message["id"]
        let hasID = rawID != nil && !(rawID is NSNull)
        let id = JSONRPCID(json: rawID)

        guard let method = message["method"] as? String else {
            // A response to something we never asked, or not a request at all.
            if message["result"] != nil || message["error"] != nil || !hasID { return nil }
            return errorReply(id: id, code: JSONRPCErrorCode.invalidRequest, message: "Invalid request: missing method")
        }
        guard hasID else { return nil }
        guard let id else {
            return errorReply(id: nil, code: JSONRPCErrorCode.invalidRequest, message: "Invalid request: id must be a string or an integer")
        }

        let params = message["params"] as? [String: Any] ?? [:]

        switch method {
        case "initialize":
            return reply(id: id, result: [
                "protocolVersion": negotiatedProtocolVersion(requested: params["protocolVersion"] as? String),
                "capabilities": ["tools": [String: Any]()],
                "serverInfo": ["name": serverName, "version": serverVersion]
            ])

        case "ping":
            return reply(id: id, result: [:])

        case "tools/list":
            return reply(id: id, result: ["tools": registry.listPayload()])

        case "tools/call":
            guard let name = params["name"] as? String else {
                return errorReply(id: id, code: JSONRPCErrorCode.invalidParams, message: "tools/call requires a string 'name'")
            }
            return reply(id: id, result: await callTool(named: name, rawArguments: params["arguments"]))

        default:
            return errorReply(id: id, code: JSONRPCErrorCode.methodNotFound, message: "Method not found: \(method)")
        }
    }

    /// The revision to answer `initialize` with: the client's if supported, else the newest.
    func negotiatedProtocolVersion(requested: String?) -> String {
        if let requested, supportedProtocolVersions.contains(requested) {
            return requested
        }
        return supportedProtocolVersions[supportedProtocolVersions.count - 1]
    }

    /// Validates the arguments, runs the tool under its timeout and returns the
    /// `tools/call` result object. Every failure comes back as an `isError` result.
    func callTool(named name: String, rawArguments: Any?) async -> [String: Any] {
        guard let tool = registry.tool(named: name) else {
            return MCPToolResult.failure("Unknown tool: \(name)")
        }

        let arguments: [String: Any]
        if rawArguments == nil || rawArguments is NSNull {
            arguments = [:]
        } else if let object = rawArguments as? [String: Any] {
            arguments = object
        } else {
            return MCPToolResult.failure("Arguments for '\(name)' must be a JSON object")
        }

        do {
            try MCPArgumentValidator.validate(arguments, against: tool.inputSchema)
            let output = try await MCPTimeout.run(seconds: tool.timeout) {
                try await tool.handler(arguments)
            }
            return MCPToolResult.success(output)
        } catch is MCPTimeout.TimedOut {
            return MCPToolResult.failure(
                "Tool '\(name)' timed out after \(MCPTimeout.describe(tool.timeout)) seconds",
                extra: ["timedOut": true]
            )
        } catch {
            return MCPToolResult.failure(error)
        }
    }

    private func reply(id: JSONRPCID, result: [String: Any]) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id.jsonValue, "result": result]
    }

    private func errorReply(id: JSONRPCID?, code: Int, message: String) -> [String: Any] {
        ["jsonrpc": "2.0", "id": id?.jsonValue ?? NSNull(), "error": ["code": code, "message": message] as [String: Any]]
    }
}
