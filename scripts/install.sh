#!/bin/bash
# Build the shim, install it under ~/Library/Application Support/LegacyMetalShim,
# patch the supported browsers, and register a LaunchAgent that re-patches after
# browser updates (and picks up supported browsers installed later).
#
# Usage: install.sh [path/to/Browser.app ...]   (default: all supported browsers in /Applications)
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SUPPORT="$HOME/Library/Application Support/LegacyMetalShim"
AGENT_LABEL="local.legacymetalshim"
AGENT="$HOME/Library/LaunchAgents/$AGENT_LABEL.plist"

[[ "$(uname -m)" == x86_64 ]] || { echo "This patch is for Intel Macs only." >&2; exit 1; }

make -C "$ROOT" >/dev/null
mkdir -p "$SUPPORT/lib" "$SUPPORT/bin" "$HOME/Library/LaunchAgents"
install -m 755 "$ROOT/build/liblegacymetalshim.dylib" "$SUPPORT/lib/"
install -m 755 "$ROOT/build/gpu_launcher" "$SUPPORT/lib/"
install -m 755 "$ROOT/scripts/patch.sh" "$SUPPORT/bin/"

"$SUPPORT/bin/patch.sh" "$@"

# Explicit apps go to the agent as-is; otherwise it auto-detects on every run.
ARGS=""
WATCH="    <string>/Applications</string>"$'\n'
for app in "$@"; do
  ARGS+="    <string>$app</string>"$'\n'
done
shopt -s nullglob
WATCH_APPS=("$@")
if [[ ${#WATCH_APPS[@]} -eq 0 ]]; then
  for name in "Google Chrome" "Google Chrome Beta" "Google Chrome Dev" "Google Chrome Canary" \
              "Brave Browser" "Brave Browser Beta" "Brave Browser Nightly" \
              "Microsoft Edge" "Microsoft Edge Beta" "Microsoft Edge Dev" "Microsoft Edge Canary" \
              "Opera" "Opera Beta" "Opera Developer" "Vivaldi" "Vivaldi Snapshot" "Chromium" "Yandex"; do
    [[ -d "/Applications/$name.app" ]] && WATCH_APPS+=("/Applications/$name.app")
  done
fi
for app in ${WATCH_APPS[@]+"${WATCH_APPS[@]}"}; do
  for versions in "$app"/Contents/Frameworks/*" Framework.framework/Versions"; do
    WATCH+="    <string>$versions</string>"$'\n'
  done
done

cat >"$AGENT" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$AGENT_LABEL</string>
  <key>ProgramArguments</key>
  <array>
    <string>/bin/bash</string>
    <string>$SUPPORT/bin/patch.sh</string>
    <string>--quiet</string>
$ARGS  </array>
  <key>WatchPaths</key>
  <array>
$WATCH  </array>
  <key>RunAtLoad</key><true/>
  <key>StartInterval</key><integer>1800</integer>
  <key>ThrottleInterval</key><integer>30</integer>
  <key>StandardOutPath</key><string>$SUPPORT/patch.log</string>
  <key>StandardErrorPath</key><string>$SUPPORT/patch.log</string>
</dict>
</plist>
EOF
plutil -lint "$AGENT" >/dev/null
launchctl bootout "gui/$(id -u)/$AGENT_LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$AGENT"

echo
echo "Installed. Quit the browser completely (Cmd+Q) and reopen it, then check chrome://gpu, brave://gpu or browser://gpu (Yandex)."
