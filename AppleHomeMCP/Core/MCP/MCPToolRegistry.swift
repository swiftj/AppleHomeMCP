import Foundation

/// Thrown when a tool cannot be added to the registry.
enum MCPToolRegistryError: Error, Equatable, LocalizedError {
    case duplicateName(String)

    var errorDescription: String? {
        switch self {
        case .duplicateName(let name): return "A tool named '\(name)' is already registered"
        }
    }
}

/// The set of tools the server offers, in registration order.
/// Register every tool before the server starts reading requests; the registry is not locked.
final class MCPToolRegistry {
    private(set) var tools: [MCPTool] = []
    private var indexByName: [String: Int] = [:]

    init() {}

    /// Adds a tool. Throws `MCPToolRegistryError.duplicateName` if the name is taken.
    func register(_ tool: MCPTool) throws {
        guard indexByName[tool.name] == nil else {
            throw MCPToolRegistryError.duplicateName(tool.name)
        }
        indexByName[tool.name] = tools.count
        tools.append(tool)
    }

    /// Adds several tools in order, stopping at the first duplicate.
    func register(_ tools: [MCPTool]) throws {
        for tool in tools {
            try register(tool)
        }
    }

    func tool(named name: String) -> MCPTool? {
        indexByName[name].map { tools[$0] }
    }

    /// The `tools` array of a `tools/list` result: name, description and inputSchema per tool.
    func listPayload() -> [[String: Any]] {
        tools.map { tool in
            ["name": tool.name, "description": tool.description, "inputSchema": tool.inputSchema,
             "annotations": tool.riskTier.annotations]
        }
    }
}
