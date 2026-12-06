import Foundation

/// A characteristic located on an accessory, with the service that carries it
/// and what the catalogue knows about it.
struct LocatedCharacteristic {
    let service: ServiceModel
    let characteristic: CharacteristicModel
    let entry: HAPCharacteristicEntry?

    var name: String { entry?.name ?? HAPUUID.normalize(characteristic.typeUUID) }
    var serviceName: String { HAPCatalogue.serviceName(for: service.typeUUID) }
    var kind: CharacteristicValue.Kind? {
        CharacteristicValue.kind(metadataFormat: characteristic.metadata?.format, catalogue: entry)
    }
    /// The tier a write to this characteristic on this service needs.
    var writeTier: RiskTier {
        HAPCatalogue.writeTier(serviceUUID: service.typeUUID, characteristicUUID: characteristic.typeUUID)
    }
}

/// Describes, reads and writes characteristics through the model protocols.
/// Everything the generic tools do that can be tested without HomeKit lives here.
@MainActor
enum CharacteristicAccess {
    /// Seconds one read may take before its cached value is returned instead.
    static let readTimeout: TimeInterval = 8
    /// Seconds to wait before re-reading when the first read-back still shows the old value.
    static var readBackDelay: TimeInterval = 1

    // MARK: - Describing

    /// One accessory in full, after reading every readable characteristic from the device
    /// in parallel. A characteristic whose read failed or timed out keeps its cached value
    /// and is marked `"cached": true`; an unreachable accessory is described from the cache.
    static func describeFresh(_ device: ResolvedDevice) async -> [String: Any] {
        guard device.accessory.isReachable else { return describe(device) }
        let readable = device.accessory.services.flatMap(\.characteristics).filter(\.properties.readable)
        let values = await withTaskGroup(of: (String, Any?)?.self) { group -> [String: Any?] in
            for characteristic in readable {
                group.addTask { @MainActor in
                    guard let value = try? await fresh(characteristic) else { return nil }
                    return (characteristic.id, value)
                }
            }
            var values: [String: Any?] = [:]
            for await case let (id, value)? in group { values[id] = value }
            return values
        }
        return describe(device, fresh: values)
    }

    /// One accessory in full: every service and characteristic with its value and metadata.
    /// Values are the cached ones unless `fresh` supplies values read just now, by characteristic id.
    static func describe(_ device: ResolvedDevice, fresh: [String: Any?]? = nil) -> [String: Any] {
        let accessory = device.accessory
        var result: [String: Any] = [
            "id": accessory.id,
            "name": accessory.name,
            "home": device.home.name,
            "room": device.room?.name ?? NSNull(),
            "reachable": accessory.isReachable,
            "bridged": accessory.isBridged,
            "manufacturer": accessory.manufacturer ?? NSNull(),
            "model": accessory.model ?? NSNull(),
            "firmware": accessory.firmwareVersion ?? NSNull(),
            "values": fresh == nil ? "cached" : "fresh"
        ]
        result["services"] = accessory.services.map { service -> [String: Any] in
            [
                "id": service.id,
                "name": service.name,
                "type": HAPCatalogue.serviceName(for: service.typeUUID),
                "uuid": HAPUUID.short(service.typeUUID) ?? service.typeUUID,
                "deviceType": HAPCatalogue.deviceType(forServiceUUID: service.typeUUID),
                "primary": service.isPrimary,
                "characteristics": service.characteristics.map { describe(locate($0, in: service), fresh: fresh) }
            ]
        }
        return result
    }

    private static func describe(_ located: LocatedCharacteristic, fresh: [String: Any?]?) -> [String: Any] {
        let characteristic = located.characteristic
        let kind = located.kind
        let freshValue = fresh?[characteristic.id]
        let value = freshValue ?? characteristic.value
        var result: [String: Any] = [
            "name": located.name,
            "uuid": HAPUUID.short(characteristic.typeUUID) ?? characteristic.typeUUID,
            "value": CharacteristicValue.json(value, kind: kind),
            "readable": characteristic.properties.readable,
            "writable": characteristic.properties.writable,
            "notifying": characteristic.properties.notifying
        ]
        if fresh != nil, freshValue == nil, characteristic.properties.readable { result["cached"] = true }
        if let label = label(for: value, entry: located.entry) { result["label"] = label }
        if let format = characteristic.metadata?.format ?? located.entry?.format.rawValue { result["format"] = format }
        if let unit = characteristic.metadata?.units ?? located.entry?.unit?.rawValue { result["unit"] = unit }
        if let minimum = characteristic.metadata?.minimum { result["minimum"] = minimum }
        if let maximum = characteristic.metadata?.maximum { result["maximum"] = maximum }
        if let step = characteristic.metadata?.step { result["step"] = step }
        if let valid = characteristic.metadata?.validValues, !valid.isEmpty {
            result["validValues"] = CharacteristicValue.labelled(valid, catalogue: located.entry)
        } else if let entry = located.entry, entry.isEnum {
            result["validValues"] = CharacteristicValue.labelled(entry.enumLabels.keys.sorted(), catalogue: entry)
        }
        if characteristic.properties.writable { result["writeTier"] = located.writeTier.rawValue }
        return result
    }

    // MARK: - Locating

    /// Finds a characteristic by catalogue name ("Brightness") or UUID (short or full,
    /// which is how vendor-specific ones are addressed).
    ///
    /// - Parameter service: A service id, service name or service type name ("Lightbulb")
    ///   to look in. When nil and `device` was addressed by a service id, that service is used.
    static func locate(_ query: String, on device: ResolvedDevice, service: String? = nil) throws -> LocatedCharacteristic {
        let wantedUUID = (HAPCatalogue.characteristic(named: query)?.uuid ?? HAPUUID.normalize(query)).uppercased()

        var services = device.accessory.services
        if let service {
            let wanted = service.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            services = services.filter {
                $0.id.lowercased() == wanted || $0.name.lowercased() == wanted
                    || HAPCatalogue.serviceName(for: $0.typeUUID).lowercased() == wanted
            }
        } else if let addressed = device.service {
            services = services.filter { $0.id == addressed.id }
        }

        var matches: [LocatedCharacteristic] = []
        for candidate in services {
            for characteristic in candidate.characteristics
            where HAPUUID.normalize(characteristic.typeUUID).uppercased() == wantedUUID {
                matches.append(locate(characteristic, in: candidate))
            }
        }

        switch matches.count {
        case 0:
            let available = Set(services.flatMap { s in s.characteristics.map { HAPCatalogue.characteristicName(for: $0.typeUUID) } })
            throw CharacteristicError.notFound(query: query, available: available.sorted())
        case 1:
            return matches[0]
        default:
            throw CharacteristicError.ambiguous(
                name: matches[0].name,
                services: matches.map { ServiceCandidate(id: $0.service.id, name: $0.service.name, typeUUID: $0.service.typeUUID) })
        }
    }

    private static func locate(_ characteristic: CharacteristicModel, in service: ServiceModel) -> LocatedCharacteristic {
        LocatedCharacteristic(service: service, characteristic: characteristic,
                              entry: HAPCatalogue.characteristic(uuid: characteristic.typeUUID))
    }

    // MARK: - Reading

    /// Fresh reads of several characteristics in parallel. A characteristic that cannot
    /// be found or read gets an `error` entry; the others still return. On an unreachable
    /// accessory, or when a read fails or times out, the cached value is returned and
    /// labelled `"cached": true`.
    static func read(_ queries: [String], on device: ResolvedDevice, service: String? = nil) async -> [[String: Any]] {
        await withTaskGroup(of: (Int, [String: Any]).self) { group in
            for (index, query) in queries.enumerated() {
                group.addTask { @MainActor in
                    (index, await readOne(query, on: device, service: service))
                }
            }
            var results = [[String: Any]](repeating: [:], count: queries.count)
            for await (index, result) in group { results[index] = result }
            return results
        }
    }

    private static func readOne(_ query: String, on device: ResolvedDevice, service: String?) async -> [String: Any] {
        let located: LocatedCharacteristic
        do {
            located = try locate(query, on: device, service: service)
            guard located.characteristic.properties.readable else {
                throw CharacteristicError.notReadable(name: located.name)
            }
        } catch let error as CharacteristicError {
            return ["characteristic": query, "error": error.message].merging(error.fields) { current, _ in current }
        } catch {
            return ["characteristic": query, "error": error.localizedDescription]
        }

        var result: [String: Any] = [
            "characteristic": located.name,
            "service": located.service.name,
            "serviceId": located.service.id
        ]
        var value = located.characteristic.value
        var cached = true
        if device.accessory.isReachable {
            do {
                value = try await fresh(located.characteristic)
                cached = false
            } catch is MCPTimeout.TimedOut {
                result["readError"] = "Timed out after \(MCPTimeout.describe(readTimeout)) seconds"
            } catch {
                result["readError"] = error.localizedDescription
            }
        } else {
            result["readError"] = "Device not reachable"
        }
        result["value"] = CharacteristicValue.json(value, kind: located.kind)
        result["cached"] = cached
        if let label = label(for: value, entry: located.entry) { result["label"] = label }
        if let unit = located.characteristic.metadata?.units ?? located.entry?.unit?.rawValue { result["unit"] = unit }
        return result
    }

    private static func fresh(_ characteristic: CharacteristicModel) async throws -> Any? {
        let boxed = try await MCPTimeout.run(seconds: readTimeout) {
            ["value": try await characteristic.read() ?? NSNull()]
        }
        let value = boxed["value"]
        return value is NSNull ? nil : value
    }

    // MARK: - Writing

    /// Validates and writes one characteristic, then reads it back.
    ///
    /// Refuses before touching the device when the characteristic is not writable, the
    /// accessory is unreachable, the value fails validation, or the write is Secure tier
    /// (lock, garage door, door, alarm). Only `SecureControl` passes `allowSecure`, so those
    /// writes stay behind their own tool.
    static func write(_ query: String, value input: Any?, on device: ResolvedDevice, service: String? = nil,
                      allowSecure: Bool = false) async throws -> [String: Any] {
        let located = try locate(query, on: device, service: service)
        let characteristic = located.characteristic
        let name = located.name

        guard characteristic.properties.writable else { throw CharacteristicError.notWritable(name: name) }
        guard allowSecure || located.writeTier < .secure else {
            throw CharacteristicError.secure(name: name, service: located.serviceName)
        }
        guard let kind = located.kind else {
            throw CharacteristicError.unsupportedFormat(name: name, format: "unknown")
        }
        let requested = try CharacteristicValue.coerce(input, name: name, kind: kind,
                                                       metadata: characteristic.metadata, catalogue: located.entry)
        guard device.accessory.isReachable else {
            throw CharacteristicError.unreachable(accessory: device.accessory.name)
        }

        var previous = characteristic.value
        if characteristic.properties.readable, let read = try? await fresh(characteristic) {
            previous = read
        }

        try await characteristic.write(requested)

        var result: [String: Any] = [
            "success": true,
            "device": device.accessory.name,
            "id": device.accessory.id,
            "characteristic": name,
            "service": located.service.name,
            "serviceId": located.service.id,
            "previous": CharacteristicValue.json(previous, kind: kind),
            "requested": CharacteristicValue.json(requested, kind: kind)
        ]

        guard characteristic.properties.readable else {
            // Write-only (a remote key, say): there is nothing to read back.
            result["readBack"] = NSNull()
            result["confirmed"] = false
            return result
        }

        var readBack = try? await fresh(characteristic)
        if !CharacteristicValue.matches(readBack, requested) {
            // Bridges can lag; give the device a moment before calling it a mismatch.
            try? await Task.sleep(nanoseconds: UInt64(readBackDelay * 1_000_000_000))
            readBack = (try? await fresh(characteristic)) ?? readBack
        }
        result["readBack"] = CharacteristicValue.json(readBack, kind: kind)
        result["confirmed"] = CharacteristicValue.matches(readBack, requested)
        if let label = label(for: readBack, entry: located.entry) { result["label"] = label }
        return result
    }

    private static func label(for value: Any?, entry: HAPCharacteristicEntry?) -> String? {
        guard let entry, entry.isEnum, let number = value as? NSNumber, let int = Int(exactly: number.doubleValue) else { return nil }
        return entry.label(for: int)
    }
}
