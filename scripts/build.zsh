#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h}"
arch_mode="${1:---universal}"
[[ "$arch_mode" = --universal || "$arch_mode" = --native ]] || { print -u2 'Usage: scripts/build.zsh [--universal|--native]'; exit 2; }
mkdir -p .build/clang dist
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/clang"
stage=$(/usr/bin/mktemp -d "$PWD/dist/.relaydesk.XXXXXX")
trap '/bin/rm -rf -- "$stage"' EXIT
app="$stage/RelayDesk.app"
/bin/mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources/ServerSetup"
typeset -a slices
if [[ "$arch_mode" = --native ]]; then slices=("$(uname -m)")
else slices=(arm64 x86_64)
fi
typeset -a bins
for slice in "${slices[@]}"; do
    triple="${slice}-apple-macosx13.0"
    /usr/bin/swift build --disable-sandbox --manifest-cache local --triple "$triple" -c release --product RelayDesk
    bindir=$(/usr/bin/swift build --disable-sandbox --manifest-cache local --triple "$triple" -c release --show-bin-path)
    bins+=("$bindir/RelayDesk")
done
if (( ${#bins[@]} == 1 )); then /bin/cp "${bins[1]}" "$app/Contents/MacOS/RelayDesk"
else /usr/bin/lipo -create "${bins[@]}" -output "$app/Contents/MacOS/RelayDesk"
fi
/bin/cp scripts/Info.plist "$app/Contents/Info.plist"
/bin/cp Sources/RelayCore/Proxy/Scripts/{inspect,install}.sh "$app/Contents/Resources/ServerSetup/"
/usr/bin/install -m 0755 scripts/claude-code-shell "$app/Contents/Resources/claude-code-shell"
/usr/bin/install -m 0755 scripts/agy-relaydesk "$app/Contents/Resources/agy-relaydesk"
/bin/zsh scripts/bundle-mihomo.zsh "$app" "${slices[@]}"
/bin/zsh scripts/bundle-client-relay.zsh "$app" "${slices[@]}"
/usr/bin/swift scripts/make-icon.swift "$app/Contents/Resources/RelayDesk.icns"
launcher="$stage/Antigravity via RelayDesk.app"
bb_launcher="$stage/BB via RelayDesk.app"
/bin/mkdir -p "$launcher/Contents/MacOS" "$launcher/Contents/Resources"
/bin/mkdir -p "$bb_launcher/Contents/MacOS" "$bb_launcher/Contents/Resources"
/bin/cp scripts/AntigravityLauncher.plist "$launcher/Contents/Info.plist"
/bin/cp scripts/BBLauncher.plist "$bb_launcher/Contents/Info.plist"
version_short=$(/usr/bin/plutil -extract CFBundleShortVersionString raw scripts/Info.plist)
version_build=$(/usr/bin/plutil -extract CFBundleVersion raw scripts/Info.plist)
for plist in "$launcher/Contents/Info.plist" "$bb_launcher/Contents/Info.plist"; do
    /usr/bin/plutil -replace CFBundleShortVersionString -string "$version_short" "$plist"
    /usr/bin/plutil -replace CFBundleVersion -string "$version_build" "$plist"
done
/bin/cp "$app/Contents/Resources/RelayDesk.icns" "$launcher/Contents/Resources/RelayDesk.icns"
/bin/cp "$app/Contents/Resources/RelayDesk.icns" "$bb_launcher/Contents/Resources/RelayDesk.icns"
/usr/bin/install -m 0755 scripts/antigravity-launcher "$launcher/Contents/MacOS/launch"
/usr/bin/install -m 0755 scripts/bb-launcher "$bb_launcher/Contents/MacOS/launch"
/usr/bin/plutil -lint "$app/Contents/Info.plist"
/usr/bin/plutil -lint "$launcher/Contents/Info.plist"
/usr/bin/plutil -lint "$bb_launcher/Contents/Info.plist"
if [[ -n "${RELAY_SIGN_IDENTITY:-}" ]]; then
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$app/Contents/Helpers/mihomo"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$app/Contents/Helpers/client-relay"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$app"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$launcher"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$bb_launcher"
else
    /usr/bin/codesign --force --sign - "$app/Contents/Helpers/mihomo"
    /usr/bin/codesign --force --sign - "$app/Contents/Helpers/client-relay"
    /usr/bin/codesign --force --sign - "$app"
    /usr/bin/codesign --force --sign - "$launcher"
    /usr/bin/codesign --force --sign - "$bb_launcher"
fi
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/codesign --verify --deep --strict "$launcher"
/usr/bin/codesign --verify --deep --strict "$bb_launcher"
/usr/bin/lipo -archs "$app/Contents/MacOS/RelayDesk"
/bin/rm -rf -- "$PWD/dist/RelayDesk.app"
/bin/rm -rf -- "$PWD/dist/Antigravity via RelayDesk.app"
/bin/rm -rf -- "$PWD/dist/BB via RelayDesk.app"
/bin/mv "$app" "$PWD/dist/RelayDesk.app"
/bin/mv "$launcher" "$PWD/dist/Antigravity via RelayDesk.app"
/bin/mv "$bb_launcher" "$PWD/dist/BB via RelayDesk.app"
rm -f -- "$PWD/dist/RelayDesk-macOS.zip"
/bin/mkdir -p "$stage/package"
/usr/bin/ditto "$PWD/dist/RelayDesk.app" "$stage/package/RelayDesk.app"
/usr/bin/ditto "$PWD/dist/Antigravity via RelayDesk.app" "$stage/package/Antigravity via RelayDesk.app"
/usr/bin/ditto "$PWD/dist/BB via RelayDesk.app" "$stage/package/BB via RelayDesk.app"
/usr/bin/ditto -c -k --sequesterRsrc "$stage/package" "$PWD/dist/RelayDesk-macOS.zip"
printf '%s\n' "$PWD/dist/RelayDesk.app" "$PWD/dist/RelayDesk-macOS.zip"
if [[ "$arch_mode" = --universal ]]; then
    version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw scripts/Info.plist)
    delivery="$PWD/dist/RelayDesk-${version}-macOS-universal.zip"
    /bin/cp "$PWD/dist/RelayDesk-macOS.zip" "$stage/delivery.zip"
    (cd docs && /usr/bin/zip -q "$stage/delivery.zip" Test-Mac.txt)
    /bin/mv -f "$stage/delivery.zip" "$delivery"
    print -r -- "$delivery"
fi
