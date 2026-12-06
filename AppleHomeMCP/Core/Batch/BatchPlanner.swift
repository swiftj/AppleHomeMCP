import Foundation

/// What a batch will write, worked out and validated before anything is sent.
/// Only `BatchPlanner` can make one, so every plan has been through the Secure check.
struct BatchPlan {
    /// One validated characteristic write.
    struct Write {
        let characteristic: String
        /// The value to hand to the characteristic, already coerced and range-checked.
        let value: Any
        /// The same value as JSON.
        let json: Any
    }

    /// Everything planned for one service.
    struct Step {
        let target: BatchTarget
        let action: String
        let writes: [Write]
    }

    /// A device that could not be planned: not found, ambiguous, action unsupported or value invalid.
    struct Failure {
        /// Who it was about: the target's summary, or the selector as given.
        let device: [String: Any]
        let message: String
        let fields: [String: Any]

        var dictionary: [String: Any] {
            var dict = fields.merging(device) { _, identity in identity }
            dict["status"] = BatchDeviceResult.Status.failed.rawValue
            dict["error"] = message
            return dict
        }
    }

    let steps: [Step]
    /// Devices left untouched on purpose. Secure devices always end up here.
    let skipped: [BatchSkipped]
    let failed: [Failure]
    /// Services a filter without a `type` matched that have no way to carry the action
    /// out (a sensor in a room being switched off). Counted, not listed.
    let ignored: Int
    let dryRun: Bool
    let limit: Int

    fileprivate init(steps: [Step], skipped: [BatchSkipped], failed: [Failure], ignored: Int, dryRun: Bool, limit: Int) {
        self.steps = steps
        self.skipped = skipped
        self.failed = failed
        self.ignored = ignored
        self.dryRun = dryRun
        self.limit = limit
    }

    /// The planned writes, one row per characteristic: device, service, characteristic, value.
    var plannedWrites: [[String: Any]] {
        steps.flatMap { step in
            step.writes.map { write -> [String: Any] in
                var row = step.target.summary
                row["reachable"] = step.target.accessory.isReachable
                row["action"] = step.action
                row["characteristic"] = write.characteristic
                row["value"] = write.json
                return row
            }
        }
    }

    var dictionary: [String: Any] {
        [
            "dryRun": dryRun,
            "count": steps.count,
            "limit": limit,
            "writes": plannedWrites,
            "skipped": skipped.map(\.dictionary),
            "failed": failed.map(\.dictionary),
            "ignored": ignored
        ]
    }
}

/// Selection + action → plan. Nothing here touches a device.
@MainActor
enum BatchPlanner {
    /// How many devices a filter may match before a dry run is required.
    nonisolated static let defaultLimit = 25

    /// - Parameters:
    ///   - action: The action for `.devices` and `.filter` selections. Ignored for
    ///     `.pairs`, where each pair carries its own.
    ///   - limit: A filter that plans writes to more devices than this is refused
    ///     with `BatchError.overLimit` unless `dryRun` is set.
    ///   - dryRun: Marks the plan as not executable; `BatchExecutor` refuses it.
    ///
    /// Throws when the call as a whole is wrong (unknown action, unknown room, over the
    /// limit). A problem with one device becomes an entry in `failed` or `skipped`.
    static func plan(_ selection: BatchSelection, action: BatchAction? = nil, homes: [HomeModel],
                     limit: Int = defaultLimit, dryRun: Bool = false,
                     zoneRooms: BatchResolver.ZoneLookup? = nil) throws -> BatchPlan {
        var builder = Builder(resolver: BatchResolver(homes: homes, zoneRooms: zoneRooms))

        switch selection {
        case .devices(let selectors):
            guard let action else { throw BatchError.missingAction }
            try BatchActionTable.validate(action)
            for selector in selectors { builder.add(selector, action: action) }

        case .filter(let filter):
            guard let action else { throw BatchError.missingAction }
            try BatchActionTable.validate(action)
            for target in try builder.resolver.targets(matching: filter) {
                builder.add(target, action: action, listUnsupported: filter.type != nil)
            }
            if builder.steps.count > limit, !dryRun {
                throw BatchError.overLimit(count: builder.steps.count, limit: limit)
            }

        case .pairs(let pairs):
            for pair in pairs { builder.add(pair.device, action: pair.action, allowRepeats: true) }
        }

        return BatchPlan(steps: builder.steps, skipped: builder.skipped, failed: builder.failed,
                         ignored: builder.ignored, dryRun: dryRun, limit: limit)
    }

    @MainActor
    private struct Builder {
        let resolver: BatchResolver
        var steps: [BatchPlan.Step] = []
        var skipped: [BatchSkipped] = []
        var failed: [BatchPlan.Failure] = []
        var ignored = 0
        private var seen: Set<String> = []

        init(resolver: BatchResolver) {
            self.resolver = resolver
        }

        /// An explicitly listed device. Secure services are skipped and listed, exactly
        /// as for a filter: naming a lock in a batch does not get it written.
        mutating func add(_ selector: DeviceSelector, action: BatchAction, allowRepeats: Bool = false) {
            let identity = BatchPlanner.identity(of: selector)
            do {
                let (device, services) = try resolver.explicit(selector)
                let targets = services.map { BatchTarget(home: device.home, accessory: device.accessory, service: $0) }
                let open = try targets.filter { !$0.isSecure }
                    .filter { try BatchActionTable.writes(for: action, on: $0.service) != nil }

                if open.isEmpty {
                    if let secure = targets.first(where: \.isSecure) {
                        skip(.secure(secure))
                    } else {
                        fail(identity.merging(["id": device.accessory.id, "name": device.accessory.name]) { _, new in new },
                             message: "'\(device.accessory.name)' does not support action '\(action.name)'", fields: [:])
                    }
                    return
                }

                var chosen = open
                if chosen.count > 1 {
                    let primary = chosen.filter(\.service.isPrimary)
                    guard primary.count == 1 else {
                        throw AddressingError.ambiguousService(
                            accessory: device.accessory.name,
                            candidates: chosen.map { ServiceCandidate(id: $0.service.id, name: $0.service.name, typeUUID: $0.service.typeUUID) })
                    }
                    chosen = primary
                }
                add(chosen[0], action: action, listUnsupported: true, allowRepeats: allowRepeats)
            } catch {
                let (message, fields) = BatchError.describe(error)
                fail(identity, message: message, fields: fields)
            }
        }

        /// One service, from a filter or already picked from an explicit device.
        mutating func add(_ target: BatchTarget, action: BatchAction, listUnsupported: Bool, allowRepeats: Bool = false) {
            if target.isSecure {
                skip(.secure(target))
                return
            }
            do {
                guard let wanted = try BatchActionTable.writes(for: action, on: target.service) else {
                    if listUnsupported {
                        skip(BatchSkipped(target: target, reason: .unsupportedAction,
                                          message: "'\(target.service.name)' does not support action '\(action.name)'"))
                    } else {
                        ignored += 1
                    }
                    return
                }

                var writes: [BatchPlan.Write] = []
                for (query, value) in wanted {
                    let located = try CharacteristicAccess.locate(query, on: target.device)
                    // Belt and braces: a Secure characteristic never becomes a planned write.
                    guard located.writeTier < .secure else {
                        skip(.secure(target))
                        return
                    }
                    guard located.characteristic.properties.writable else {
                        throw CharacteristicError.notWritable(name: located.name)
                    }
                    guard let kind = located.kind else {
                        throw CharacteristicError.unsupportedFormat(name: located.name, format: "unknown")
                    }
                    let coerced = try CharacteristicValue.coerce(value, name: located.name, kind: kind,
                                                                 metadata: located.characteristic.metadata, catalogue: located.entry)
                    writes.append(BatchPlan.Write(characteristic: located.name, value: coerced,
                                                  json: CharacteristicValue.json(coerced, kind: kind)))
                }

                if !allowRepeats, !seen.insert(target.service.id).inserted { return }
                steps.append(BatchPlan.Step(target: target, action: action.name, writes: writes))
            } catch {
                let (message, fields) = BatchError.describe(error)
                fail(target.summary, message: message, fields: fields)
            }
        }

        private mutating func skip(_ entry: BatchSkipped) {
            guard seen.insert("skipped:" + entry.target.service.id).inserted else { return }
            skipped.append(entry)
        }

        private mutating func fail(_ device: [String: Any], message: String, fields: [String: Any]) {
            failed.append(BatchPlan.Failure(device: device, message: message, fields: fields))
        }
    }

    /// The selector as the caller gave it, for a device that never resolved.
    static func identity(of selector: DeviceSelector) -> [String: Any] {
        var dict: [String: Any] = [:]
        switch selector.target {
        case .id(let id):
            dict["id"] = id
        case .name(let name, let room, let home):
            dict["name"] = name
            if let room { dict["room"] = room }
            if let home { dict["home"] = home }
        }
        if let service = selector.service { dict["service"] = service }
        return dict
    }
}
