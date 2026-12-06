import Foundation

/// What happened to one device of a batch.
struct BatchDeviceResult {
    enum Status: String {
        case succeeded, failed, skipped, unreachable
    }

    let status: Status
    /// The device's identity, its status and, for a planned device, a `writes` list with
    /// `characteristic`, `previous`, `requested`, `readBack` and `confirmed` per write.
    let dictionary: [String: Any]

    var name: String? { dictionary["name"] as? String }
    var writes: [[String: Any]] { dictionary["writes"] as? [[String: Any]] ?? [] }
    var error: String? { dictionary["error"] as? String }
}

/// The outcome of a batch: one entry per device, then the counts.
struct BatchResult {
    struct Summary: Equatable {
        var succeeded = 0
        var failed = 0
        var skipped = 0
        var unreachable = 0

        var dictionary: [String: Any] {
            ["succeeded": succeeded, "failed": failed, "skipped": skipped, "unreachable": unreachable,
             "total": succeeded + failed + skipped + unreachable]
        }
    }

    /// Planned devices in plan order, then devices that could not be planned, then skipped ones.
    let devices: [BatchDeviceResult]
    let summary: Summary

    var dictionary: [String: Any] {
        ["devices": devices.map(\.dictionary), "summary": summary.dictionary]
    }
}

/// Carries a plan out. Devices are written in parallel; writes to the same accessory
/// run one after another in plan order. The batch is not atomic: one device failing
/// or timing out leaves the others to finish.
@MainActor
enum BatchExecutor {
    /// Seconds one device may take before it is reported as failed.
    nonisolated static let defaultTimeout: TimeInterval = 10

    static func run(_ plan: BatchPlan, timeout: TimeInterval = defaultTimeout) async throws -> BatchResult {
        guard !plan.dryRun else { throw BatchError.dryRunPlan }

        var chains: [[Int]] = []
        var chainByAccessory: [String: Int] = [:]
        for (index, step) in plan.steps.enumerated() {
            if let chain = chainByAccessory[step.target.accessory.id] {
                chains[chain].append(index)
            } else {
                chainByAccessory[step.target.accessory.id] = chains.count
                chains.append([index])
            }
        }

        let planned: [BatchDeviceResult] = await withTaskGroup(of: [(Int, BatchDeviceResult)].self) { group in
            for chain in chains {
                group.addTask { @MainActor in
                    var done: [(Int, BatchDeviceResult)] = []
                    for index in chain {
                        done.append((index, await perform(plan.steps[index], timeout: timeout)))
                    }
                    return done
                }
            }
            var results = [BatchDeviceResult?](repeating: nil, count: plan.steps.count)
            for await chain in group {
                for (index, result) in chain { results[index] = result }
            }
            return results.compactMap { $0 }
        }

        let devices = planned
            + plan.failed.map { BatchDeviceResult(status: .failed, dictionary: $0.dictionary) }
            + plan.skipped.map { BatchDeviceResult(status: .skipped, dictionary: $0.dictionary) }

        var summary = BatchResult.Summary()
        for device in devices {
            switch device.status {
            case .succeeded: summary.succeeded += 1
            case .failed: summary.failed += 1
            case .skipped: summary.skipped += 1
            case .unreachable: summary.unreachable += 1
            }
        }
        return BatchResult(devices: devices, summary: summary)
    }

    /// Plans and, unless `dryRun`, executes. Returns the plan for a dry run and the
    /// per-device results otherwise, as the tool result body.
    static func control(_ selection: BatchSelection, action: BatchAction? = nil, homes: [HomeModel],
                        limit: Int = BatchPlanner.defaultLimit, dryRun: Bool = false,
                        timeout: TimeInterval = defaultTimeout,
                        zoneRooms: BatchResolver.ZoneLookup? = nil) async throws -> [String: Any] {
        let plan = try BatchPlanner.plan(selection, action: action, homes: homes, limit: limit,
                                         dryRun: dryRun, zoneRooms: zoneRooms)
        if dryRun { return plan.dictionary }
        var result = try await run(plan, timeout: timeout).dictionary
        result["dryRun"] = false
        return result
    }

    // MARK: - One device

    private static func perform(_ step: BatchPlan.Step, timeout: TimeInterval) async -> BatchDeviceResult {
        var entry = step.target.summary
        entry["action"] = step.action

        func finish(_ status: BatchDeviceResult.Status, error: String? = nil, fields: [String: Any] = [:]) -> BatchDeviceResult {
            var dict = fields.merging(entry) { _, identity in identity }
            dict["status"] = status.rawValue
            if let error { dict["error"] = error }
            return BatchDeviceResult(status: status, dictionary: dict)
        }

        guard step.target.accessory.isReachable else {
            return finish(.unreachable, error: "Device not reachable")
        }

        do {
            let done = try await MCPTimeout.run(seconds: timeout) {
                ["writes": try await write(step)]
            }
            let writes = done["writes"] as? [[String: Any]] ?? []
            entry["writes"] = writes
            entry["confirmed"] = writes.allSatisfy { $0["confirmed"] as? Bool == true }
            return finish(.succeeded)
        } catch is MCPTimeout.TimedOut {
            // The write may still land: the device was asked and has not answered yet.
            return finish(.failed, error: "Timed out after \(MCPTimeout.describe(timeout)) seconds", fields: ["timedOut": true])
        } catch CharacteristicError.unreachable {
            return finish(.unreachable, error: "Device not reachable")
        } catch {
            let (message, fields) = BatchError.describe(error)
            return finish(.failed, error: message, fields: fields)
        }
    }

    private static func write(_ step: BatchPlan.Step) async throws -> [[String: Any]] {
        var rows: [[String: Any]] = []
        for write in step.writes {
            let done = try await CharacteristicAccess.write(write.characteristic, value: write.value, on: step.target.device)
            var row: [String: Any] = [:]
            for key in ["characteristic", "previous", "requested", "readBack", "confirmed", "label"] {
                if let value = done[key] { row[key] = value }
            }
            rows.append(row)
        }
        return rows
    }
}
