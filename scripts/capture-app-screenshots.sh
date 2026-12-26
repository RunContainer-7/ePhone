#!/usr/bin/env bash
# Builds ePhone for the iOS Simulator, seeds sample phones into the app's
# Documents folder and saves real screenshots of the Library, the 16
# brand tiles, the Xubit setup screen and Settings.
# Runs on a macOS GitHub Actions runner (the Screenshots workflow); it does
# not run on Windows or Linux.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT"

OUT="$ROOT/screenshots"
mkdir -p "$OUT"
BUILD_LOG="$OUT/build.log"
: > "$BUILD_LOG"
BUNDLE_ID="com.ephone.app"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "capture-app-screenshots.sh needs macOS with Xcode." >&2
  exit 1
fi

if ! command -v xcodegen >/dev/null 2>&1; then
  echo "xcodegen is not installed. The workflow installs it before this script." >&2
  exit 1
fi

echo "== Generate the Xcode project =="
xcodegen generate 2>&1 | tee -a "$BUILD_LOG"

echo "== Pick an available iPhone simulator =="
UDID="$(xcrun simctl list devices available | grep -E '^[[:space:]]+iPhone (16|15)' | grep -oE '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' | head -n 1 || true)"
if [ -z "$UDID" ]; then
  UDID="$(xcrun simctl list devices available | grep -E '^[[:space:]]+iPhone' | grep -oE '[0-9A-F]{8}-([0-9A-F]{4}-){3}[0-9A-F]{12}' | head -n 1 || true)"
fi
if [ -z "$UDID" ]; then
  echo "No available iPhone simulator was found." >&2
  xcrun simctl list devices available 2>&1 | tee -a "$BUILD_LOG" || true
  exit 1
fi
echo "Simulator UDID: $UDID"
xcrun simctl list devices | grep -F "$UDID" | tee -a "$BUILD_LOG" || true

echo "== Build ePhone for the simulator =="
set -o pipefail
xcodebuild \
  -project ePhone.xcodeproj \
  -scheme ePhone \
  -configuration Release \
  -sdk iphonesimulator \
  -destination "platform=iOS Simulator,id=$UDID" \
  -derivedDataPath build-sim \
  -quiet \
  CODE_SIGNING_ALLOWED=NO \
  build 2>&1 | tee -a "$BUILD_LOG"

APP="$ROOT/build-sim/Build/Products/Release-iphonesimulator/ePhone.app"
if [ ! -d "$APP" ]; then
  echo "The built app was not found at $APP" >&2
  find build-sim/Build/Products -maxdepth 3 -name "*.app" 2>/dev/null | tee -a "$BUILD_LOG" || true
  exit 1
fi

echo "== Boot the simulator =="
xcrun simctl boot "$UDID" >/dev/null 2>&1 || true
xcrun simctl bootstatus "$UDID" -b
xcrun simctl status_bar "$UDID" override \
  --time "9:41" \
  --batteryState charged \
  --batteryLevel 100 \
  --wifiBars 3 \
  --cellularBars 4 >/dev/null 2>&1 || true

echo "== Install ePhone =="
xcrun simctl install "$UDID" "$APP"

DATA="$(xcrun simctl get_app_container "$UDID" "$BUNDLE_ID" data)"
if [ ! -d "$DATA" ]; then
  echo "The app data container was not found for $BUNDLE_ID." >&2
  exit 1
fi

echo "== Seed sample phones into the Library =="
python3 - "$DATA" "$ROOT/docs/assets" <<'PY' 2>&1 | tee -a "$BUILD_LOG"
import datetime
import json
import os
import shutil
import sys
import uuid

data, assets = sys.argv[1], sys.argv[2]
root = os.path.join(data, "Documents", "ePhones")
os.makedirs(root, exist_ok=True)

reference = datetime.datetime(2001, 1, 1, tzinfo=datetime.timezone.utc)
now = datetime.datetime.now(datetime.timezone.utc)


def snapshot_path(base):
    if not base:
        return None
    for name in (base + ".png", base + ".jpg"):
        candidate = os.path.join(assets, name)
        if os.path.exists(candidate):
            return candidate
    return None


# Real sample rows for the Library screenshot. The order here is the order in
# the list: the newest createdAt is first.
phones = [
    dict(name="Xubit", brand="quantumOS", preset="QuantumOS 1.0", ram=1024, storage=1,
         profile="quantumos", machine="virt", cpu="cortex-a57", width=480, height=1040,
         snapshot="quantumos-home"),
    dict(name="Windows Phone", brand="windowsPhone", preset="Windows 10 Mobile 14393",
         ram=1536, storage=32, profile="windows-x86", machine="q35", cpu="core2duo",
         width=480, height=800, snapshot="windows-10-mobile-start"),
    dict(name="Ubuntu Touch", brand="linux", preset="Ubuntu Touch by UBports", ram=2048,
         storage=16, profile="x86-vm", machine="pc", cpu="core2duo", width=480, height=800,
         snapshot="ubuntu-touch"),
    dict(name="iPhone 3G", brand="iphone", preset="iPhone 3G \u00b7 iPhone OS 3.1.3 (7E18)",
         ram=128, storage=8, profile="iphone3g", machine="ePhone", cpu="arm1176",
         width=320, height=480, snapshot=None),
]

for index, phone in enumerate(phones):
    phone_id = str(uuid.uuid4()).upper()
    folder = os.path.join(root, phone_id)
    os.makedirs(folder, exist_ok=True)
    instance = {
        "id": phone_id,
        "name": phone["name"],
        "brand": phone["brand"],
        "presetName": phone["preset"],
        "ramMB": phone["ram"],
        "storageGB": phone["storage"],
        "diskImagePath": "ePhones/%s/system.img" % phone_id,
        "snapshotPath": "ePhones/%s/snapshot.bin" % phone_id,
        "isProvisioned": True,
        # JSONEncoder's default date format: seconds since 2001-01-01 UTC.
        "createdAt": (now - datetime.timedelta(seconds=index * 60) - reference).total_seconds(),
    }
    with open(os.path.join(folder, "instance.json"), "w", encoding="utf-8") as handle:
        json.dump(instance, handle)
    manifest = {
        "primaryDisk": "system.img",
        "guestProfile": phone["profile"],
        "machine": phone["machine"],
        "cpu": phone["cpu"],
        "extraQEMUArgs": [],
        "displayWidth": phone["width"],
        "displayHeight": phone["height"],
        "notes": [],
        "installedAt": now.strftime("%Y-%m-%dT%H:%M:%SZ"),
    }
    with open(os.path.join(folder, "manifest.json"), "w", encoding="utf-8") as handle:
        json.dump(manifest, handle)
    source = snapshot_path(phone["snapshot"])
    if source:
        shutil.copyfile(source, os.path.join(folder, "snapshot.png"))
    print("Seeded", phone["name"], "in", folder)

print("Seeded", len(phones), "sample phones in", root)
PY

# Takes one screenshot of the app. -ephone-screenshot-screen tells the
# app which screen to show: library, tiles, setup or settings.
capture_screen() {
  local screen="$1"
  local file="$2"
  local delay="$3"
  echo "== Screenshot: $screen -> $file =="
  xcrun simctl terminate "$UDID" "$BUNDLE_ID" >/dev/null 2>&1 || true
  xcrun simctl launch "$UDID" "$BUNDLE_ID" \
    -ephone-screenshot YES \
    -ephone-screenshot-screen "$screen" 2>&1 | tee -a "$BUILD_LOG"
  sleep "$delay"
  xcrun simctl io "$UDID" screenshot "$OUT/$file" 2>&1 | tee -a "$BUILD_LOG"
  if [ ! -s "$OUT/$file" ]; then
    echo "The screenshot $file was not written." >&2
    exit 1
  fi
}

echo "== Launch ePhone and take the screenshots =="
capture_screen library app-library.png 6
capture_screen tiles app-tiles.png 8
capture_screen setup app-setup.png 9
capture_screen settings app-settings.png 6

# Keep a short simulator log next to the screenshots for failures.
xcrun simctl spawn "$UDID" log show --last 3m --style compact \
  --predicate 'process == "ePhone"' > "$OUT/simulator.log" 2>&1 || true

echo "== Done =="
ls -lh "$OUT" | tee -a "$BUILD_LOG"
