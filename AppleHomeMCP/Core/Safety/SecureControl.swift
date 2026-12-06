import Foundation

/// The only path that operates locks, garage doors, doors and security systems.
///
/// It exists so these actions sit behind their own tool (`control_secure_device`): an MCP
/// client grants permission per tool, so the user can let light switches through while
/// approving every unlock. Every other write path refuses Secure-tier characteristics.
@MainActor
enum SecureControl {
    struct Action {
        let name: String
        let service: String
        let characteristic: String
        let value: Int
    }

    /// Every action, in the order they are documented. `open`/`close` appear once per service type.
    nonisolated static let actions: [Action] = [
        Action(name: "lock", service: "LockMechanism", characteristic: "LockTargetState", value: 1),
        Action(name: "unlock", service: "LockMechanism", characteristic: "LockTargetState", value: 0),
        Action(name: "open", service: "GarageDoorOpener", characteristic: "TargetDoorState", value: 0),
        Action(name: "close", service: "GarageDoorOpener", characteristic: "TargetDoorState", value: 1),
        Action(name: "open", service: "Door", characteristic: "TargetPosition", value: 100),
        Action(name: "close", service: "Door", characteristic: "TargetPosition", value: 0),
        Action(name: "arm_home", service: "SecuritySystem", characteristic: "SecuritySystemTargetState", value: 0),
        Action(name: "arm_away", service: "SecuritySystem", characteristic: "SecuritySystemTargetState", value: 1),
        Action(name: "arm_night", service: "SecuritySystem", characteristic: "SecuritySystemTargetState", value: 2),
        Action(name: "disarm", service: "SecuritySystem", characteristic: "SecuritySystemTargetState", value: 3)
    ]

    nonisolated static var actionNames: [String] {
        var seen = Set<String>()
        return actions.map(\.name).filter { seen.insert($0).inserted }
    }

    /// The name of the tool, for refusals elsewhere that point to it.
    nonisolated static let toolName = "control_secure_device"

    /// The actions this device supports, given its services.
    static func available(on device: ResolvedDevice) -> [String] {
        var seen = Set<String>()
        return actions.filter { match($0, on: device) != nil }.map(\.name).filter { seen.insert($0).inserted }
    }

    /// Whether a service is a lock, garage door, door or security system.
    static func isSecure(_ service: ServiceModel) -> Bool {
        HAPCatalogue.secureServiceUUIDs.contains(HAPUUID.normalize(service.typeUUID))
    }

    /// Performs one action and returns the write result (previous, requested, read-back).
    static func perform(_ name: String, on device: ResolvedDevice) async throws -> [String: Any] {
        let wanted = name.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard actions.contains(where: { $0.name == wanted }) else {
            throw SecureControlError.unknownAction(name, valid: actionNames)
        }
        guard let (action, service) = actions.lazy.filter({ $0.name == wanted }).compactMap({ action in
            match(action, on: device).map { (action, $0) }
        }).first else {
            throw SecureControlError.unsupported(action: wanted, device: device.accessory.name, available: available(on: device))
        }
        var result = try await CharacteristicAccess.write(action.characteristic, value: action.value, on: device,
                                                          service: service.id, allowSecure: true)
        result["action"] = action.name
        return result
    }

    private static func match(_ action: Action, on device: ResolvedDevice) -> ServiceModel? {
        guard let uuid = HAPCatalogue.service(named: action.service)?.uuid,
              let characteristic = HAPCatalogue.characteristic(named: action.characteristic)?.uuid else { return nil }
        let services = device.service.map { [$0] } ?? device.accessory.services
        return services.first { service in
            HAPUUID.normalize(service.typeUUID) == HAPUUID.normalize(uuid)
                && service.characteristics.contains { HAPUUID.normalize($0.typeUUID) == HAPUUID.normalize(characteristic) }
        }
    }
}

enum SecureControlError: Error, LocalizedError {
    case unknownAction(String, valid: [String])
    case unsupported(action: String, device: String, available: [String])

    var message: String {
        switch self {
        case .unknownAction(let action, let valid):
            return "Unknown action '\(action)'. Valid actions: \(valid.joined(separator: ", "))"
        case .unsupported(let action, let device, let available):
            return available.isEmpty
                ? "'\(device)' is not a lock, garage door, door or security system"
                : "'\(device)' does not support '\(action)'. It supports: \(available.joined(separator: ", "))"
        }
    }

    var fields: [String: Any] {
        switch self {
        case .unknownAction(_, let valid): return ["validActions": valid]
        case .unsupported(_, _, let available): return ["availableActions": available]
        }
    }

    var errorDescription: String? { message }
}
