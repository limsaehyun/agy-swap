#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MENUBAR_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
APP_NAME="AgySwapMenuBar.app"
APP_DEST="$HOME/Applications/$APP_NAME"
PLIST_DEST="$HOME/Library/LaunchAgents/kr.saehyun.agy-swap.menubar.plist"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-A6629B5156DC660EF30E10DF213F4A3C72D7AA1F}"

cd "$MENUBAR_DIR"
echo "Building AgySwapMenuBar (release)..."
swift build --build-system native -c release

BIN_PATH="$MENUBAR_DIR/.build/release/AgySwapMenuBar"
if [[ ! -x "$BIN_PATH" ]]; then
  echo "Error: built binary not found at $BIN_PATH" >&2
  exit 1
fi

echo "Packaging $APP_DEST..."
mkdir -p "$HOME/Applications"
rm -rf "$APP_DEST"
mkdir -p "$APP_DEST/Contents/MacOS" "$APP_DEST/Contents/Resources"
cp "$BIN_PATH" "$APP_DEST/Contents/MacOS/AgySwapMenuBar"
chmod 755 "$APP_DEST/Contents/MacOS/AgySwapMenuBar"
cp "$MENUBAR_DIR/Resources/Info.plist" "$APP_DEST/Contents/Info.plist"

if security find-identity -v -p codesigning 2>/dev/null | grep -q "$CODESIGN_IDENTITY"; then
  echo "Signing $APP_DEST with identity $CODESIGN_IDENTITY..."
  codesign --force --deep --sign "$CODESIGN_IDENTITY" --identifier "kr.saehyun.agy-swap.menubar" "$APP_DEST"
else
  echo "Signing $APP_DEST ad-hoc..."
  codesign --force --deep --sign - --identifier "kr.saehyun.agy-swap.menubar" "$APP_DEST"
fi

echo "Installing LaunchAgent at $PLIST_DEST..."
mkdir -p "$HOME/Library/LaunchAgents" "$HOME/.gemini/agy-swap/logs"
cat > "$PLIST_DEST" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>kr.saehyun.agy-swap.menubar</string>
  <key>ProgramArguments</key>
  <array>
    <string>$APP_DEST/Contents/MacOS/AgySwapMenuBar</string>
  </array>
  <key>RunAtLoad</key>
  <true/>
  <key>KeepAlive</key>
  <false/>
  <key>LimitLoadToSessionType</key>
  <string>Aqua</string>
  <key>StandardOutPath</key>
  <string>$HOME/.gemini/agy-swap/logs/menubar.out.log</string>
  <key>StandardErrorPath</key>
  <string>$HOME/.gemini/agy-swap/logs/menubar.err.log</string>
</dict>
</plist>
EOF

UID_NUM="$(id -u)"
launchctl bootout "gui/$UID_NUM/kr.saehyun.agy-swap.menubar" 2>/dev/null || true
pkill -x AgySwapMenuBar 2>/dev/null || true
sleep 0.3
launchctl bootstrap "gui/$UID_NUM" "$PLIST_DEST"
launchctl kickstart -k "gui/$UID_NUM/kr.saehyun.agy-swap.menubar"

echo "Installed and launched AgySwapMenuBar."
