import Foundation
import HomeKit

/// Locks, garage doors, doors and security systems, and the record of every write.
///
/// These actions have a tool of their own because MCP clients grant permission per tool:
/// the user can allow everyday control and still be asked about every unlock.
enum SafetyTools {
    static var all: [MCPTool] {
        [controlSecureDevice, getChangeLog]
    }

    static let controlSecureDevice = MCPTool(
        name: SecureControl.toolName,
        description: "The only tool that operates locks, garage doors, doors and security systems. Takes the device id (not a name) and one action: lock, unlock, open, close, arm_home, arm_away, arm_night or disarm. Returns the previous, requested and read-back state.",
        inputSchema: [
            "type": "object",
            "properties": [
                "id": ["type": "string", "description": "The device id from list_devices. Names are not accepted here."],
                "action": ["type": "string", "enum": SecureControl.actionNames, "description": "What to do"]
            ],
            "required": ["id", "action"]
        ],
        riskTier: .secure,
        timeout: 30
    ) { arguments in
        guard let id = arguments["id"] as? String, let action = arguments["action"] as? String else {
            throw MCPToolError("control_secure_device needs 'id' and 'action'")
        }
        let result = try await ToolSupport.audited(tool: SecureControl.toolName, arguments: arguments, characteristic: action) {
            try await SecureControl.perform(action, on: try ToolSupport.resolve(["id": id]))
        }
        log("  -> \(action) on '\(result["device"] as? String ?? "")'")
        return result
    }

    static let getChangeLog = MCPTool(
        name: "get_change_log",
        description: "Every write this server has made or refused, newest first: time, tool, device, characteristic, old and new value, result and error.",
        inputSchema: [
            "type": "object",
            "properties": [
                "limit": ["type": "integer", "description": "How many entries to return (default 50, at most 500)"],
                "before": ["type": "string", "description": "Only entries before this time (ISO 8601), for paging"]
            ],
            "required": [String]()
        ],
        riskTier: .read
    ) { arguments in
        let limit = min(max((arguments["limit"] as? Int) ?? 50, 1), 500)
        var before: Date?
        if let text = arguments["before"] as? String {
            guard let date = ChangeLogEntry.date(from: text) else {
                throw MCPToolError("'before' is not an ISO 8601 time, such as 2026-12-06T09:30:00.000Z")
            }
            before = date
        }
        let entries = ToolSupport.changeLog.recent(limit: limit, before: before).map(\.dictionary)
        return ["entries": entries, "count": entries.count]
    }
}
