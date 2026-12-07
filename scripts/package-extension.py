#!/usr/bin/env python3
"""Builds the Claude Desktop extension, dist/AppleHomeMCP.mcpb.

Usage: scripts/package-extension.py [--skip-build] [path/to/AppleHomeMCP.app]

Steps: a signed Release build (unless --skip-build or an .app path is given), a
copy of the app and extension/manifest.json into build/extension, the manifest's
tool list filled in from the app's own tools/list, `mcpb pack`, and a check that
the app inside the packed bundle still has a valid signature. The bundle's version
is the app's major.minor plus the git commit count, so commit before packaging a
change you want Claude Desktop to offer as an update.

The app must be signed with a profile that carries the HomeKit entitlement, so
the bundle only runs on Macs that profile covers. With a free Personal Team that
is this Mac, for the 7 days the profile lasts: rebuild and reinstall after that.
Calls no tool: only initialize and tools/list are sent to the app.
"""
import json, os, plistlib, re, shutil, subprocess, sys, tempfile, zipfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
STAGE = os.path.join(ROOT, "build", "extension")
OUTPUT = os.path.join(ROOT, "dist", "AppleHomeMCP.mcpb")
XCODEBUILD = ["xcodebuild", "-scheme", "AppleHomeMCP", "-configuration", "Release",
              "-destination", "platform=macOS,variant=Mac Catalyst"]
MCPB = ["npx", "--yes", "@anthropic-ai/mcpb@2"]


def redact(text):
    """Team ids are ten capital letters and digits; keep them out of the output."""
    return re.sub(r"\b[A-Z0-9]{10}\b", "XXXXXXXXXX", text)


def run(command, **options):
    result = subprocess.run(command, capture_output=True, text=True, **options)
    if result.returncode != 0:
        sys.exit(redact(f"FAILED: {' '.join(command[:3])} ...\n{(result.stdout + result.stderr)[-3000:]}"))
    return result.stdout


def build():
    print("Building Release (signed)...", flush=True)
    run(XCODEBUILD + ["-allowProvisioningUpdates", "build"], cwd=ROOT)
    settings = run(XCODEBUILD + ["-showBuildSettings"], cwd=ROOT)
    directory = re.search(r"^\s*BUILT_PRODUCTS_DIR = (.+)$", settings, re.M).group(1).strip()
    return os.path.join(directory, "AppleHomeMCP.app")


def tools(binary):
    """The registry as the app reports it over MCP."""
    proc = subprocess.Popen([binary], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL, text=True)
    try:
        def ask(identifier, method, params):
            proc.stdin.write(json.dumps({"jsonrpc": "2.0", "id": identifier, "method": method, "params": params}) + "\n")
            proc.stdin.flush()
            return json.loads(proc.stdout.readline())["result"]
        ask(1, "initialize", {"protocolVersion": "2024-11-05", "capabilities": {},
                              "clientInfo": {"name": "package-extension", "version": "1"}})
        return [{"name": tool["name"], "description": tool["description"]} for tool in ask(2, "tools/list", {})["tools"]]
    finally:
        proc.stdin.close()
        proc.wait(timeout=30)


def main():
    arguments = [a for a in sys.argv[1:] if a != "--skip-build"]
    if arguments:
        app = os.path.abspath(arguments[0])
    elif "--skip-build" in sys.argv:
        settings = run(XCODEBUILD + ["-showBuildSettings"], cwd=ROOT)
        app = os.path.join(re.search(r"^\s*BUILT_PRODUCTS_DIR = (.+)$", settings, re.M).group(1).strip(), "AppleHomeMCP.app")
    else:
        app = build()
    if not os.path.isdir(app):
        sys.exit(f"No app at {app}")
    run(["codesign", "--verify", "--deep", "--strict", app])
    if not os.path.exists(os.path.join(app, "Contents", "embedded.provisionprofile")):
        sys.exit("The app has no provisioning profile, so it cannot use HomeKit. Build it signed.")

    shutil.rmtree(STAGE, ignore_errors=True)
    os.makedirs(os.path.join(STAGE, "server"))
    staged = os.path.join(STAGE, "server", "AppleHomeMCP.app")
    # ditto keeps everything a code signature covers.
    run(["ditto", app, staged])

    manifest = json.load(open(os.path.join(ROOT, "extension", "manifest.json")))
    with open(os.path.join(app, "Contents", "Info.plist"), "rb") as handle:
        version = plistlib.load(handle).get("CFBundleShortVersionString", "1.0")
    # Claude Desktop offers an update only when the version is higher than the one
    # installed, so the patch number is the commit count: every commit makes a new version.
    commits = run(["git", "rev-list", "--count", "HEAD"], cwd=ROOT).strip()
    manifest["version"] = ".".join((version.split(".") + ["0"])[:2] + [commits])
    manifest["tools"] = tools(os.path.join(staged, "Contents", "MacOS", "AppleHomeMCP"))
    if not manifest["tools"]:
        sys.exit("The app reported no tools.")
    json.dump(manifest, open(os.path.join(STAGE, "manifest.json"), "w"), indent=2)

    os.makedirs(os.path.dirname(OUTPUT), exist_ok=True)
    if os.path.exists(OUTPUT):
        os.remove(OUTPUT)
    run(MCPB + ["validate", os.path.join(STAGE, "manifest.json")])
    run(MCPB + ["pack", STAGE, OUTPUT])

    # The packed copy must still be a validly signed app with its executable bit.
    with tempfile.TemporaryDirectory() as scratch:
        run(MCPB + ["unpack", OUTPUT, scratch])
        unpacked = os.path.join(scratch, "server", "AppleHomeMCP.app")
        run(["codesign", "--verify", "--deep", "--strict", unpacked])
        if not os.access(os.path.join(unpacked, "Contents", "MacOS", "AppleHomeMCP"), os.X_OK):
            sys.exit("The packed executable lost its executable bit.")
    with zipfile.ZipFile(OUTPUT) as archive:
        count = len(archive.namelist())
    size = os.path.getsize(OUTPUT) / 1e6
    print(f"{os.path.relpath(OUTPUT, ROOT)}: version {manifest['version']}, {len(manifest['tools'])} tools, {count} files, {size:.1f} MB")


if __name__ == "__main__":
    main()
