#!/usr/bin/env python3
"""Stdio smoke test for a signed AppleHomeMCP build.

Pipes initialize, tools/list and read-only tool calls through the app binary
and checks the replies. It never calls a tool that writes to a device.

Usage: scripts/smoke.py [path/to/AppleHomeMCP.app]
With no argument, the newest Debug build in Xcode's DerivedData is used.
"""
import glob, json, os, subprocess, sys, threading

EXPECTED_TOOLS = {
    "list_devices", "list_rooms", "get_device_state", "control_device", "list_homes",
    "get_accessory", "read_characteristic", "write_characteristic",
    "list_cameras", "capture_snapshot",
    "list_motion_sensors", "get_motion_state", "subscribe_events", "get_pending_events",
}
READ_ONLY_CALLS = ["list_homes", "list_rooms", "list_devices", "list_cameras", "list_motion_sensors"]
TIMEOUT = 45  # the server only starts once HomeKit has delivered its homes


def find_app():
    pattern = os.path.expanduser(
        "~/Library/Developer/Xcode/DerivedData/AppleHomeMCP-*/Build/Products/Debug-maccatalyst/AppleHomeMCP.app")
    apps = sorted(glob.glob(pattern), key=os.path.getmtime, reverse=True)
    if not apps:
        sys.exit("No build found. Build in Xcode first, or pass the .app path.")
    return apps[0]


def main():
    app = sys.argv[1] if len(sys.argv) > 1 else find_app()
    binary = os.path.join(app, "Contents", "MacOS", "AppleHomeMCP")
    proc = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE,
                            stderr=subprocess.DEVNULL, text=True)
    timer = threading.Timer(TIMEOUT * (len(READ_ONLY_CALLS) + 2), proc.kill)
    timer.start()
    failures = []

    def rpc(msg_id, method, params=None):
        msg = {"jsonrpc": "2.0", "id": msg_id, "method": method}
        if params is not None:
            msg["params"] = params
        proc.stdin.write(json.dumps(msg) + "\n")
        proc.stdin.flush()
        line = proc.stdout.readline()
        if not line:
            sys.exit(f"FAIL: no reply to {method} (exit code {proc.poll()}). "
                     "An unsigned build, or one without HomeKit permission, aborts on its first HomeKit call.")
        reply = json.loads(line)
        if reply.get("id") != msg_id:
            failures.append(f"{method}: reply id {reply.get('id')!r}, expected {msg_id!r}")
        return reply

    try:
        init = rpc(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                                     "clientInfo": {"name": "smoke", "version": "0"}})
        info = init.get("result", {}).get("serverInfo", {})
        print(f"initialize: {info.get('name')} {info.get('version')}, "
              f"protocol {init.get('result', {}).get('protocolVersion')}")

        tools = {t["name"] for t in rpc(2, "tools/list").get("result", {}).get("tools", [])}
        print(f"tools/list: {len(tools)} tools")
        if tools != EXPECTED_TOOLS:
            failures.append(f"tools/list: missing {sorted(EXPECTED_TOOLS - tools)}, "
                            f"unexpected {sorted(tools - EXPECTED_TOOLS)}")

        for i, name in enumerate(READ_ONLY_CALLS, start=3):
            reply = rpc(i, "tools/call", {"name": name, "arguments": {}})
            try:
                payload = json.loads(reply["result"]["content"][0]["text"])
            except (KeyError, IndexError, ValueError) as e:
                failures.append(f"{name}: malformed result ({e})")
                continue
            if "error" in payload:
                failures.append(f"{name}: {payload['error']}")
            print(f"{name}: count={payload.get('count')}")
    finally:
        timer.cancel()
        proc.kill()

    if failures:
        print("\nFAIL")
        for f in failures:
            print("  " + f)
        sys.exit(1)
    print("\nPASS")


if __name__ == "__main__":
    main()
