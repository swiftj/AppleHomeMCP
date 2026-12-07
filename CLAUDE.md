# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP). Fork of coalsi/HomeMCPBridge, HomeKit-only (the Govee and Scrypted plugins were removed). The plan for the fork is in `ROADMAP.md`.

## Important Notes

**This is an MCP-only interface.** The app exposes HomeKit data and controls as MCP tools. It does NOT contain automation logic; the AI client handles all decision-making.

**Do not call tools that write to real devices while testing.** Ask the user to test by hand.

**Do not change signing settings, the bundle identifier or entitlements without asking.**

## Architecture

- Mac Catalyst app (runs on macOS), sources under `AppleHomeMCP/`
- MCP server speaks JSON-RPC over stdin/stdout. There is no interface: no window, menu bar item or Dock icon. The process exits when stdin closes
- It is still a UIKit app. HomeKit refuses device reads and writes ("Missing entitlement for API") unless the app is in the foreground state, so `App/HeadlessWindow.swift` keeps one transparent, click-through window. Do not order that window out, destroy its scene session or replace `UIApplicationMain` with a plain run loop; `scripts/smoke.py` checks a fresh read for this reason
- The server starts only after HomeKit has delivered its homes

| Folder | Contents |
| --- | --- |
| `App/` | `AppDelegate`, `HeadlessWindow`, `LaunchResponsibility` |
| `Core/` | HomeKit-free logic, unit-tested with `swift test`: `MCP`, `Addressing`, `Catalogue`, `Characteristics`, `Devices`, `Scenes`, `Automations`, `Television`, `Batch`, `Climate`, `Housekeeping`, `Recorder`, `Safety` (change log) |
| `MCP/` | `MCPServer` (stdio loop) and `Tools/` (tool definitions) |
| `HomeKit/` | `HomeKitManager`, `HomeKitAdapters`, `HomeKitSceneAdapters`, `CameraManager` |
| `Events/` | `HomeRecorder` (delegate of every home and accessory; writes the event database) |
| `Support/` | `ActivityLog` (the `log` function, to stderr) |

`main.swift` holds only launch handling and the `UIApplicationMain` call. The project uses a folder-synchronized group: new files under `AppleHomeMCP/` join the target automatically.

## MCP Tools

Tools are `MCPTool` values registered in `MCPServer.makeRegistry()` and defined in `AppleHomeMCP/MCP/Tools/`. Each has a name, description, JSON schema, risk tier, timeout and async handler; failures are thrown (`MCPToolError`) and reach the client as `isError` results. The README's tool table is generated from the registry: after adding or changing a tool, build and run `scripts/update-tool-docs.py`.

Device tools resolve their target with `DeviceSelector` and `DeviceResolver` (`Core/Addressing`) through the adapters in `HomeKit/HomeKitAdapters.swift`. Service and characteristic names, enum labels and write risk tiers come from `HAPCatalogue` (`Core/Catalogue`).

Generic characteristic access (`get_accessory`, `read_characteristic`, `write_characteristic`) lives in `CharacteristicAccess` (`Core/Characteristics`): describe, locate, validate, read with cached fallback, write with read-back. Later control tools should write through it rather than calling HomeKit directly.

Scenes are `SceneAccess` (`Core/Scenes`), backed by `HomeKit/HomeKitSceneAdapters.swift` and exposed in `MCP/Tools/SceneTools.swift`. Changes that are not a single characteristic write go through `ToolSupport.logged` so they reach the change log.

Automations are `AutomationAccess` (`Core/Automations`), backed by `HomeKit/HomeKitAutomationAdapters.swift` and exposed in `MCP/Tools/AutomationTools.swift`: `HMTrigger`s are listed and explained, enabled and disabled, created (one time, sun, characteristic or presence event that runs existing scenes, with an optional condition, a time window and/or device values, and a turn-off time), edited by `update_automation` (name, trigger, turn-off time, days, condition, scenes) and deleted. `update_automation` changes things in place; with `recreate` it builds a replacement first, switched off, then deletes the original, because HomeKit refuses some in-place edits (see ROADMAP.md). Changes go through `ToolSupport.logged`.

Televisions are `TVAccess` (`Core/Television`), exposed in `MCP/Tools/TVTools.swift`: a TV is any accessory with a Television service; inputs come from its InputSource services and volume from its Speaker service. Every TV write goes through `CharacteristicAccess.write` inside `ToolSupport.audited`.

Device listing, state and single-device control are `DeviceListing` and `DeviceControl` (`Core/Devices`), exposed in `MCP/Tools/DeviceTools.swift`. Named actions (on, lock, position, arm_night and so on) live in one table, `BatchActionTable` (`Core/Batch`), shared by `control_device` and `control_devices`: add an action there, never in a tool. `HomeKitManager` now only owns the `HMHomeManager` and lists homes and rooms.

Batch control is `Core/Batch` (selection, planner, executor, state), exposed in `MCP/Tools/BatchTools.swift`; zones come from `HMHome.zones` and each write is recorded with `ToolSupport.recordBatch`.

Climate is `ClimateControl` (`Core/Climate`), exposed in `MCP/Tools/ClimateTools.swift`; each field written is recorded with `ToolSupport.recordFields`.

Renaming and reorganising are `Housekeeping` (`Core/Housekeeping`), backed by `HomeKit/HomeKitHousekeepingAdapters.swift` and exposed in `MCP/Tools/HousekeepingTools.swift`: each change is made into a `HousekeepingPlan` (preview for dry runs, `detail` for the change log, `apply`). Deleting a non-empty room is allowed and reports what moves.

Event history is `Core/Recorder` (`EventStore`, SQLite at `~/Library/Application Support/AppleHomeMCP/events.sqlite`, 30-day retention) fed by `Events/HomeRecorder.swift` and read by `MCP/Tools/EventTools.swift`. `HomeRecorder` is the only delegate of homes and accessories: do not set another. Every write goes through `HKCharacteristic.write`, which records it as `self`; changes HomeKit reports are `external`. Only one process records (a `flock` on `recorder.lock`); a second copy of the app reads the same database.

## No restrictions of our own

John's decision (6 December 2026): the server adds no restrictions beyond what HomeKit enforces. Locks, garage doors, doors and security systems are written like any other device, by `control_device` and `control_devices` (lock, unlock, open, close, arm_*, disarm in `BatchActionTable`), `write_characteristic` and scenes. Do not add allowlists, modes, confirmation steps, rate limits or refusals by device type. Permission to call a tool belongs to the MCP client.

What remains is not a restriction: values are validated against the device's own metadata before a write; `tools/list` carries read-only annotations from each tool's risk tier; `RiskTier.secure` and `writeTier` are labels only; and write tools run inside `ToolSupport.audited`, which appends to the change log at `~/Library/Application Support/AppleHomeMCP/changes.jsonl`, read by `get_change_log`.

## Building and testing

```bash
# Compile check, no signing needed
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build

# Unit tests for the HomeKit-free core (AppleHomeMCP/Core), no signing needed
swift test

# Signed build with the team set in the project, then a read-only stdio smoke test
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' -allowProvisioningUpdates build
scripts/smoke.py
```

- An unsigned build compiles but aborts at launch on its first HomeKit call (TCC). Only a build signed with a profile carrying the HomeKit entitlement can run.
- `AppleHomeMCP/Core` must stay free of HomeKit, UIKit and AppKit imports: it is compiled into the app and also into the SwiftPM target `AppleHomeCore` (see `Package.swift`), which is how it gets tested. Tests live in `Tests/AppleHomeCoreTests`.
- macOS holds the *launching* process responsible for HomeKit access, so a binary started by a shell or MCP client would be killed. `App/LaunchResponsibility.swift` re-executes the app with responsibility disclaimed before anything touches HomeKit; it is called first thing in `main.swift`. Do not move HomeKit access ahead of it.
- `scripts/smoke.py` only calls read-only tools. Keep it that way.
- `scripts/package-extension.py` builds the Claude Desktop extension `dist/AppleHomeMCP.mcpb` from a signed Release build and `extension/manifest.json`; the manifest's tool list is filled in from the built app and its version is the app's major.minor plus the git commit count (Claude Desktop only offers an update for a higher version), so do not edit them by hand and commit before packaging. It sends only `initialize` and `tools/list`. `build/` and `dist/` are git-ignored.
- The development team ID lives in `Config/Local.xcconfig`, which is git-ignored and included by `Config/Signing.xcconfig` (the target's base configuration). Never write `DEVELOPMENT_TEAM` into `project.pbxproj`; if Xcode's Signing tab has put it there, move it back to `Local.xcconfig` before committing.
- Signing currently uses a free Personal Team, whose profiles expire after 7 days; rebuild when the app stops launching.

Two compiler warnings predate the fork: `NSLock` use in an async context in `CameraManager.swift`.

## Key Files

- `AppleHomeMCP/MCP/Tools/` - tool definitions
- `AppleHomeMCP/Core/` - registry, dispatcher, addressing, characteristic catalogue
- `AppleHomeMCP/HomeKit/HomeKitManager.swift` - the home manager; `HomeKitAdapters.swift` wraps HomeKit objects for the core
- `AppleHomeMCP/AppleHomeMCP.entitlements` - HomeKit entitlement
- `AppleHomeMCP/Info.plist` - app configuration
- `ROADMAP.md` - scope and build order for the fork
