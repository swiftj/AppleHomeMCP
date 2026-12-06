# AppleHomeMCP

Native macOS HomeKit integration for AI assistants via the Model Context Protocol (MCP).

AppleHomeMCP is a Mac Catalyst app that exposes Apple Home to MCP clients such as Claude Code and Claude Desktop. It talks to HomeKit directly: no Homebridge, no Home Assistant, no cloud service.

This is a fork of [coalsi/HomeMCPBridge](https://github.com/coalsi/HomeMCPBridge) by Corey Silvia, extended towards full Apple Home coverage. [ROADMAP.md](ROADMAP.md) describes the plan; the fork is HomeKit-only, so upstream's Govee and Scrypted plugins have been removed.

## Status

Groundwork is in progress. The app currently offers the 11 HomeKit tools inherited from upstream. Scenes, TVs, climate, automations, batch control, the safety gate and the event log are planned and not yet built.

## Requirements

- macOS 14.0 (Sonoma) or later
- Xcode, and an Apple developer team whose provisioning profile carries the HomeKit entitlement (see "Signing constraint" in [ROADMAP.md](ROADMAP.md))
- Devices set up in the Apple Home app, on a Mac signed in to the same iCloud account

## Building

1. Open `AppleHomeMCP.xcodeproj` in Xcode.
2. In Signing & Capabilities, choose your team. Change the bundle identifier if yours differs from `com.swiftj.AppleHomeMCP`.
3. Select "My Mac (Mac Catalyst)" and build and run (Cmd+R).
4. Approve the HomeKit permission prompt on first launch. A process started by an MCP client cannot show that prompt, so launch the app once from Finder or Xcode first.

To check that the code compiles without signing:

```bash
xcodebuild -scheme AppleHomeMCP -destination 'platform=macOS,variant=Mac Catalyst' CODE_SIGNING_ALLOWED=NO build
```

An unsigned build compiles but cannot run: macOS terminates it on its first HomeKit call.

Unit tests for the HomeKit-free core run with `swift test`. After a signed build, `scripts/smoke.py` pipes `initialize`, `tools/list` and read-only tool calls through the app and checks the replies.

## Configuration

Add the app's binary to your MCP configuration (`.mcp.json`, or the Claude Desktop config):

```json
{
  "mcpServers": {
    "homekit": {
      "command": "/Applications/AppleHomeMCP.app/Contents/MacOS/AppleHomeMCP",
      "args": []
    }
  }
}
```

The Settings tab in the app shows this snippet with the path of the running copy.

## MCP tools

### Devices

| Tool | Purpose |
| --- | --- |
| `list_devices` | All HomeKit accessories with room, type and reachability |
| `get_device_state` | Current state of a device, by name |
| `control_device` | `on`, `off`, `toggle`, `brightness`, `color`, `lock`, `unlock`, `open`, `close` |
| `list_rooms` | All rooms in all homes |
| `list_homes` | All homes |

Controllable service types today: lightbulb, switch, outlet, fan, garage door and lock.

### Cameras

| Tool | Purpose |
| --- | --- |
| `list_cameras` | All HomeKit cameras |
| `capture_snapshot` | Snapshot from a camera, as base64 JPEG |

### Motion and events

| Tool | Purpose |
| --- | --- |
| `list_motion_sensors` | Motion sensors, occupancy sensors and doorbells |
| `get_motion_state` | Current motion state of a sensor |
| `subscribe_events` | Start buffering motion and contact events |
| `get_pending_events` | Poll buffered motion, doorbell and contact events |

## MCPPost (event broadcasting)

MCPPost sends sensor events (motion, occupancy, doorbell, contact) to an HTTP endpoint you configure in the MCPPost tab. This is the only path by which the app sends home activity off the Mac.

```json
{
  "event_id": "uuid",
  "event_type": "motion|occupancy|doorbell|contact",
  "source": "HomeKit",
  "timestamp": "2024-01-18T21:00:00Z",
  "sensor": { "name": "Front Door Motion", "id": "sensor-uuid", "room": "Hallway", "home": "Home" },
  "data": { "detected": true }
}
```

Contact sensors send `"state": "open"` and `"isOpen": true` in `data` instead of `detected`.

## Source layout

| Folder | Contents |
| --- | --- |
| `AppleHomeMCP/App` | App and scene delegates, launch handling |
| `AppleHomeMCP/Core` | HomeKit-free logic, tested through `Package.swift` |
| `AppleHomeMCP/MCP` | MCP server: JSON-RPC over stdin/stdout, tool list and dispatch |
| `AppleHomeMCP/HomeKit` | HomeKit manager, cameras |
| `AppleHomeMCP/Events` | Motion and contact sensors, MCPPost |
| `AppleHomeMCP/UI` | Settings window, sidebar, menu bar |
| `AppleHomeMCP/Support` | Activity log, app settings |

The Xcode project uses a folder-synchronized group, so a new `.swift` file under `AppleHomeMCP/` joins the target without a project edit.

## Troubleshooting

- **No devices found.** Check the devices exist in the Home app, that HomeKit permission was granted, and restart the app.
- **Device not reachable.** Check that it is powered, on the network, and reachable in the Home app.
- **MCP not connecting.** The app must be running, and the path in the MCP config must match the installed copy. Restart the MCP client after changing its config.

## License

MIT License. See [LICENSE](LICENSE); the original copyright notice is retained.
