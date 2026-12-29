#!/bin/zsh
# Builds CopyVista.app and the drag-to-Applications installer DMG.
# Set CODESIGN_IDENTITY to a stable identity so macOS keeps the Screen Recording
# permission between rebuilds (default: ad-hoc). Pass --install to copy to /Applications.
set -euo pipefail
ROOT="${0:A:h}"
cd "$ROOT"
swift build --build-system native -c release --product CopyVista
APP="$ROOT/CopyVista.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp .build/release/CopyVista "$APP/Contents/MacOS/CopyVista"
cp CopyVistaIcon.png CopyVistaIcon.icns "$APP/Contents/Resources/"
cp AppInfo.plist "$APP/Contents/Info.plist"
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$APP"
zsh "$ROOT/../../../tools/create-dmg-installer.sh" "$APP" "CopyVista" "$ROOT/CopyVista-1.0.0-Installer.dmg"
if [[ "${1:-}" == "--install" ]]; then
  pkill -x CopyVista || true
  rm -rf /Applications/CopyVista.app
  cp -R "$APP" /Applications/CopyVista.app
  print "Installed to /Applications/CopyVista.app"
fi
print "$APP"
