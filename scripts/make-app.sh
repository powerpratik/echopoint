#!/bin/zsh
# Builds EchoPoint.app so macOS can grant it its own Microphone and Accessibility (click) permissions.
# Signs with your Apple Development identity when available, so the permissions survive rebuilds.
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP=build/EchoPoint.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp .build/release/EchoPoint "$APP/Contents/MacOS/EchoPoint"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>EchoPoint</string>
    <key>CFBundleIdentifier</key><string>local.echopoint.demo</string>
    <key>CFBundleName</key><string>EchoPoint</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.3</string>
    <key>CFBundleVersion</key><string>3</string>
    <key>LSMinimumSystemVersion</key><string>26.0</string>
    <key>NSHighResolutionCapable</key><true/>
    <key>NSMicrophoneUsageDescription</key><string>EchoPoint listens for its own inaudible sonar echoes to sense hand movement. Audio never leaves your Mac.</string>
</dict>
</plist>
PLIST
IDENTITY=$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')
if [[ -n "$IDENTITY" ]] && codesign --force --timestamp=none --sign "$IDENTITY" "$APP" 2>/dev/null; then
  echo "signed with $IDENTITY"
else
  codesign --force --sign - "$APP"
  echo "signed ad hoc (permissions may need re-granting after a rebuild)"
fi
codesign --verify "$APP" && echo "built $APP"
