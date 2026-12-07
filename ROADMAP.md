# HomeMCPBridge fork: extension scope

Dec 6, 2026 · @John Swift

## Summary

The fork takes HomeMCPBridge from 14 tools covering lights, switches, locks and cameras to full Apple Home coverage: scenes, TVs, automations, climate, every remaining device type, batch control, housekeeping, a safety gate and a real event log. Scope is based on the upstream source at its 15 October 2026 commit ([repository](https://github.com/coalsi/HomeMCPBridge)).

Build order differs from the order the gaps were listed in. The generic characteristic tool (item 6) and the safety gate (item 9) go first, because scenes, TVs, climate and batch control all sit on top of them, and a generic write tool must not ship without the lock and garage guard.

| Order | Work | Size | Depends on |
| --- | --- | --- | --- |
| 0 | Groundwork: split the source, tool registry, device addressing, tests | M | none |
| 1 | Item 6: generic characteristic read/write | M | Groundwork |
| 2 | Item 9: safety gate | M | Item 6 |
| 3 | Item 1: scenes | M | Items 6, 9 |
| 4 | Item 2: TVs and media | M | Item 6 |
| 5 | Item 7: batch control | S | Item 6, 9 |
| 6 | Item 4: thermostats and climate | S | Item 6 |
| 7 | Item 5: more device types | M | Item 6, 9 |
| 8 | Item 10: event delivery and history | L | Groundwork |
| 9 | Item 3: automations | L | Items 1, 9 |
| 10 | Item 8: housekeeping | S | Groundwork |

Size is relative: S is one focused Claude Code session, M is two or three, L is four or more plus manual testing against real devices. Steps 0 to 4 deliver the two gaps that matter most day to day, scenes and TVs.

## Signing constraint

A self-built copy of this app can reach HomeKit only if it is signed with a provisioning profile that carries the HomeKit entitlement. macOS checks for the entitlement at launch and refuses HomeKit calls without it; an app signed by hand launches but every HomeKit API fails ([Apple Developer Forums](https://developer.apple.com/forums/thread/849288)). Packaging as a Claude Desktop extension does not change this, because the extension would still launch the same app.

Without Apple Developer Program membership there are three routes.

| Route | Cost | What it delivers | Catch |
| --- | --- | --- | --- |
| A. Free Personal Team in Xcode | Free | The fork as scoped, if Xcode accepts the HomeKit capability for a Mac target | Unconfirmed, and Apple engineers imply Personal Teams are restricted on the Mac. Free profiles [expire after 7 days](https://developer.apple.com/support/compare-memberships/), so the app needs rebuilding weekly |
| B. Apple Developer Program | Paid annual membership | The fork exactly as scoped in this document | Cost only |
| C. Wrapper extension over HomeClaw | Free | A Node-based Claude Desktop extension that calls `homeclaw-cli`. No Apple signing is needed because [HomeClaw](https://github.com/omarshahine/HomeClaw), installed from the Mac App Store, holds the entitlement | Limited to what HomeClaw's CLI exposes; depends on a third-party app |

Route A is tested in a few minutes: open the unmodified upstream project in Xcode, sign in with an Apple ID, choose the Personal Team and build. Xcode either produces a profile or reports that the team does not support HomeKit.

Route C changes the scope. HomeClaw already provides scenes (list, inspect, run, edit), automations, thermostat control, locks, zones, groups and a queryable event log. What remains to build in the wrapper is smaller:

| Item | Under route C |
| --- | --- |
| 1 Scenes | Covered by HomeClaw; add the diagnostic view that compares each action's target with the current value |
| 2 TVs | Build: HomeClaw has no TV tools, only raw writes to a bridged TV's `active` characteristic by service type |
| 3 Automations | Covered |
| 4 Climate | Covered for thermostats |
| 5 More device types | Partly covered; check each type against HomeClaw's writable characteristics |
| 6 Generic read/write | Partly covered: named characteristics only, no vendor-specific ones |
| 7 Batch control | Build |
| 8 Housekeeping | Zones and groups covered; check renames and room moves |
| 9 Safety gate | Build, in the wrapper |
| 10 Events | Covered by HomeClaw's local event log |

The groundwork, setup and kickoff sections below describe routes A and B. Under route C they are replaced by a small Node project packaged as an `.mcpb` bundle.

## Codebase today

The whole app is one file, `HomeMCPBridge/main.swift`, at 6,628 lines. It is a Mac Catalyst app that speaks MCP over stdin and stdout, with a settings window and menu bar item in the same process.

| Area | Lines | What it does | What the fork changes |
| --- | --- | --- | --- |
| `HomeKitManager` | 414–793 | Lists homes, rooms and accessories; reads state; writes power, brightness, colour, lock and door | Most new HomeKit code lands here or beside it |
| Plugin system (`DevicePlugin`, Govee, Scrypted, MQTT) | 73–411, 795–2180 | Merges third-party devices with HomeKit ones | Left alone |
| Camera, motion and contact managers | 2185–2990 | Snapshots; buffers motion, occupancy, doorbell and contact events | Replaced by one event recorder (item 10) |
| `MCPServer` | 2993–3542 | Tool list as a literal array, one large `switch` for dispatch | Replaced by a tool registry (groundwork) |
| UIKit and menu bar | 3546–6628 | Settings, plugin config, device list, log view | Gains a safety settings pane (item 9) |

Limits in the current code that shape the work:

- **Devices are matched by name only.** `findAccessory` takes the first accessory whose lowercased name matches, across all homes. Two devices with the same name in different rooms cannot be told apart.
- **Only the first matching service is used.** An accessory with several services, such as a fan with a light, exposes one of them.
- **Six service types are controllable:** lightbulb, switch, outlet, fan, garage door and lock. Everything else returns "No controllable service".
- **Request ids are read as integers.** `message["id"] as? Int` drops string ids, which the JSON-RPC spec allows.
- **Tool calls block on a semaphore** with a 15-second timeout, and errors come back as normal results with an `error` key instead of MCP's `isError` flag.
- **The server advertises protocol version `2024-11-05`** and the tools capability only.
- **The event buffer holds 100 entries** and covers four event types.
- **Docs and code disagree.** Error strings and `CLAUDE.md` refer to a `configure_plugin` tool, and the README lists `scrypted_set_webhook_token`; neither exists in the tool list.
- **There are no tests** and no shared Xcode scheme in the repository.

## Fork and build setup

The fork builds on the Mac with Xcode and runs from `/Applications`, where Claude Desktop and Claude Code launch its binary directly. Upstream requires macOS 14 or later and is MIT licensed, so a public fork is permitted with the licence file kept.

1. Fork `coalsi/HomeMCPBridge` on GitHub and clone the fork locally.
2. In the Xcode project, replace the upstream development team with your own and set a new bundle identifier. The project currently signs as `com.homemcp.bridge` under the upstream team.
3. Fix the keychain access group in `HomeMCPBridge.entitlements`. It names `com.coalsi.HomeMCPBridge`, which does not match the bundle identifier.
4. Add a shared scheme so the app builds from the command line, then confirm this works: `xcodebuild -scheme HomeMCPBridge -destination 'platform=macOS,variant=Mac Catalyst' build`.
5. Launch the built app once from Finder and approve the HomeKit permission prompt. A process started by an MCP client cannot show that prompt.
6. Register the fork under its own server name, for example `homekit-dev`, pointing at the built binary. Keep it separate from any installed upstream copy while developing.

Points to settle before starting:

- **Apple Developer account.** The app needs the HomeKit entitlement, which requires a provisioning profile. See the signing constraint section: this needs paid membership or a successful Personal Team test.
- **Which Mac hosts it.** HomeKit access comes from the iCloud account signed in on that Mac, and the app must be running for tools to work.
- **Test devices.** Apple's HomeKit Accessory Simulator, in Additional Tools for Xcode, provides device types you do not own, such as locks, blinds and security systems.

## Groundwork (step 0)

Groundwork changes no behaviour: the existing 14 tools return the same results afterwards, and every later item becomes a new file instead of another edit to a 6,600-line one.

- **Split the source.** Move `main.swift` into folders: `MCP/` (server, registry, JSON-RPC), `HomeKit/` (manager, one file per domain), `Plugins/`, `Events/`, `UI/`. No logic changes in this commit.
- **Tool registry.** Each tool becomes a value with a name, description, JSON schema, risk tier and async handler. The server builds `tools/list` from the registry and dispatches by lookup, replacing the literal array and the `switch`.
- **JSON-RPC fixes.** Accept string and integer request ids. Return failures with `isError: true`. Replace the semaphore pattern with async handlers and a per-tool timeout.
- **Device addressing.** Every tool that takes a device accepts `id` (the accessory UUID) or `name` with optional `room` and `home`. A name that matches more than one accessory returns the candidates instead of picking the first.
- **Service addressing.** Multi-service accessories expose each service with its own id, so a fan with a light is two controllable things.
- **Characteristic catalogue.** One table mapping characteristic and service UUIDs to readable names, formats and enum labels, including the Television, Input Source and Television Speaker types that HomeKit's public constants do not name.
- **HomeKit behind protocols.** Wrap accessory, service and characteristic access in small protocols so handlers can be unit-tested with fakes; HomeKit's own classes cannot be created in tests.
- **Tests.** An XCTest target for the registry, schema validation, addressing and the safety gate, plus a script that pipes `initialize`, `tools/list` and one call through the built binary.
- **Docs.** Rewrite `CLAUDE.md` and the README tool list from the registry so they stop drifting, and remove references to tools that do not exist.

Done when the smoke script passes, the 14 original tools behave as before against the real home, and `xcodebuild test` runs green.

## Item 1: Scenes

Scenes become readable, runnable and editable, with a diagnostic view that explains why a scene did not do what was expected. The current code has no scene support at all.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `list_scenes` | Every scene per home: id, name, built-in or user, action count, last run time | Read |
| `get_scene` | Each action in a scene: accessory, room, characteristic, target value, plus the current value and reachability | Read |
| `run_scene` | Execute a scene, then read back each target and report which actions took effect | Control, or Secure if it touches a lock, garage door or alarm |
| `create_scene` | New scene from a list of device and value pairs | Configure |
| `update_scene` | Rename; add, change or remove individual actions | Configure |
| `delete_scene` | Remove a user scene | Configure |

**HomeKit APIs.** `HMHome.actionSets`, `HMActionSet.actions` holding `HMCharacteristicWriteAction`, `executeActionSet`, `addActionSet(withName:)`, `addAction`, `removeAction`, `updateName`, `removeActionSet`.

**Design notes**

- `get_scene` is the diagnostic tool. For each action it flags an unreachable accessory, a value already at target, and a mismatch between what HomeKit believes and what was asked. A scene missing an expected device is visible at a glance.
- `run_scene` waits briefly, then re-reads each characteristic. HomeKit reports one error for the whole set, so per-action results come from the read-back.
- Built-in scenes cannot be deleted; the tool refuses with that reason.
- Scenes created in the Home app can contain actions that are not characteristic writes, such as media playback. Report these as opaque actions and never drop them during an edit.

**Done when**

- `list_scenes` returns the same scenes the Home app shows.
- `get_scene` on an existing scene lists every device in it with target and current values.
- A scene created, edited, run and deleted through the tools appears and disappears in the Home app accordingly.
- Running a scene that contains a lock is held by the safety gate.

## Item 2: TVs and media

Televisions gain power, input, remote-key and volume control. The current code does not recognise the Television service, so TVs list as type `unknown` and cannot be controlled.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `list_tvs` | TVs with room, power state, current input and reachability | Read |
| `get_tv_state` | Power, active input, available inputs, media state, volume and mute where present | Read |
| `set_tv_power` | On or off, with read-back | Control |
| `set_tv_input` | Switch input by name or identifier | Control |
| `send_tv_key` | Remote keys: arrows, select, back, exit, play/pause, info, rewind, fast-forward | Control |
| `set_tv_volume` | Step up or down, set absolute volume where supported, mute | Control |

**HomeKit APIs.** HomeKit's public Swift constants cover `Active` but not the Television family, so the catalogue from groundwork supplies the UUIDs. Take them from the HAP-NodeJS definitions and verify each one against a real TV before relying on it.

| Service or characteristic | Short UUID | Used for |
| --- | --- | --- |
| Television (service) | `D8` | Finding TVs |
| Input Source (service) | `D9` | Listing inputs |
| Television Speaker (service) | `113` | Volume and mute |
| Active | `B0` | Power |
| Active Identifier | `E7` | Current input |
| Configured Name | `E3` | Input and TV names |
| Remote Key | `E1` | Remote keys |
| Current Media State | `E0` | Playing, paused, stopped |
| Volume Selector | `EA` | Volume up and down |
| Mute | `11A` | Mute |

**Design notes**

- Start with a spike: use the generic tool from item 6 to dump every service and characteristic of one TV. This confirms that HomeKit exposes Television services to a third-party app on this Mac before any TV-specific code is written.
- Every write reads the value back and reports requested against actual. A TV that accepts the command but stays on is then a visible failure, not a silent success.
- State is what HomeKit believes. If a bridge has lost track of a TV, the tool reports the stale value; include `reachable` and the time of the last observed change (from item 10) so staleness can be spotted.
- An Apple TV added natively to the Home app may not appear as an accessory to third-party apps. TVs published through Homebridge appear as ordinary accessories.

**Done when**

- `list_tvs` shows each TV that the Home app shows as a television tile.
- Power off and on work on each TV, with read-back matching the screen.
- Input switching and at least the arrow and select keys work on one TV.
- A TV action added to a scene through `update_scene` runs with the scene.

## Item 3: Automations

Automations become listable, explainable and switchable first, with creation as a second stage. This is the largest item because HomeKit's trigger model has many event and condition types.

| Tool | Purpose | Risk tier | Stage |
| --- | --- | --- | --- |
| `list_automations` | Each automation: name, enabled, trigger summary, scenes it runs, last fire date | Read | A |
| `get_automation` | Full detail: events, conditions, end events, recurrence, attached scenes | Read | A |
| `set_automation_enabled` | Turn one on or off | Configure | A |
| `create_automation` | Time-of-day, sunrise or sunset, or device-state trigger that runs one or more scenes | Configure | B |
| `delete_automation` | Remove one | Configure | B |

**HomeKit APIs.** `HMHome.triggers`; `HMTimerTrigger` (fire date, recurrence); `HMEventTrigger` with `HMCharacteristicEvent`, `HMCharacteristicThresholdRangeEvent`, `HMCalendarEvent`, `HMSignificantTimeEvent`, `HMPresenceEvent`, `HMLocationEvent` and `HMDurationEvent`; `predicate` for conditions; `enable(_:)`, `addTrigger`, `removeTrigger`, `addActionSet`.

**Design notes**

- Stage A is read plus enable and disable. It answers "what could have turned that on" and is safe to ship early.
- Stage B limits creation to three trigger shapes: a time, a sun event with offset, and a characteristic reaching a value. Presence and location triggers are read-only.
- Conditions are `NSPredicate` objects. Render them as plain text for reading; build them only from HomeKit's own predicate helpers when creating.
- An automation runs scenes, so creating one that targets a lock, garage door or alarm goes through the safety gate at creation time.
- Automations converted to Shortcuts in the Home app may be hidden from third-party apps or appear without their actions. Report what the API returns and label gaps as such.

**Done when**

- `list_automations` matches the Home app's Automation tab for standard automations.
- Disabling and re-enabling one through the tools is reflected in the Home app.
- A time-based automation created through the tools fires and runs its scene.

## Item 4: Thermostats and climate

Thermostats move from read-only temperature to full control, and heater-coolers, humidifiers and air purifiers are added. Upstream lists thermostat control as "coming soon"; the code recognises the service but never writes to it.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `get_climate_state` | Current and target temperature, mode, current activity, humidity, thresholds, display units | Read |
| `set_climate` | Any of: mode (off, heat, cool, auto), target temperature, heating and cooling thresholds, target humidity, fan speed, swing | Control |

**HomeKit APIs.** Thermostat service: `TargetTemperature`, `TargetHeatingCooling`, `CurrentHeatingCooling`, `CoolingThreshold`, `HeatingThreshold`, `TemperatureUnits`, `CurrentRelativeHumidity`, `TargetRelativeHumidity`. Heater Cooler, Humidifier Dehumidifier and Air Purifier services: `Active`, their target-state characteristics, `RotationSpeed`, `SwingMode`.

**Design notes**

- One tool covers all four service types; it writes only the fields passed and only those the device has.
- HomeKit stores temperature in Celsius. Accept and return both, with a `unit` argument that defaults to the device's display unit.
- Validate each value against the characteristic's own minimum, maximum and step before writing, and return the nearest valid value on a step error.
- Clamp target temperatures to a configurable safe range in the safety settings, so a mistyped value cannot set 35 °C.

**Done when** mode and setpoint changes on a real thermostat or AC unit match the Home app, and an out-of-range value is refused with the valid range in the message.

## Item 5: More device types

The existing `list_devices`, `get_device_state` and `control_device` tools are extended to every common HomeKit service, so no new tools are needed here. Today six service types are controllable and anything else lists as `unknown`.

| Device type | HomeKit service | New `control_device` actions | Risk tier |
| --- | --- | --- | --- |
| Blinds, shades, windows, doors | Window Covering, Window, Door | `position` (0–100), `open`, `close`, `stop`, `tilt` | Control; Secure for Door |
| Fans | Fan (v2) | `speed`, `direction`, `oscillate` | Control |
| Lights | Lightbulb | `color_temperature` (already recognised, never written) | Control |
| Security systems | Security System | `arm_home`, `arm_away`, `arm_night`, `disarm` | Secure |
| Sprinklers and valves | Valve, Irrigation System, Faucet | `on`, `off`, `duration` | Control |
| Speakers | Speaker | `volume`, `mute` | Control |
| Sensors | Temperature, Humidity, Light, Air Quality, Smoke, Carbon Monoxide, Carbon Dioxide, Leak | read only | Read |
| Buttons | Stateless Programmable Switch | read only; presses surface as events in item 10 | Read |
| Battery | Battery | level, low-battery flag, charging state on every device that has one | Read |

**Design notes**

- Type detection moves from the hard-coded `switch` in `accessoryToDict` to the catalogue, and an accessory reports all of its services instead of the first recognised one.
- `get_device_state` returns every readable characteristic for the addressed service, using catalogue names and decoded enum labels, such as `"doorState": "closing"`.
- `list_devices` gains filters: `room`, `home`, `type`, `reachable` and `low_battery`.
- Each new action is a thin wrapper over the generic write from item 6, so validation and read-back are shared.

**Done when** each row has been exercised against a real device or the HomeKit Accessory Simulator, and no accessory in the home lists as `unknown` unless it has no standard service.

## Item 6: Generic characteristic read/write

Three tools expose any characteristic of any accessory, with validation, and every other control feature in this scope is built on them. This is the first feature to build after groundwork.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `get_accessory` | One accessory in full: every service and characteristic with current value, format, unit, range, step, valid values, and whether it is readable, writable and notifying; plus manufacturer, model, firmware and bridge | Read |
| `read_characteristic` | Fresh read of one or more characteristics from the device, not the cached value | Read |
| `write_characteristic` | Write one characteristic after validation; returns previous, requested and read-back values | Control, or Secure by characteristic type |

**HomeKit APIs.** `HMAccessory.services`, `HMService.characteristics`, `HMCharacteristic.properties`, `HMCharacteristic.metadata` (format, units, minimum, maximum, step, valid values), `readValue`, `writeValue`.

**Design notes**

- Characteristics are addressed by catalogue name, such as `Brightness`, or by UUID for vendor-specific ones.
- Validation happens before the write: writable flag, format, range, step and valid values. A refusal names the reason and the nearest valid value.
- Values are coerced, so `"true"`, `1` and `true` all work for a boolean.
- The risk tier comes from the characteristic type, not the tool. Lock target state, target door state and security system target state are always Secure, so the generic tool cannot be used to bypass the gate in item 9.
- Reads run in parallel with a per-characteristic timeout, and an unreachable accessory returns cached values labelled as cached.

**Done when** `get_accessory` on a TV, a light and a sensor returns complete, correctly named output; a write outside the valid range is refused; and a write to a lock's target state is held by the safety gate.

## Item 7: Batch control

One call changes many devices and reports each outcome, replacing a round trip per device.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `control_devices` | Apply one action to a selection: explicit ids, or a filter by room, zone, home and type; or apply a list of different device and action pairs | Control; Secure devices are skipped and listed unless confirmed |
| `get_devices_state` | State of every device in a selection in one call | Read |

**Design notes**

- Writes run in parallel with a per-device timeout. One failure does not stop the others, and the call is not atomic.
- The result lists each device with previous, requested and read-back values, then a summary count of succeeded, failed, skipped and unreachable.
- A `dry_run` flag returns the resolved selection and planned writes without sending anything.
- A filter that matches more than a configurable number of devices (default 25) requires `dry_run` first.
- Filters never select Secure devices implicitly. "Turn off everything downstairs" does not touch a lock or alarm.

**Done when** "all lights in one room off" completes in one call with per-device results, and a room containing a lock leaves the lock untouched and says so.

## Item 8: Housekeeping

Devices, rooms, zones and groups can be renamed and reorganised through tools. Pairing new accessories and removing existing ones stay out of scope: pairing needs setup codes and physical access, and removal is hard to undo.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `rename_device` | Rename an accessory or one of its services | Configure |
| `move_device` | Assign an accessory to a different room | Configure |
| `manage_room` | Create, rename or delete a room | Configure |
| `list_zones` / `manage_zone` | List zones; create, rename, delete, add or remove rooms | Read / Configure |
| `list_groups` / `manage_group` | List service groups; create, rename, delete, add or remove services | Read / Configure |

**HomeKit APIs.** `HMAccessory.updateName`, `HMService.updateName`, `HMHome.assignAccessory(_:to:)`, `addRoom(withName:)`, `removeRoom`, `HMRoom.updateName`, `HMHome.zones`, `addZone`, `HMZone.addRoom`, `HMHome.serviceGroups`, `addServiceGroup`, `HMServiceGroup.addService`.

**Design notes**

- Renames change what Siri and existing name-based references resolve to. The result returns old and new names, and tools elsewhere prefer ids for this reason.
- Deleting a room moves its accessories to the home's default room; the tool states how many will move and requires `dry_run` first when the room is not empty.
- Every Configure change is written to the change log from item 9 with enough detail to reverse it by hand.

**Done when** a rename, a room move and a zone edit made through the tools each appear in the Home app, and deleting a non-empty room without a dry run is refused.

## Item 9: Record of changes

Revised twice on 6 December 2026. The server adds no restrictions of its own: no allowlist, no modes, no separate tool for locks, no rate limit. What a device accepts is decided by HomeKit, and what an assistant may call is decided in the MCP client's per-tool permissions (the server is meant to be installed as a Claude Desktop extension). The earlier designs, an in-app safety gate and then a `control_secure_device` tool, were built and removed.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `get_change_log` | Every write the server has made or that failed: time, tool, device, characteristic, old and new value, result | Read |

**Design notes**

- **No device is special.** `control_device` locks, unlocks, opens, closes, arms and disarms; `write_characteristic`, batches and scenes treat a lock like a lamp. Wherever this document says an action is held by the safety gate, skipped or refused because it is Secure, that no longer applies.
- **Validation is not a restriction.** Values are still checked against the device's own format, range, step and valid values before writing, and read back afterwards.
- **Annotations.** `tools/list` marks each tool read-only or not from its risk tier, so a client can sort them. `get_accessory` still labels lock, garage door, door and alarm characteristics with `writeTier: secure`, as information.
- **Change log.** Append-only JSON Lines file in Application Support (`AppleHomeMCP/changes.jsonl`), rotated by size.
- **No interface.** HomeKit exists on the Mac only for Catalyst apps and serves device reads and writes only to an app in the foreground state, so the process keeps one fully transparent, click-through window and runs as an accessory app (no Dock icon). See `App/HeadlessWindow.swift`.

**Done when** every write appears in `get_change_log`, and `control_device` locks and unlocks a real lock.

**Status.** Built and checked read-only against the real home. Not yet done: a real lock or unlock (needs a hand test) and packaging as a Claude Desktop extension.

## Item 10: Event delivery and history

One recorder captures every state change in the home to a local database, and tools query it by device, room, type and time. Today two separate managers buffer the last 100 motion, occupancy, doorbell and contact events in memory, and only after `subscribe_events` is called.

| Tool | Purpose | Risk tier |
| --- | --- | --- |
| `get_events` | Events filtered by device, room, type, characteristic and time range, newest first, with paging | Read |
| `get_device_history` | One device's changes over a period: each characteristic's values with timestamps, plus count, minimum, maximum and last value for numeric ones | Read |
| `get_recorder_status` | Whether recording is running, since when, database size, retention, and gaps in coverage | Read |

**HomeKit APIs.** `HMCharacteristic.enableNotification` on every notifying characteristic; `HMAccessoryDelegate` for value and reachability updates; `HMHomeDelegate` for accessories, rooms, scenes and automations being added, removed or changed; `HMActionSet.lastExecutionDate` and `HMTrigger.lastFireDate` for scene and automation runs.

**Design notes**

- **Storage.** SQLite through the system library, so no new dependency. One table of events: time, home, room, accessory id, service, characteristic, old value, new value, source. Default retention 30 days, configurable.
- **Source tagging.** HomeKit does not say who caused a change. The recorder marks writes made by this server as `self` and everything else as `external`, which separates assistant actions from Home app, Siri and automation activity.
- **Noise control.** Chatty characteristics such as power draw are throttled per characteristic, with the interval configurable.
- **Coverage is honest.** Events arrive only while the app runs. The recorder logs its own start and stop times, and query results state any gap inside the requested range.
- **Push delivery.** Polling `get_events` is the baseline because it works in every MCP client. MCP resource subscriptions are added as an optional second path. MCPPost was removed with the interface on 6 December 2026.
- **Compatibility.** `subscribe_events`, `get_pending_events`, `list_motion_sensors` and `get_motion_state` stay as thin wrappers over the recorder.

**Done when** toggling a light in the Home app appears in `get_events` within seconds tagged `external`; the same change through a tool is tagged `self`; history survives an app restart; and a query spanning a period when the app was closed reports the gap.

## Risks and open decisions

Four assumptions about what HomeKit exposes to a third-party app are unverified, and each is tested by a short spike before the feature that depends on it.

| Risk | Affects | How to check early |
| --- | --- | --- |
| Television services may not be visible to third-party apps, or only partly | Item 2 | Dump one TV with `get_accessory` as soon as item 6 works |
| Natively added Apple TVs and HomePods may not appear as accessories | Item 2 | Compare `list_devices` with the Home app |
| Scenes with non-characteristic actions, and automations converted to Shortcuts, may be hidden or incomplete | Items 1, 3 | List scenes and automations and compare with the Home app |
| The HomeKit entitlement may not sign, or may expire quickly, on a free developer team | Everything | Build and launch the unmodified upstream code under your own team first |
| Mac Catalyst may lack an API that iOS has | Items 1, 3, 8 | Compile a file that references each API listed in this document during groundwork |
| Splitting the source makes later upstream changes hard to merge | Maintenance | Accept it; upstream has 14 commits and merges can be done by hand |
| State reported by a bridge can be stale | Items 1, 2, 7 | Read back after every write and surface reachability and last-change time |

Decisions to make before step 0:

- [x] Fork name: AppleHomeMCP, bundle identifier `com.swiftj.AppleHomeMCP`. Still open: whether the repository is public from the start
- [x] Signing route: A. The free Personal Team build was granted HomeKit on 6 December 2026
- [x] Govee and Scrypted plugins removed
- [x] No restrictions beyond HomeKit's own: locks, garage doors and alarms are controlled like any device, and permissions are left to the MCP client (item 9)
- [x] No interface: a pure MCP server, to be installed as a Claude Desktop extension. The settings window, menu bar item and MCPPost are removed
- [ ] Event retention period
- [x] Packaging as a Claude Desktop extension: `scripts/package-extension.py` (see "Claude Desktop extension" under the findings). The signing limit stands: a free Personal Team profile expires after 7 days and covers only this Mac
- [ ] Whether to offer the finished work back to upstream as pull requests

## Findings from groundwork

Recorded on 6 December 2026 while doing step 0. They correct or sharpen the sections above.

**Signing and launch**

- Route A works: Xcode issued a Personal Team profile with the HomeKit entitlement for the Mac Catalyst target. The profile expires after 7 days.
- macOS holds the launching process responsible for HomeKit access. Started by a shell or an MCP client, the app was killed on its first HomeKit call even when correctly signed. The app now re-executes itself with responsibility disclaimed (`App/LaunchResponsibility.swift`), using two system-private functions.

**HomeKit API check on Mac Catalyst** (compiled at the 17.0 deployment target; runtime behaviour not checked)

- Every HomeKit API named in this document compiles on Mac Catalyst.
- Item 2's premise is out of date: HomeKit names the Television family (`HMServiceTypeTelevision`, `HMServiceTypeInputSource`, Active Identifier, Remote Key, Configured Name, Volume Selector and others) from Mac Catalyst 18.0. At the current 17.0 target they need an availability guard, so the catalogue keeps its own UUID strings.
- There is no separate Television Speaker type: it shares UUID `113` with Speaker. A TV's speaker has to be recognised by its link to a Television service.
- `HMTrigger.lastFireDate` is deprecated as "No longer supported" with no replacement. Treat last fire date in items 3 and 10 as possibly missing.
- For item 3 stage B, create time triggers with `HMTimerTrigger(name:fireDate:recurrence:)` or `HMEventTrigger` with `HMCalendarEvent`; the time-zone initialiser is deprecated.
- "Fan (v2)" in item 5 is `HMServiceTypeVentilationFan` (UUID `B7`); `HMServiceTypeFan` is the original fan (UUID `40`).
- A bridged accessory has no property pointing to its bridge; only the bridge lists its bridged accessories (item 6).
- Manufacturer, model and firmware come from `HMAccessory` properties; the matching characteristic constants are deprecated.

**Upstream bugs found**

- `lock` and `unlock` in `control_device` never worked: the code writes to UUID `20` (Manufacturer) where Lock Target State is `1E`. Left unfixed on purpose until the safety gate (item 9) exists. Reading lock state used the wrong UUID as well and is fixed.

**The real home, as the tools see it**

- 8 device names are shared by more than one accessory, so name-only addressing was picking the wrong device for those.
- 26 of 56 accessories list as type `unknown` (item 5), and one accessory has more than one controllable service.

**Changes to the groundwork plan**

- Unit tests run with `swift test` against `AppleHomeMCP/Core` (through `Package.swift`), not an XCTest target in the Xcode project, because a test host app cannot launch unsigned.
- Tool calls are handled concurrently, so replies can arrive out of order; each carries its request id.

### Scenes (item 1), 6 December 2026

- The six scene tools are built. Checked against the real home without changing anything: `list_scenes` returns 20 scenes (16 user, 4 built-in), `get_scene` describes all of them (56 actions, each with target and fresh current value), and `create_scene` and `update_scene` dry runs validate and plan correctly.
- 10 of the 20 scenes report no actions at all. Compare them with the Home app: they are either empty there too, or hold actions HomeKit does not hand to third-party apps (the risk listed for items 1 and 3).
- No opaque (non-characteristic) action was seen in this home, so that path is covered by unit tests only.

### TVs (item 2), 6 December 2026

- The six TV tools are built. Checked against the real home without changing anything: `list_tvs` finds both televisions (Samsung, paired directly, not bridged) and `get_tv_state` reads power, speaker volume, mute and the remote keys.
- Neither TV publishes an Input Source service, and `ActiveIdentifier` reads 0. `set_tv_input` therefore refuses on them ("has no selectable inputs"); input switching is covered by unit tests only until a TV with inputs is available.
- Both speakers report `VolumeControlType` absolute with writable `Volume`, `VolumeSelector` and `Mute`, so all five volume actions should apply.
- Neither TV has `CurrentMediaState`; `get_tv_state` leaves `mediaState` out when it is absent.
- Some characteristics on each TV do not answer a fresh read (5 on one, 1 on the other); `get_tv_state` then reports `values: cached` and the count.
- One TV also carries a Lightbulb and a Switch (art brightness and art mode). `list_devices` now reports any accessory with a Television service as type `tv`.
- The time of the last observed change (design note above) waits for item 10.

### Batch control (item 7), 6 December 2026

- `control_devices` and `get_devices_state` are built on `Core/Batch`. Checked against the real home without changing anything: `get_devices_state` reads the 7 lights fresh in one call, a room filter and explicit ids work, and an id that does not resolve is listed under `failed` while the rest are read.
- `control_devices` dry runs plan correctly: "lights in one room off" resolves to that room's lights; a room filter without a type plans the devices that can be switched and counts the rest as `ignored`; brightness 250 is refused per device by the device's own range.
- Zones come from the Home app's zones (`HMHome.zones`). This home's zones were not exercised beyond the "zone not found" refusal.
- The two design notes above about Secure devices and the 25-device limit no longer apply (decision of 6 December 2026): filters select locks and alarms like anything else, though the named actions (`on`, `off`, `brightness`) only apply where the device has those characteristics.
- Each write a batch sends is one change-log entry; devices that failed, were unreachable or were skipped get one entry each.

### Climate (item 4), 6 December 2026

- `get_climate_state` and `set_climate` are built on `Core/Climate`. Checked against the real thermostat without changing anything: state reads fresh (mode, activity, current and target temperature in both units, thresholds, humidity, display units), and with no device given the tool returns every climate device.
- `set_climate` dry runs plan correctly: 70 °F becomes 21.1 °C on the device's 0.1 step; a number with no unit is read in the device's display unit (Fahrenheit here); 150 °C is refused with the device's range (7.2 to 25.4 °C); `humidify` is refused on a thermostat with its valid modes; `fan_speed` is listed as missing because the thermostat has no fan control.
- The safe-range clamp in the design notes above was dropped (decision of 6 December 2026): the device's own range is the only limit.
- Only a thermostat exists in this home, so heater-coolers, humidifiers and air purifiers are covered by unit tests only.

### More device types (item 5), 6 December 2026

- One action table (`BatchActionTable`) now serves `control_device` and `control_devices`: on, off, toggle, brightness, color, color_temperature, lock, unlock, open, close, position, stop, tilt, speed, direction, oscillate, arm_home, arm_away, arm_night, disarm, duration, volume, mute, unmute, and the raw `characteristic` action. `control_device` is the batch core applied to one device; the upstream control code in `HomeKitManager` and the separate `SecurityActions` are gone.
- `list_devices` takes its types from the catalogue, lists every user-facing service with the actions it accepts, reports battery, and filters by room, home, type, reachable and low_battery. `get_device_state` returns every readable value by name with enums decoded.
- Checked against the real home without changing anything: the lock, 8 window coverings, 2 security systems, 5 sensors, the thermostat and both TVs are typed correctly (they were 20 `unknown` before). 7 accessories remain `unknown`: bridges and a vacuum that publish no standard service. Three devices report a battery. Dry runs plan "lock every lock", "all blinds to 50" and "arm night" correctly.
- The catalogue now names the Apple services seen here that it lacked (camera recording and operating mode, Wi-Fi transport, firmware update, diagnostics, runtime information, asset update, metrics) and `NightVision`. The remaining unnamed services and characteristics are vendor-private (Aqara, ecobee) and are left out of `get_device_state` unless asked for by service.
- This home has no fan v2, valve, irrigation system, door, window or garage door, so those actions are covered by unit tests only. Button presses wait for item 10.
- The `control_device` result changed shape: it is now the device entry with a `writes` list (previous, requested, read-back, confirmed) rather than `newState`.

### Event history (item 10), 6 December 2026

- `HomeRecorder` records every change HomeKit reports into `events.sqlite` (30-day retention): characteristic changes with old and new values, reachability, accessories added and removed, and scene and automation runs (found by comparing last-run dates once a minute, so those can be up to a minute late). `get_events`, `get_device_history` and `get_recorder_status` read it.
- Checked against the real home without changing anything: on start it watches 537 characteristics; an occupancy sensor changing was captured within a 4-minute watch, tagged `external`, with decoded old and new values; the heartbeat advances; a second copy of the app started alongside reports that it only reads.
- This server's own writes are recorded at the moment they are made, tagged `self`, because HomeKit does not reliably report an app's writes back to it. No own write has been made yet, so the `self` tag is covered by unit tests only.
- Recording starts with the app, not with `subscribe_events`. The two in-memory managers are gone; `list_motion_sensors` (now also contact sensors), `get_motion_state`, `subscribe_events` and `get_pending_events` remain as wrappers. `get_pending_events` with `clear` hides earlier events for the rest of that run only.
- Not done: MCP resource subscriptions (push). Retention is fixed at 30 days and the throttle intervals at their defaults (60 seconds for temperature, humidity, light level, air quality and Eve energy readings); neither is configurable through a tool yet.
- Events exist only while a client has the server running. With Claude Desktop that means while Claude Desktop is open; the gaps are reported.

### Automations (item 3), 6 December 2026

- `list_automations`, `get_automation`, `set_automation_enabled`, `create_automation` and `delete_automation` are built on `AutomationAccess` (`Core/Automations`) and `HomeKit/HomeKitAutomationAdapters.swift`. 39 tools in all.
- Read against the real home: 13 automations listed, with enabled state, trigger text and scenes. Characteristic events decode by name and label ("When Front Door LockCurrentState becomes unsecured"); presence events read as text ("the last person leaves home"); a duration end event shows its seconds.
- Gap, as the roadmap predicted: 8 of the 13 come back from HomeKit with no trigger events, and several with a trigger-owned scene of 0 actions. These are reported as "No trigger events reported by HomeKit" and, where there are no actions at all, with a note that the automation may be a shortcut. Not compared with the Home app's Automation tab yet.
- `create_automation` makes an `HMEventTrigger` with one event (time of day, sunrise or sunset with an offset of up to 720 minutes, or a notifying characteristic reaching a value), optional weekdays, and one or more existing scenes. Everything is validated first; if a scene cannot be attached the new trigger is removed again; if it cannot be enabled (no home hub) the result says so. Dry runs of all three shapes were checked on the real home. Nothing was created, enabled, disabled or deleted there.
- Not built: presence and location triggers, device-value conditions, automations with their own actions instead of scenes, and changing an existing automation's trigger (delete and create again). Time conditions, turn-off times and editing were added on 7 December; see "Automation editing".
- The roadmap's "safety gate at creation time" is not built, by the no-restrictions decision. Changes are in the change log.

### Housekeeping (item 8), 6 December 2026

- `rename_device`, `move_device`, `manage_room`, `list_zones`, `manage_zone`, `list_groups` and `manage_group` are built on `Housekeeping` (`Core/Housekeeping`) and `HomeKit/HomeKitHousekeepingAdapters.swift`. 46 tools in all.
- Every change is planned first, so a dry run and the real call share validation, and the plan's wording (old and new names, the room an accessory left, the accessories a deleted room held, the members of a deleted zone or group) is what goes into the change log.
- Deleting a non-empty room is not refused and needs no dry run first, by the no-restrictions decision; this replaces the item's design note and its "done when" clause. The result, and a dry run, state how many accessories move to the default room, which ones, and which zones lose the room.
- Read against the real home: one zone (Main Level, 3 rooms) and no service groups. Dry runs of a rename, a move, a room create, a room delete (13 accessories would move), a zone create and a group create returned the right plans. Nothing was renamed, moved, created or deleted there.
- Not built: renaming a home, and pairing or removing accessories (out of scope).

### Claude Desktop extension, 6 December 2026

- `scripts/package-extension.py` makes a signed Release build, copies the app and `extension/manifest.json` into `build/extension`, fills in the manifest's version and its 46 tools from the app's own `tools/list`, and packs `dist/AppleHomeMCP.mcpb` with `@anthropic-ai/mcpb` 2.1.2 (manifest version 0.3, server type `binary`, macOS only). The bundle is 6 files, 1.6 MB.
- The app bundle has no symlinks, so it survives the zip: the script unpacks the result and checks the code signature and the executable bit. The unpacked copy also passed `scripts/smoke.py`, including the fresh device read, from a path outside DerivedData.
- Not done: installing it in Claude Desktop (a hand test, below). Unknown until then: whether macOS asks for HomeKit permission again for the copy under Claude's extensions folder, and whether Claude Desktop's launch keeps the app's foreground state that HomeKit needs.
- Limits: the bundle carries a development-signed app, so it runs only on this Mac and for the 7 days the Personal Team profile lasts; a paid Developer ID would lift both. The bundle is not signed with `mcpb sign`.

### First use from Claude Desktop, 6 December 2026

- The extension was installed in Claude Desktop and its 46 tools used from a chat. Listings and a fresh device read worked, so Claude Desktop's launch keeps the foreground state HomeKit needs.
- First real changes made through the tools, all successful: `manage_room` delete (5 empty rooms), `move_device` (2), `rename_device` (14 accessories and their services), `manage_zone` add_rooms and create, `delete_automation` (4). None has been compared with the Home app yet.
- Finding: renaming an accessory leaves its services with the old name, and the Home app shows the service name. `rename_device` now renames the services that carry the accessory's old name along with it (`servicesRenamed` in the result); a service named on its own is still renamed alone.
- Finding: an automation whose trigger device has been removed comes back with no events and can never fire, while a shortcut automation keeps its events and shows no actions ("When The Last Person Leaves Home"). So "no events, plain actions" means dead; "no events, no actions" is still ambiguous.

### Automation editing, 7 December 2026

- `update_automation` changes an existing automation in place: rename, the time after which its actions are undone (`end_after_seconds`, the Home app's "Turn off after"), the days it runs, a time condition, and scenes added or removed. The trigger is never changed. 47 tools in all.
- `create_automation` takes the same `condition` and `end_after_seconds`. A condition is "night", "day", or a window with `after` and/or `before`, each sunrise, sunset or HH:MM; a window whose start is later than its end runs past midnight (built as "after start or before end", otherwise "after start and before end"; sunrise counts as 06:00 and sunset as 18:00 for that decision only).
- Setting a condition replaces every condition the automation had, because HomeKit hands existing conditions back only as a predicate. The old text is returned and logged.
- Checked: unit tests and dry runs on the real home (the doorbell automation: rename, 120 s to 180 s, night only). Nothing was changed there by these checks.
- Applied to the real doorbell automation ("When Motion Detected in Entrance 4", made in the Home app): `end_after_seconds` 180 was accepted and reads back. The night condition was refused by HomeKit with "Request not handled." three ways: the "after sunset or before sunrise" compound, the sunset-to-sunrise "between" predicate, and the same with a zero offset. Two sun events or two clock times now use the "between" predicates. Not known: whether `updatePredicate` is refused for every existing automation or only ones the Home app made, and whether a condition given at creation is accepted.
- Worked instead: `create_automation` with the condition given at creation. A new scene "Front Door Light On" and a new automation "Doorbell Motion Light" (doorbell motion, night, 180 s) were accepted and read back as `sunset <= now() OR sunrise > now()` with a 180 s end event; the old automation was then deleted. This matches the HomeClaw project's report that HomeKit rejects adding a sun condition to a saved trigger and accepts one built with it.
- "Request not handled." may also depend on the process, not only the change: a copy of the server started from a shell was refused when deleting the old Home-app automation, and the copy Claude Desktop runs deleted it straight away. The same shell-started copy had just created a scene and an automation. Other projects (iMCP issue 317) tie this text to the app not being active. Not yet narrowed down; worth retrying the night `update_automation` from Claude Desktop.
- Not verified: that HomeKit undoes a regular scene at the end of the time, the way it does for actions the Home app attaches to the automation itself; and that the night condition behaves as the Home app's "At night".

### Presence, value conditions and trigger editing, 7 December 2026

Done after comparing with the HomeClaw project (omarshahine/HomeClaw).

- `create_automation` takes a `presence` trigger (`event`: arrives, leaves, first_arrives, last_leaves; `who`: anyone or me) and conditions on device values (`condition.devices`: device, characteristic, comparison, value), alone or with a time window (`after`/`before`, or `time`: night or day). Everything given must hold; the parts are joined with AND.
- `update_automation` takes a `trigger`, which replaces every event that starts the automation (`HMEventTrigger.updateEvents`), and `recreate`. With `recreate` a replacement is built first under the name "<name> (replacement)", switched off; then the original is deleted, and the replacement is renamed and given the original's enabled state. If building or deleting fails, the replacement and any scene made for it are removed. The automation's own actions are copied into a new scene named after it. The id changes (`previousId` in the result).
- Recreating refuses, before touching anything, when it cannot copy something: existing conditions (HomeKit only hands them back as text, so `condition` must be given, or "none"), a trigger that is not one time, sun or device-value event (give `trigger`), an end event that is not a time, and actions that are not device values.
- A timer automation can only be changed with `recreate` and a `trigger`; it becomes an event automation.
- `list_devices` with type `camera` found nothing: HomeKit does not hand third-party apps the camera stream service. An accessory with a camera profile now counts as a camera and carries `camera: true`; its `type` is still decided by precedence (the Aqara camera and the doorbell stay `security_system`).
- Checked: unit tests (364), and dry runs on the real home: a presence automation with a night and lock-state condition, a recreate of "Entrance Front Door Unlocks" (five own actions into a scene), a trigger change. Nothing was changed there.
- Not verified on a real home: creating a presence automation (it may need location access), a device-value condition, an in-place trigger change, and a recreate.

### Compared with HomeClaw, 7 December 2026

omarshahine/HomeClaw is the closest project: a Mac Catalyst app with a CLI, a Node MCP wrapper and a menu bar item. What it has that this fork does not, after the work above:

- Mac App Store and TestFlight distribution. Ours is signed with a free Personal Team: one Mac, 7 days. Needs a paid developer account (a signing decision).
- Webhooks that push events to an HTTP endpoint. Ours has `subscribe_events` and `get_pending_events`, which the client polls.
- A device map with semantic types and aliases, and search.
- Planning the replacement of a dead accessory across scenes and automations.
- Removing an accessory, "Display As", bulk room assignment; the owning bridge and Matter node id per accessory.
- A list of the only devices the assistant may see. Left out on purpose: no restrictions of our own.

What this fork has that HomeClaw does not describe: camera snapshots, TV control, batch control, climate tools, security system actions, generic characteristic access, a SQLite event history with per-device history, and a change log.

### Hand tests saved for the end

Nothing below has been run against a real device; John asked to do them together once all code is written.

- `write_characteristic` and `control_device` on an ordinary device (previous, requested and read-back values).
- `control_device` `lock` and `unlock` on the front door; `arm_*` and `disarm` on a security system.
- `run_scene` on a real scene; create, edit, run and delete a scene and watch it appear and disappear in the Home app.
- `set_tv_power` off and on for each TV; `send_tv_key` arrows and select; `set_tv_volume` up, down, set, mute and unmute; a TV action added to a scene with `update_scene`.
- `control_devices`: all lights in one room off and on in one call, with per-device read-back; a list of different device and action pairs; one unreachable device in the selection.
- `set_climate` on the thermostat: a setpoint change and a mode change, compared with the Home app.
- `control_device` through the new path: a light on, off, toggle and brightness; a blind `position`, `open`, `close`; `lock` and `unlock`; an alarm `arm_night` and `disarm`; `control_devices` with `lock` on the lock filter.
- Event history: toggle a light in the Home app and see it in `get_events` as `external`; the same through `control_device` as `self` and not duplicated; run a scene from the Home app and see `scene_run` within a minute; quit and reopen the client and see the gap reported.
- Automations: compare `list_automations` with the Home app's Automation tab; disable and re-enable one with `set_automation_enabled`; create a time automation a few minutes ahead and see it fire and run its scene; create a characteristic one (a sensor or the lock) and trigger it; delete both with `delete_automation`.
- Housekeeping: rename a device and one service with `rename_device` and rename them back; move a device to another room and back with `move_device`; create, rename and delete a test room with `manage_room`, including deleting it while it holds one device; create a test zone, add and remove a room, delete it with `manage_zone`; the same for a group with `manage_group`. Each should show in the Home app and in `get_change_log`.
- Extension: run `scripts/package-extension.py`, install `dist/AppleHomeMCP.mcpb` in Claude Desktop (Settings, Extensions), check that the 46 tools appear, that `list_devices` and a fresh `get_device_state` work from a chat, and that the per-tool permissions behave as wanted.
- Automation editing: with `update_automation`, change a turn-off time and see the light go off after it; set `condition` to night and see it not fire by day; create an automation with `end_after_seconds` that runs a scene and see whether the scene is undone at the end.
- Presence, conditions and recreate: create a `presence` automation (last_leaves) and see it in the Home app; create one with a device-value condition and check it only runs when the value holds; change a test automation's trigger in place; `recreate` a test automation that has its own actions and check the new scene, the name and the enabled state; `list_devices` with type `camera`.
- No stray window in Mission Control or Cmd-Tab while a client has the server running; reads still work after sleep and screen lock.
- First launch from Finder still shows the HomeKit permission prompt.

## Kickoff prompt for Claude Code

This prompt starts step 0 in the cloned fork. Save this document as `docs/SCOPE.md` in the repository first so Claude Code can read it; each later step uses the same prompt with the step name changed.

```text
You are working in my fork of HomeMCPBridge, a Mac Catalyst app that exposes
Apple HomeKit over MCP on stdio. Read CLAUDE.md, docs/SCOPE.md and
HomeMCPBridge/main.swift before changing anything.

Task: the "Groundwork (step 0)" section of docs/SCOPE.md, and nothing beyond it.

Rules:
- No behaviour change. The 14 existing tools must return the same results.
- First commit only moves code out of main.swift into folders. Logic changes
  come in later commits, one concern per commit.
- Build with:
  xcodebuild -scheme HomeMCPBridge \
    -destination 'platform=macOS,variant=Mac Catalyst' build
  and run it after every commit. Fix warnings you introduce.
- Add the XCTest target and the stdio smoke script described in the scope.
  Run both before you report a step as done.
- Do not call any tool that writes to a real device while testing. Use the
  fakes behind the HomeKit protocols, or ask me to test by hand.
- Never touch signing settings, the bundle identifier or entitlements without
  asking me first.
- If a HomeKit API named in the scope does not compile on Mac Catalyst, stop
  and tell me which one, with the compiler error.

When finished, give me: the commits you made, the output of the build and
test runs, and anything in the scope you found to be wrong or unclear.
```

For steps 1 to 10, replace the task line with the section name, for example `the "Item 6: Generic characteristic read/write" section`, and keep the rules. Each section's "Done when" list is the acceptance test to run by hand against the real home before moving on.
