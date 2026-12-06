import Foundation
import HomeKit

/// Scenes (roadmap item 1). The logic is `SceneAccess` in Core/Scenes; these tools find
/// the scene, translate errors and record changes.
enum SceneTools {
    static var all: [MCPTool] {
        [listScenes, getScene, runScene, createScene, updateScene, deleteScene]
    }

    private static let sceneProperties: [String: Any] = [
        "id": ["type": "string", "description": "The scene id from list_scenes. Preferred over name."],
        "name": ["type": "string", "description": "The scene name"],
        "home": ["type": "string", "description": "Home name, when scenes in different homes share a name"]
    ]

    private static let actionItem: [String: Any] = [
        "type": "object",
        "description": "One device and the value the scene should set",
        "properties": [
            "id": ["type": "string", "description": "The device id from list_devices"],
            "name": ["type": "string", "description": "The device name, instead of id"],
            "room": ["type": "string", "description": "Room name, to tell apart devices that share a name"],
            "service": ["type": "string", "description": "Service id, name or type, when the device has the characteristic on more than one service"],
            "characteristic": ["type": "string", "description": "Characteristic name (such as PowerState or Brightness) or UUID"],
            "value": ["description": "The target value"]
        ],
        "required": ["characteristic", "value"]
    ]

    @MainActor
    private static var homes: [SceneHomeModel] { HomeKitManager.shared.sceneHomes() }

    @MainActor
    private static func find(_ arguments: [String: Any]) throws -> ResolvedScene {
        try SceneAccess.find(SceneSelector(arguments: arguments), in: homes)
    }

    private static func subject(_ arguments: [String: Any]) -> String? {
        arguments["name"] as? String ?? arguments["id"] as? String
    }

    private static func objects(_ key: String, in arguments: [String: Any]) throws -> [[String: Any]] {
        guard let raw = arguments[key], !(raw is NSNull) else { return [] }
        guard let list = raw as? [[String: Any]] else { throw MCPToolError("'\(key)' must be a list of objects") }
        return list
    }

    static let listScenes = MCPTool(
        name: "list_scenes",
        description: "Every scene in each home: id, name, built-in or user, action count and when it last ran.",
        riskTier: .read
    ) { _ in
        let listed = await MainActor.run { SceneAccess.list(homes) }
        let count = listed.reduce(0) { $0 + (($1["scenes"] as? [Any])?.count ?? 0) }
        log("  -> Found \(count) scenes")
        return ["homes": listed, "count": count]
    }

    static let getScene = MCPTool(
        name: "get_scene",
        description: "What a scene does and whether it would work now: each action's device, room, characteristic and target value, with the current value read from the device and flags for unreachable devices, values already at target and mismatches. Actions that are not characteristic writes are listed as opaque.",
        inputSchema: ["type": "object", "properties": sceneProperties, "required": [String]()],
        riskTier: .read,
        timeout: 30
    ) { arguments in
        try await ToolSupport.perform { await SceneAccess.describe(try find(arguments)) }
    }

    static let runScene = MCPTool(
        name: "run_scene",
        description: "Run a scene, then read each target back and report which actions took effect.",
        inputSchema: ["type": "object", "properties": sceneProperties, "required": [String]()],
        riskTier: .control,
        timeout: 45
    ) { arguments in
        let result = try await ToolSupport.logged(tool: "run_scene", subject: subject(arguments)) {
            try await SceneAccess.run(try find(arguments))
        }
        log("  -> Ran scene '\(result["scene"] as? String ?? subject(arguments) ?? "")'")
        return result
    }

    static let createScene = MCPTool(
        name: "create_scene",
        description: "Create a scene from a list of device, characteristic and value entries. Values are validated like write_characteristic before anything is created. With dry_run, returns what would be created.",
        inputSchema: [
            "type": "object",
            "properties": [
                "name": ["type": "string", "description": "The new scene's name"],
                "home": ["type": "string", "description": "Home name; needed only with several homes and no primary one"],
                "actions": ["type": "array", "items": actionItem, "description": "What the scene sets"],
                "dry_run": ["type": "boolean", "description": "Validate and return the plan without creating anything"]
            ],
            "required": ["name"]
        ],
        riskTier: .configure,
        timeout: 60
    ) { arguments in
        guard let name = arguments["name"] as? String else { throw MCPToolError("Missing 'name'") }
        let actions = try objects("actions", in: arguments)
        let home = arguments["home"] as? String
        if arguments["dry_run"] as? Bool == true {
            return try await ToolSupport.perform {
                ["dryRun": true, "plan": try SceneAccess.planCreate(name: name, actions: actions, home: home, in: homes).preview]
            }
        }
        return try await ToolSupport.logged(tool: "create_scene", subject: name) {
            try await SceneAccess.create(try SceneAccess.planCreate(name: name, actions: actions, home: home, in: homes))
        }
    }

    static let updateScene = MCPTool(
        name: "update_scene",
        description: "Change a scene: rename it, add or retarget actions ('set'), or remove actions ('remove', by actionId from get_scene or by device and characteristic). Actions not mentioned are left alone. With dry_run, returns what would change.",
        inputSchema: [
            "type": "object",
            "properties": sceneProperties.merging([
                "rename": ["type": "string", "description": "A new name for the scene"],
                "set": ["type": "array", "items": actionItem, "description": "Actions to add, or new target values for ones the scene has"],
                "remove": ["type": "array", "items": ["type": "object"], "description": "Actions to remove: {actionId}, or the device fields plus characteristic"],
                "dry_run": ["type": "boolean", "description": "Validate and return the plan without changing anything"]
            ]) { current, _ in current },
            "required": [String]()
        ],
        riskTier: .configure,
        timeout: 60
    ) { arguments in
        let rename = arguments["rename"] as? String
        let set = try objects("set", in: arguments)
        let remove = try objects("remove", in: arguments)
        if arguments["dry_run"] as? Bool == true {
            return try await ToolSupport.perform {
                ["dryRun": true, "plan": try SceneAccess.planUpdate(try find(arguments), rename: rename, set: set, remove: remove).preview]
            }
        }
        return try await ToolSupport.logged(tool: "update_scene", subject: subject(arguments)) {
            try await SceneAccess.update(try SceneAccess.planUpdate(try find(arguments), rename: rename, set: set, remove: remove))
        }
    }

    static let deleteScene = MCPTool(
        name: "delete_scene",
        description: "Delete a user scene. Built-in scenes cannot be deleted.",
        inputSchema: ["type": "object", "properties": sceneProperties, "required": [String]()],
        riskTier: .configure,
        timeout: 30
    ) { arguments in
        try await ToolSupport.logged(tool: "delete_scene", subject: subject(arguments)) {
            try await SceneAccess.delete(try find(arguments))
        }
    }
}
