import Foundation

/// One device's state and control, for `get_device_state` and `control_device`. Both
/// are the batch core applied to a single device, so a device behaves the same alone
/// and in a batch.
@MainActor
enum DeviceControl {
    /// Reads every readable characteristic of the services the selector is about (the
    /// named service, or every user-facing one) and returns them by name:
    /// `"lockCurrentState": "secured"`, `"brightness": 40`.
    static func state(_ selector: DeviceSelector, homes: [HomeModel],
                      timeout: TimeInterval = BatchState.defaultTimeout) async throws -> [String: Any] {
        let (device, _) = try BatchResolver(homes: homes).explicit(selector)   // throws when it does not resolve
        let read = try await BatchState.read(.devices([selector]), homes: homes, timeout: timeout)
        guard var entry = (read["devices"] as? [[String: Any]])?.first else {
            let failure = (read["failed"] as? [[String: Any]])?.first ?? [:]
            throw DeviceError.failed(message: failure["error"] as? String ?? "Device not found", fields: [:], attempted: false)
        }

        var merged: [String: Any] = [:]
        var services = entry["services"] as? [[String: Any]] ?? []
        // The primary service first, so its values win where two services share a name.
        let primary = Set(device.accessory.services.filter(\.isPrimary).map(\.id))
        // Vendor-private services are noise unless they were asked for or are all there is.
        if selector.service == nil, device.service == nil {
            let known = services.filter { $0["type"] as? String != HAPCatalogue.unknownDeviceType }
            if !known.isEmpty { services = known }
        }
        services.sort { primary.contains($0["id"] as? String ?? "") && !primary.contains($1["id"] as? String ?? "") }
        services = services.map { service in
            var service = service
            var state: [String: Any] = [:]
            var cached: [String] = []
            for row in service["characteristics"] as? [[String: Any]] ?? [] {
                guard let name = row["characteristic"] as? String, row["error"] == nil else { continue }
                let key = key(for: name)
                state[key] = row["label"] ?? row["value"] ?? NSNull()
                if row["cached"] as? Bool == true { cached.append(key) }
            }
            service["state"] = state
            service["actions"] = device.accessory.services.first { $0.id == service["id"] as? String }
                .map(BatchActionTable.available(on:)) ?? []
            if !cached.isEmpty { service["cachedValues"] = cached.sorted() }
            service.removeValue(forKey: "characteristics")
            for (key, value) in state where merged[key] == nil && key != "name" && key != "configuredName" {
                merged[key] = value
            }
            return service
        }

        entry["type"] = DeviceListing.type(of: device.accessory)
        entry["state"] = merged
        entry["services"] = services
        if let battery = DeviceListing.battery(of: device.accessory) { entry["battery"] = battery }
        return entry
    }

    /// `LockCurrentState` → `lockCurrentState`.
    static func key(for characteristic: String) -> String {
        guard let first = characteristic.first, !characteristic.contains("-") else { return characteristic }
        return first.lowercased() + characteristic.dropFirst()
    }

    /// Carries out one action on one device and returns its entry: identity, `action`
    /// and a `writes` list with previous, requested and read-back values.
    static func perform(_ action: BatchAction, on selector: DeviceSelector, homes: [HomeModel],
                        timeout: TimeInterval = BatchExecutor.defaultTimeout) async throws -> [String: Any] {
        let result = try await BatchExecutor.control(.devices([selector]), action: action, homes: homes, timeout: timeout)
        guard var entry = (result["devices"] as? [[String: Any]])?.first else {
            throw DeviceError.failed(message: "Device not found", fields: [:], attempted: false)
        }
        guard entry["status"] as? String == BatchDeviceResult.Status.succeeded.rawValue else {
            let message = entry["error"] as? String ?? entry["message"] as? String ?? "Control failed"
            // Only a device that reached the executor carries `action`; `unreachable` never left this Mac.
            let attempted = entry["status"] as? String == BatchDeviceResult.Status.failed.rawValue && entry["action"] != nil
            for key in ["error", "message", "status"] { entry.removeValue(forKey: key) }
            throw DeviceError.failed(message: message, fields: entry, attempted: attempted)
        }
        entry["success"] = true
        return entry
    }
}
