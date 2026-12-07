import Foundation
import HomeKit

/// Automations (roadmap item 3). The logic is `AutomationAccess` in Core/Automations;
/// these tools find the automation, translate errors and record changes.
enum AutomationTools {
    static var all: [MCPTool] {
        [listAutomations, getAutomation, setAutomationEnabled, createAutomation, updateAutomation, deleteAutomation]
    }

    private static let automationProperties: [String: Any] = [
        "id": ["type": "string", "description": "The automation id from list_automations. Preferred over name."],
        "name": ["type": "string", "description": "The automation name"],
        "home": ["type": "string", "description": "Home name, when automations in different homes share a name"]
    ]

    private static let triggerSchema: [String: Any] = [
        "type": "object",
        "description": "What starts the automation",
        "properties": [
            "type": ["type": "string", "enum": ["time", "sunrise", "sunset", "characteristic", "presence"],
                     "description": "time (a time of day), sunrise, sunset, characteristic (a device value) or presence (people arriving or leaving)"],
            "event": ["type": "string", "enum": PresenceEventKind.allCases.map(\.rawValue),
                      "description": "For presence: arrives or leaves (each time someone does), first_arrives (the first person home) or last_leaves (the last person out)"],
            "who": ["type": "string", "enum": PresenceWho.allCases.map(\.rawValue),
                    "description": "For presence: anyone (everyone in the home, the default) or me (the user this Mac is signed in as)"],
            "time": ["type": "string", "description": "For time: 24-hour HH:MM in the home's time zone"],
            "offset_minutes": ["type": "integer", "description": "For sunrise and sunset: minutes after (positive) or before (negative), up to 720 either way"],
            "days": ["type": "array", "items": ["type": "string"], "description": "Days it may run on: mon, tue, wed, thu, fri, sat, sun. Omit for every day"],
            "id": ["type": "string", "description": "For characteristic: the device id from list_devices"],
            "name": ["type": "string", "description": "For characteristic: the device name, instead of id"],
            "room": ["type": "string", "description": "For characteristic: room name, to tell apart devices that share a name"],
            "service": ["type": "string", "description": "For characteristic: service id, name or type, when the device has the characteristic on more than one service"],
            "characteristic": ["type": "string", "description": "For characteristic: the characteristic name (such as MotionDetected or LockCurrentState) or UUID. It must report changes"],
            "value": ["description": "For characteristic: the value that starts the automation; enum labels such as 'unsecured' are accepted"]
        ],
        "required": ["type"]
    ]

    private static let conditionText = "\"night\" (sunset to sunrise), \"day\" (sunrise to sunset), or an object with a time window and/or device values that must hold when it starts. Time window: 'after' and/or 'before', each sunrise, sunset or 24-hour HH:MM (a window whose start is later than its end, such as 22:00 to 06:00, runs past midnight), or 'time': night or day. Device values: 'devices', a list of {id or name (with room), service, characteristic, comparison, value}; comparison is equals (the default), not_equals, less_than, less_or_equal, greater_than or greater_or_equal. Everything given must be true."

    private static let conditionSchema: [String: Any] = [
        "description": "When it may run: \(conditionText)"
    ]

    private static let endAfterSchema: [String: Any] = [
        "type": "number",
        "description": "Undo the automation's actions this many seconds after it starts, like the Home app's \"Turn off after\" (180 for 3 minutes)"
    ]

    @MainActor
    private static var homes: [AutomationHomeModel] { HomeKitManager.shared.automationHomes() }

    private static func subject(_ arguments: [String: Any]) -> String? {
        arguments["name"] as? String ?? arguments["id"] as? String
    }

    static let listAutomations = MCPTool(
        name: "list_automations",
        description: "Every automation in each home: id, name, enabled, a one-line description of what starts it, the scenes it runs and when it last fired.",
        riskTier: .read
    ) { _ in
        let listed = await MainActor.run { AutomationAccess.list(homes) }
        let count = listed.reduce(0) { $0 + (($1["automations"] as? [Any])?.count ?? 0) }
        log("  -> Found \(count) automations")
        return ["homes": listed, "count": count]
    }

    static let getAutomation = MCPTool(
        name: "get_automation",
        description: "One automation in full: its trigger events (device values, times, sunrise or sunset, people arriving or leaving), end events, conditions, days, and each scene it runs with that scene's actions. Automations converted to shortcuts in the Home app show no actions.",
        inputSchema: ["type": "object", "properties": automationProperties, "required": [String]()],
        riskTier: .read
    ) { arguments in
        try await ToolSupport.perform { AutomationAccess.describe(try AutomationAccess.find(arguments, in: homes)) }
    }

    static let setAutomationEnabled = MCPTool(
        name: "set_automation_enabled",
        description: "Enable or disable an automation, and report its state before and after.",
        inputSchema: [
            "type": "object",
            "properties": automationProperties.merging([
                "enabled": ["type": "boolean", "description": "true to enable, false to disable"]
            ]) { current, _ in current },
            "required": ["enabled"]
        ],
        riskTier: .configure,
        timeout: 30
    ) { arguments in
        guard let enabled = arguments["enabled"] as? Bool else { throw MCPToolError("Missing 'enabled': give true or false") }
        let result = try await ToolSupport.logged(tool: "set_automation_enabled", subject: subject(arguments),
                                                  detail: enabled ? "enable" : "disable") {
            try await AutomationAccess.setEnabled(enabled, for: try AutomationAccess.find(arguments, in: homes))
        }
        log("  -> Automation '\(result["name"] as? String ?? "")' \(enabled ? "enabled" : "disabled")")
        return result
    }

    static let createAutomation = MCPTool(
        name: "create_automation",
        description: "Create an automation that runs one or more existing scenes at a time of day, at sunrise or sunset (with an offset), when a device value changes to a given value, or when people arrive or leave. Everything is validated before anything is created. With dry_run, returns what would be created. Optional: a 'condition' limiting when it runs (night, day, a time window, device values) and 'end_after_seconds' to undo its actions after a time. Presence automations need location access for the home.",
        inputSchema: [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "The new automation's name"],
                "home": ["type": "string", "description": "Home name; needed only with several homes and no primary one"],
                "trigger": triggerSchema,
                "scenes": ["type": "array", "items": ["type": "string"], "description": "Scenes to run, by id or name (see list_scenes)"],
                "enabled": ["type": "boolean", "description": "Whether it starts enabled. Default true"],
                "condition": conditionSchema,
                "end_after_seconds": endAfterSchema,
                "dry_run": ["type": "boolean", "description": "Validate and return the plan without creating anything"]
            ],
            "required": ["name", "trigger", "scenes"]
        ],
        riskTier: .configure,
        timeout: 60
    ) { arguments in
        if arguments["dry_run"] as? Bool == true {
            return try await ToolSupport.perform { try await AutomationAccess.create(arguments, in: homes, dryRun: true) }
        }
        let result = try await ToolSupport.logged(tool: "create_automation", subject: arguments["name"] as? String) {
            try await AutomationAccess.create(arguments, in: homes, dryRun: false)
        }
        log("  -> Created automation '\(result["name"] as? String ?? "")'")
        return result
    }

    static let updateAutomation = MCPTool(
        name: "update_automation",
        description: "Change an existing automation: rename it, replace what starts it ('trigger'), set or remove the time after which its actions are undone (the Home app's \"Turn off after\"), change the days it runs, set or remove its condition, and add or remove scenes. Fields not given are left alone. Setting a condition replaces every condition the automation had. Changes are made in place; when HomeKit refuses one (it can for automations made in the Home app), or to turn a timer into another kind, give recreate: true: a replacement is built first, switched off, then the original is deleted and the replacement takes its name and enabled state. Recreating copies the automation's own actions into a new scene, gets a new id, and needs 'condition' given again if it had one. With dry_run, returns what would change.",
        inputSchema: [
            "type": "object",
            "properties": automationProperties.merging([
                "new_name": ["type": "string", "description": "A new name for the automation"],
                "trigger": triggerSchema.merging(["description": "What should start the automation from now on, replacing every event that starts it today"]) { _, new in new },
                "recreate": ["type": "boolean", "description": "Build a replacement and delete the original instead of changing it in place"],
                "end_after_seconds": ["type": "number", "description": "Undo the automation's actions this many seconds after it starts (180 for 3 minutes); 0 to remove"],
                "days": ["type": "array", "items": ["type": "string"], "description": "Days it may run on: mon, tue, wed, thu, fri, sat, sun. An empty list means every day"],
                "condition": ["description": "\"none\" to remove every condition, or: \(conditionText)"],
                "add_scenes": ["type": "array", "items": ["type": "string"], "description": "Scenes to also run, by id or name"],
                "remove_scenes": ["type": "array", "items": ["type": "string"], "description": "Scenes to stop running, by id or name"],
                "dry_run": ["type": "boolean", "description": "Validate and return what would change without changing anything"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .configure,
        timeout: 60
    ) { arguments in
        if arguments["dry_run"] as? Bool == true {
            return try await ToolSupport.perform { try await AutomationAccess.update(arguments, in: homes, dryRun: true) }
        }
        let detail = await MainActor.run { (try? AutomationAccess.planChanges(arguments, in: homes))?.joined(separator: "; ") }
        let result = try await ToolSupport.logged(tool: "update_automation", subject: subject(arguments), detail: detail) {
            try await AutomationAccess.update(arguments, in: homes, dryRun: false)
        }
        log("  -> Updated automation '\(result["name"] as? String ?? "")': \(detail ?? "")")
        return result
    }

    static let deleteAutomation = MCPTool(
        name: "delete_automation",
        description: "Delete an automation. The scenes it ran are kept, except one the automation owned itself.",
        inputSchema: ["type": "object", "properties": automationProperties, "required": [String]()],
        riskTier: .configure,
        timeout: 30
    ) { arguments in
        try await ToolSupport.logged(tool: "delete_automation", subject: subject(arguments)) {
            try await AutomationAccess.delete(try AutomationAccess.find(arguments, in: homes))
        }
    }
}
