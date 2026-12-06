import Foundation

// MARK: - MCP Server

/// Reads JSON-RPC messages from stdin, one per line, and writes replies to stdout.
/// Protocol handling lives in `MCPDispatcher`; the tools are registered in `MCP/Tools`.
class MCPServer {
    private let dispatcher: MCPDispatcher
    private let outputLock = NSLock()

    init() {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
        dispatcher = MCPDispatcher(serverName: "AppleHomeMCP", serverVersion: version, registry: Self.makeRegistry())
    }

    /// Every tool the server offers, in the order `tools/list` returns them.
    static func makeRegistry() -> MCPToolRegistry {
        let registry = MCPToolRegistry()
        do {
            try registry.register(DeviceTools.all)
            try registry.register(CharacteristicTools.all)
            try registry.register(SceneTools.all)
            try registry.register(TVTools.all)
            try registry.register(BatchTools.all)
            try registry.register(ClimateTools.all)
            try registry.register(SafetyTools.all)
            try registry.register(CameraTools.all)
            try registry.register(EventTools.all)
        } catch {
            fatalError("Tool registration failed: \(error)")
        }
        return registry
    }

    /// The tool list as a Markdown table, for the README (see scripts/update-tool-docs.py).
    static func toolsMarkdown() -> String {
        var lines = ["| Tool | Risk tier | Description |", "| --- | --- | --- |"]
        for tool in makeRegistry().tools {
            let description = tool.description.replacingOccurrences(of: "|", with: "\\|")
            lines.append("| `\(tool.name)` | \(tool.riskTier.rawValue.capitalized) | \(description) |")
        }
        return lines.joined(separator: "\n")
    }

    /// Blocks the calling thread until stdin closes. Each message is handled in its
    /// own task, so a slow tool call does not hold up the ones behind it.
    func run() {
        log("MCP Server listening on stdin...")

        while let line = readLine() {
            guard let data = line.data(using: .utf8), !data.isEmpty else { continue }

            let message: [String: Any]
            do {
                guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
                message = object
            } catch {
                log("JSON parse error: \(error.localizedDescription)")
                continue
            }

            logRequest(message)
            Task {
                if let reply = await self.dispatcher.handle(message) {
                    self.send(reply)
                }
            }
        }
    }

    private func logRequest(_ message: [String: Any]) {
        guard let method = message["method"] as? String else { return }
        if method == "tools/call",
           let name = (message["params"] as? [String: Any])?["name"] as? String {
            log("MCP: Tool call -> \(name)")
        } else {
            log("MCP: \(method)")
        }
    }

    private func send(_ response: [String: Any]) {
        guard let data = try? JSONSerialization.data(withJSONObject: response),
              let string = String(data: data, encoding: .utf8) else { return }
        outputLock.lock()
        defer { outputLock.unlock() }
        print(string)
        fflush(stdout)
    }
}

/// Runs a callback-style HomeKit call on the main queue and awaits its result.
func onMainQueue<T>(_ body: @escaping (@escaping (T) -> Void) -> Void) async -> T {
    await withCheckedContinuation { continuation in
        DispatchQueue.main.async {
            body { continuation.resume(returning: $0) }
        }
    }
}
