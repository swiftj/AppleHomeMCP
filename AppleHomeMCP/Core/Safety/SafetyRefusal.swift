import Foundation

/// Why the server itself refused a write. Like `CharacteristicError`, it gives a message
/// and JSON-serialisable fields for the tool result.
///
/// Who may call which tool is the MCP client's business (its per-tool permissions);
/// the server only keeps its own limits.
struct SafetyRefusal: Error, LocalizedError {
    enum Reason: String, Equatable {
        case rateLimited
    }

    let reason: Reason
    let message: String
    /// Always holds `reason`; the rest depends on the reason.
    let fields: [String: Any]

    var errorDescription: String? { message }

    /// The refusal in the form tool handlers throw.
    var toolError: MCPToolError { MCPToolError(message, extra: fields) }
}

enum SafetyDecision {
    case allow
    case refuse(SafetyRefusal)

    var isAllowed: Bool {
        if case .allow = self { return true }
        return false
    }

    var refusal: SafetyRefusal? {
        if case .refuse(let refusal) = self { return refusal }
        return nil
    }

    /// Throws the refusal as an `MCPToolError`, so a handler can write `try decision.orThrow()`.
    func orThrow() throws {
        if let refusal { throw refusal.toolError }
    }

    static func refuse(_ reason: SafetyRefusal.Reason, _ message: String, _ fields: [String: Any]) -> SafetyDecision {
        var all = fields
        all["reason"] = reason.rawValue
        return .refuse(SafetyRefusal(reason: reason, message: message, fields: all))
    }
}
