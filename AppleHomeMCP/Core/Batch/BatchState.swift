import Foundation

/// The core of `get_devices_state`: the state of every device in a selection, read in
/// parallel. Reading is harmless, so Secure devices are included here.
@MainActor
enum BatchState {
    /// Seconds one device may take before its cached values are returned instead.
    nonisolated static let defaultTimeout: TimeInterval = 10

    /// Returns `devices` (one entry per accessory, each with the selected services and
    /// their readable characteristics), `failed` (selectors that did not resolve) and a
    /// `summary`. An unreachable or slow device still gets an entry, with cached values.
    ///
    /// For `.pairs` the devices are read and the actions ignored.
    static func read(_ selection: BatchSelection, homes: [HomeModel],
                     timeout: TimeInterval = defaultTimeout,
                     zoneRooms: BatchResolver.ZoneLookup? = nil) async throws -> [String: Any] {
        let resolver = BatchResolver(homes: homes, zoneRooms: zoneRooms)
        var groups: [Group] = []
        var failed: [[String: Any]] = []

        func addTarget(_ target: BatchTarget) {
            if let index = groups.firstIndex(where: { $0.accessory.id == target.accessory.id }) {
                if !groups[index].services.contains(where: { $0.id == target.service.id }) {
                    groups[index].services.append(target.service)
                }
            } else {
                groups.append(Group(home: target.home, accessory: target.accessory, services: [target.service]))
            }
        }

        func addSelector(_ selector: DeviceSelector) {
            do {
                let (device, services) = try resolver.explicit(selector)
                for service in services {
                    addTarget(BatchTarget(home: device.home, accessory: device.accessory, service: service))
                }
            } catch {
                let (message, fields) = BatchError.describe(error)
                var entry = fields.merging(BatchPlanner.identity(of: selector)) { _, identity in identity }
                entry["error"] = message
                failed.append(entry)
            }
        }

        switch selection {
        case .devices(let selectors):
            selectors.forEach(addSelector)
        case .filter(let filter):
            try resolver.targets(matching: filter).forEach(addTarget)
        case .pairs(let pairs):
            pairs.map(\.device).forEach(addSelector)
        }

        let wanted = groups
        let devices: [[String: Any]] = await withTaskGroup(of: (Int, [String: Any]).self) { group in
            for (index, item) in wanted.enumerated() {
                group.addTask { @MainActor in
                    (index, await state(of: item, timeout: timeout))
                }
            }
            var results = [[String: Any]](repeating: [:], count: wanted.count)
            for await (index, result) in group { results[index] = result }
            return results
        }

        let unreachable = devices.filter { $0["reachable"] as? Bool == false }.count
        let timedOut = devices.filter { $0["timedOut"] as? Bool == true }.count
        return [
            "devices": devices,
            "failed": failed,
            "summary": [
                "devices": devices.count,
                "reachable": devices.count - unreachable,
                "unreachable": unreachable,
                "timedOut": timedOut,
                "failed": failed.count
            ]
        ]
    }

    private struct Group {
        let home: HomeModel
        let accessory: AccessoryModel
        var services: [ServiceModel]
    }

    private static func state(of group: Group, timeout: TimeInterval) async -> [String: Any] {
        let accessory = group.accessory
        var entry: [String: Any] = [
            "id": accessory.id,
            "name": accessory.name,
            "home": group.home.name,
            "reachable": accessory.isReachable
        ]
        if let room = accessory.room { entry["room"] = room.name }

        guard accessory.isReachable else {
            entry["services"] = cached(group)
            entry["values"] = "cached"
            return entry
        }

        do {
            let done = try await MCPTimeout.run(seconds: timeout) {
                ["services": await fresh(group)]
            }
            entry["services"] = done["services"]
            entry["values"] = "fresh"
        } catch {
            entry["services"] = cached(group)
            entry["values"] = "cached"
            entry["timedOut"] = true
            entry["readError"] = "Timed out after \(MCPTimeout.describe(timeout)) seconds"
        }
        return entry
    }

    /// Fresh reads of every readable characteristic of the selected services.
    private static func fresh(_ group: Group) async -> [[String: Any]] {
        var services: [[String: Any]] = []
        for service in group.services {
            let device = ResolvedDevice(home: group.home, accessory: group.accessory, service: service)
            var queries: [String] = []
            for characteristic in service.characteristics where isShown(characteristic) {
                let query = HAPUUID.normalize(characteristic.typeUUID)
                if !queries.contains(query) { queries.append(query) }
            }
            let values = await CharacteristicAccess.read(queries, on: device).map { row -> [String: Any] in
                row.filter { $0.key != "service" && $0.key != "serviceId" }
            }
            services.append(describe(service, characteristics: values))
        }
        return services
    }

    /// The same shape from what HomeKit last saw, for a device that cannot be asked.
    private static func cached(_ group: Group) -> [[String: Any]] {
        let device = ResolvedDevice(home: group.home, accessory: group.accessory, service: nil)
        let described = CharacteristicAccess.describe(device)["services"] as? [[String: Any]] ?? []
        return group.services.compactMap { service -> [String: Any]? in
            guard let match = described.first(where: { $0["id"] as? String == service.id }) else { return nil }
            let characteristics = (match["characteristics"] as? [[String: Any]] ?? []).compactMap { item -> [String: Any]? in
                guard item["readable"] as? Bool == true,
                      !["tlv", "tlv8", "data"].contains((item["format"] as? String ?? "").lowercased()) else { return nil }
                var row: [String: Any] = ["characteristic": item["name"] ?? NSNull(), "value": item["value"] ?? NSNull(), "cached": true]
                if let label = item["label"] { row["label"] = label }
                if let unit = item["unit"] { row["unit"] = unit }
                return row
            }
            return describe(service, characteristics: characteristics)
        }
    }

    private static func describe(_ service: ServiceModel, characteristics: [[String: Any]]) -> [String: Any] {
        [
            "id": service.id,
            "name": service.name,
            "type": HAPCatalogue.deviceType(forServiceUUID: service.typeUUID),
            "service": HAPCatalogue.serviceName(for: service.typeUUID),
            "characteristics": characteristics
        ]
    }

    /// Readable, and of a kind that means something as JSON (no TLV or binary blobs).
    private static func isShown(_ characteristic: CharacteristicModel) -> Bool {
        guard characteristic.properties.readable else { return false }
        let kind = CharacteristicValue.kind(metadataFormat: characteristic.metadata?.format,
                                            catalogue: HAPCatalogue.characteristic(uuid: characteristic.typeUUID))
        if case .unsupported = kind { return false }
        return true
    }
}
