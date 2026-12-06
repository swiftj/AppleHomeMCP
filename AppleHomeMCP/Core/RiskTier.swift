import Foundation

/// How much harm a tool call or characteristic write can do. Ordered from least to most.
///
/// - read: listing and state; never changes anything.
/// - control: everyday device control (lights, switches, TVs, climate, blinds).
/// - configure: changes to the home's structure (scenes, automations, names, rooms).
/// - secure: locks, garage doors, doors and alarms. Off until enabled per device.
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
}
