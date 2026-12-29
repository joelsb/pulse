#!/usr/bin/env bash
# Installs account-cost.py beside Pulse's data and runs it every hour with launchd. Run again to update it.
# Remove: launchctl bootout gui/$(id -u)/com.joelsb.pulse-account-cost && rm ~/Library/LaunchAgents/com.joelsb.pulse-account-cost.plist
set -euo pipefail
cd "$(dirname "$0")"
LABEL=com.joelsb.pulse-account-cost
TARGET="$HOME/Library/Application Support/Pulse/account-cost.py"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
LOG="$HOME/Library/Logs/pulse-account-cost.log"

mkdir -p "$(dirname "$TARGET")" "$(dirname "$PLIST")"
install -m 755 account-cost.py "$TARGET"
cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key><string>$LABEL</string>
  <key>ProgramArguments</key>
  <array><string>/opt/homebrew/bin/python3</string><string>$TARGET</string></array>
  <key>EnvironmentVariables</key>
  <dict>
    <key>HOME</key><string>$HOME</string>
    <key>PATH</key><string>/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:/usr/bin:/bin:/usr/sbin:/sbin</string>
  </dict>
  <key>StartInterval</key><integer>3600</integer>
  <key>RunAtLoad</key><true/>
  <key>StandardOutPath</key><string>$LOG</string>
  <key>StandardErrorPath</key><string>$LOG</string>
</dict>
</plist>
PLIST
plutil -lint "$PLIST"
launchctl bootout "gui/$(id -u)/$LABEL" 2>/dev/null || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
echo "installed: $LABEL"
