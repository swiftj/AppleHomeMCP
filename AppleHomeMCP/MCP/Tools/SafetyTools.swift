import Foundation
import HomeKit

/// The record of every write the server has made.
enum SafetyTools {
    static var all: [MCPTool] {
        [getChangeLog]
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
