import Foundation

/// How much harm a tool call or characteristic write can do. Ordered from least to most.
///
/// - read: listing and state; never changes anything.
/// - control: everyday device control (lights, switches, TVs, climate, blinds).
/// - configure: changes to the home's structure (scenes, automations, names, rooms).
/// - secure: writes to locks, garage doors, doors and alarms. A label for clients and
///   callers (see `get_accessory`'s writeTier); the server does not restrict them.
enum RiskTier: String, Codable, CaseIterable, Comparable {
    case read
    case control
    case configure
    case secure

    private var rank: Int {
        switch self {
        case .read: return 0
        case .control: return 1
        case .configure: return 2
        case .secure: return 3
        }
    }

    static func < (lhs: RiskTier, rhs: RiskTier) -> Bool {
        lhs.rank < rhs.rank
    }

    /// MCP tool annotations for a tool of this tier, which clients use to sort tools
    /// into those that only read and those that need approval.
    var annotations: [String: Any] {
        switch self {
        case .read: return ["readOnlyHint": true, "openWorldHint": false]
        case .control: return ["readOnlyHint": false, "destructiveHint": false, "openWorldHint": false]
        case .configure, .secure: return ["readOnlyHint": false, "destructiveHint": true, "openWorldHint": false]
        }
    }
}
