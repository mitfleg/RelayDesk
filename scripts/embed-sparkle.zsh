#!/bin/zsh
set -euo pipefail
app="${1:?Pass a staged RelayDesk.app folder}"
dir="${0:A:h:h}"
artifacts=("$dir"/.build/artifacts/*/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework(N))
(( ${#artifacts} == 1 )) || { print -u2 "Run swift package resolve before packaging."; exit 1; }
framework="$app/Contents/Frameworks/Sparkle.framework"
mkdir -p "$app/Contents/Frameworks" "$app/Contents/Resources"
ditto "$artifacts[1]" "$framework"
cp "${artifacts[1]:h:h:h}/LICENSE" "$app/Contents/Resources/Sparkle-LICENSE.txt"
case "${RELAYDESK_CHANNEL:-github}" in
  github) ;;
  local)
    plutil -replace SUFeedURL -string http://127.0.0.1:4173/relaydesk/updates/appcast.xml "$app/Contents/Info.plist" ;;
  site)
    plutil -replace SUFeedURL -string https://mitfleg.com/relaydesk/updates/appcast.xml "$app/Contents/Info.plist"
    plutil -replace RelayDeskSiteBuild -bool true "$app/Contents/Info.plist" ;;
  *) print -u2 "Unknown channel"; exit 1 ;;
esac
if [[ -n "${RELAY_SIGN_IDENTITY:-}" ]]; then
    for target in "$framework"/Versions/B/{Autoupdate,Updater.app,XPCServices/*.xpc} "$framework"; do
        codesign --force --options runtime --timestamp --preserve-metadata=entitlements --sign "$RELAY_SIGN_IDENTITY" "$target"
    done
fi
codesign --verify --deep --strict "$framework"
