#!/bin/zsh
# Builds Switcher.app into ./build. Pass --install to copy it to /Applications and launch it.
set -euo pipefail
cd "${0:A:h}"

APP="build/Switcher.app"
BUNDLE_ID="local.switcher.app"

swift build -c release --arch arm64
BIN="$(swift build -c release --arch arm64 --show-bin-path)/Switcher"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN" "$APP/Contents/MacOS/Switcher"
cp Resources/Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Prefer a stable Apple Development certificate so the Accessibility grant survives rebuilds.
IDENTITY="$(security find-identity -v -p codesigning | awk -F'"' '/Apple Development/ {print $2; exit}')"
if [[ -n "$IDENTITY" ]]; then
  echo "Signing with: $IDENTITY"
  codesign --force --options runtime --sign "$IDENTITY" "$APP"
else
  echo "No Apple Development certificate found — using ad-hoc signing."
  echo "  macOS will forget the Accessibility permission on every rebuild."
  echo "  Fix once: Xcode → Settings → Accounts → add your Apple ID → Manage Certificates → + Apple Development."
  codesign --force --sign - "$APP"
  # The old grant can't match a new ad-hoc build anyway; reset so macOS prompts cleanly.
  tccutil reset Accessibility "$BUNDLE_ID" >/dev/null 2>&1 || true
fi

echo "Built $APP"

if [[ "${1:-}" == "--install" ]]; then
  pkill -x Switcher 2>/dev/null || true
  rm -rf /Applications/Switcher.app
  cp -R "$APP" /Applications/Switcher.app
  open /Applications/Switcher.app
  echo "Installed and launched /Applications/Switcher.app"
fi
