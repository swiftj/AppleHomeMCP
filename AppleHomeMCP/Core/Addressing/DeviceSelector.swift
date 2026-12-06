import Foundation

/// Which device (and optionally which of its services) a tool call is about,
/// parsed from the tool's arguments.
///
///     {"id": "<accessory or service UUID>"}
///     {"name": "Lamp", "room": "Office", "home": "Beach House", "service": "Light"}
struct DeviceSelector: Equatable {
    enum Target: Equatable {
        /// An accessory UUID, or a service UUID.
        case id(String)
        case name(String, room: String?, home: String?)
    }

    var target: Target
    /// A service id or service name, for accessories with more than one service.
    var service: String?

    init(target: Target, service: String? = nil) {
        self.target = target
        self.service = service
    }

    /// Reads `id`, `name`, `room`, `home` and `service`. `id` wins when both it and
    /// `name` are present, and `room`/`home` are then ignored. Missing, null and
    /// blank values count as absent.
    init(arguments: [String: Any]) throws {
        let id = try Self.string("id", in: arguments)
        let name = try Self.string("name", in: arguments)
        let room = try Self.string("room", in: arguments)
        let home = try Self.string("home", in: arguments)
        service = try Self.string("service", in: arguments)

        if let id {
            target = .id(id)
        } else if let name {
            target = .name(name, room: room, home: home)
        } else {
            throw AddressingError.missingDevice
        }
    }

    private static func string(_ field: String, in arguments: [String: Any]) throws -> String? {
        guard let raw = arguments[field], !(raw is NSNull) else { return nil }
        guard let string = raw as? String else { throw AddressingError.notAString(field: field) }
        let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
