# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP). Fork of coalsi/HomeMCPBridge, HomeKit-only (the Govee and Scrypted plugins were removed). The plan for the fork is in `ROADMAP.md`.

## Important Notes

**This is an MCP-only interface.** The app exposes HomeKit data and controls as MCP tools. It does NOT contain automation logic; the AI client handles all decision-making.

**Do not call tools that write to real devices while testing.** Ask the user to test by hand.

**Do not change signing settings, the bundle identifier or entitlements without asking.**

## Architecture

- Mac Catalyst app (runs on macOS), sources under `AppleHomeMCP/`
- MCP server speaks JSON-RPC over stdin/stdout; the settings window and menu bar item run in the same process
- The server starts only after HomeKit has delivered its homes

| Folder | Contents |
| --- | --- |
| `App/` | `AppDelegate`, `SceneDelegate`, `LaunchResponsibility` |
| `Core/` | HomeKit-free logic, unit-tested with `swift test`: `MCP`, `Addressing`, `Catalogue`, `Characteristics`, and (not yet wired to tools) `Safety`, `Scenes`, `Batch`, `Climate`, `Recorder` |
| `MCP/` | `MCPServer` (stdio loop) and `Tools/` (tool definitions) |
| `HomeKit/` | `HomeKitManager`, `HomeKitAdapters`, `CameraManager`, `DeviceSummary` |
| `Events/` | `MotionSensorManager`, `ContactSensorManager`, `MCPPostManager` |
| `UI/` | View controllers, sidebar, `MenuBarManager`, `AppKitBridge` |
| `Support/` | `ActivityLog`, `SettingsManager` |

`main.swift` holds only launch handling and the `UIApplicationMain` call. The project uses a folder-synchronized group: new files under `AppleHomeMCP/` join the target automatically.

## MCP Tools

Tools are `MCPTool` values registered in `MCPServer.makeRegistry()` and defined in `AppleHomeMCP/MCP/Tools/`. Each has a name, description, JSON schema, risk tier, timeout and async handler; failures are thrown (`MCPToolError`) and reach the client as `isError` results. The README's tool table is generated from the registry: after adding or changing a tool, build and run `scripts/update-tool-docs.py`.

Device tools resolve their target with `DeviceSelector` and `DeviceResolver` (`Core/Addressing`) through the adapters in `HomeKit/HomeKitAdapters.swift`. Service and characteristic names, enum labels and write risk tiers come from `HAPCatalogue` (`Core/Catalogue`).

Generic characteristic access (`get_accessory`, `read_characteristic`, `write_characteristic`) lives in `CharacteristicAccess` (`Core/Characteristics`): describe, locate, validate, read with cached fallback, write with read-back. It refuses Secure-tier writes; keep it that way until the safety gate (roadmap item 9) routes them. Later control tools should write through it rather than calling HomeKit directly.

`Core/Safety` (settings, policy, rate limiter, change log), `Core/Scenes`, `Core/Batch`, `Core/Climate` and `Core/Recorder` (SQLite event store) hold tested logic for roadmap items 9, 1, 7, 4 and 10. None of it is registered as a tool or backed by a HomeKit adapter yet; each refuses Secure-tier targets on its own, with no flag to override.

## MCPPost

Broadcasts motion, occupancy, doorbell and contact events to an HTTP endpoint configured in the MCPPost tab. Payload format is in the README.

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
- The development team ID lives in `Config/Local.xcconfig`, which is git-ignored and included by `Config/Signing.xcconfig` (the target's base configuration). Never write `DEVELOPMENT_TEAM` into `project.pbxproj`; if Xcode's Signing tab has put it there, move it back to `Local.xcconfig` before committing.
- Signing currently uses a free Personal Team, whose profiles expire after 7 days; rebuild when the app stops launching.

Known upstream bug, deliberately not fixed yet: `HomeKitManager.setLock` writes to the wrong characteristic UUID (0x20, Manufacturer; LockTargetState is 0x1E), so `lock`/`unlock` fail. Fix it together with the safety gate (roadmap item 9), not before.

Three compiler warnings predate the fork: `NSLock` use in an async context in `CameraManager.swift`, and an unmutated `var` in `SetupViewController.swift`.

## Key Files

- `AppleHomeMCP/MCP/Tools/` - tool definitions
- `AppleHomeMCP/Core/` - registry, dispatcher, addressing, characteristic catalogue
- `AppleHomeMCP/HomeKit/HomeKitManager.swift` - device listing, state and control
- `AppleHomeMCP/AppleHomeMCP.entitlements` - HomeKit entitlement
- `AppleHomeMCP/Info.plist` - app configuration
- `ROADMAP.md` - scope and build order for the fork
