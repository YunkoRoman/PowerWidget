#!/bin/zsh
# Builds PowerWidget.app next to this script and copies it to ~/Applications (Launchpad reads that folder).
# No Xcode needed. Pass --no-install to skip the copy.
set -euo pipefail
cd "$(dirname "$0")"
APP=PowerWidget.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
OBJ=$(mktemp -t smc).o
clang -Os -target arm64-apple-macos13.0 -c Sources/SMC.c -o "$OBJ"
swiftc -Osize -wmo -target arm64-apple-macos13.0 -import-objc-header Sources/SMC.h Sources/Core.swift Sources/System.swift Sources/Tools.swift Sources/ClipPanel.swift Sources/Display.swift Sources/Store.swift Sources/PopoverView.swift Sources/main.swift "$OBJ" -o "$APP/Contents/MacOS/PowerWidget"
rm -f "$OBJ"
cp Info.plist "$APP/Contents/Info.plist"
cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
strip -x "$APP/Contents/MacOS/PowerWidget"
# Sign with the local certificate (Tools/make-signing-cert.sh) so Accessibility permission survives rebuilds; ad-hoc if it is missing.
# codesign only finds the identity through the keychain search list, so the signing keychain is added for the duration of the
# signing and the list is put back right after.
SIGN_KC=~/Library/Keychains/powerwidget-signing.keychain-db
if [ -e "$SIGN_KC" ] && security unlock-keychain -p "" "$SIGN_KC" 2>/dev/null; then
  OLD_LIST=("${(@f)$(security list-keychains -d user | tr -d '"' | sed 's/^ *//')}")
  security list-keychains -d user -s "${OLD_LIST[@]}" "$SIGN_KC"
  codesign --force --sign "PowerWidget Local Signing" "$APP" || { echo "note: certificate signing failed, using ad-hoc"; codesign --force --sign - "$APP"; }
  security list-keychains -d user -s "${OLD_LIST[@]}"
else
  echo "note: no signing certificate, using an ad-hoc signature (permissions reset on every build)"
  codesign --force --sign - "$APP"
fi
echo "Built $PWD/$APP"
if [[ "${1:-}" != "--no-install" ]]; then
  mkdir -p ~/Applications
  rm -rf ~/Applications/$APP
  cp -R "$APP" ~/Applications/$APP
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f ~/Applications/$APP >/dev/null 2>&1 || true
  echo "Installed to ~/Applications/$APP"
fi
