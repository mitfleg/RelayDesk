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
/bin/zsh scripts/embed-sparkle.zsh "$app"
/bin/cp Sources/RelayCore/Proxy/Scripts/{inspect,install}.sh "$app/Contents/Resources/ServerSetup/"
/usr/bin/install -m 0755 scripts/claude-code-shell "$app/Contents/Resources/claude-code-shell"
/usr/bin/install -m 0755 scripts/agy-relaydesk "$app/Contents/Resources/agy-relaydesk"
/usr/bin/install -m 0755 scripts/relaydesk-cli "$app/Contents/Resources/relaydesk"
/bin/cp scripts/webrtc-check.html "$app/Contents/Resources/"
/bin/mkdir -p "$app/Contents/Resources/isolation"
/bin/cp scripts/isolation/{Dockerfile,launch.mjs} "$app/Contents/Resources/isolation/"
/bin/mkdir -p "$app/Contents/Resources/browser-extension/icons"
/bin/cp extensions/relaydesk-companion/{manifest.json,background.js,domains.js,overlay.js,popup.html,popup.css,popup.js} "$app/Contents/Resources/browser-extension/"
/bin/cp extensions/relaydesk-companion/icons/*.png "$app/Contents/Resources/browser-extension/icons/"
/bin/zsh scripts/bundle-mihomo.zsh "$app" "${slices[@]}"
/bin/zsh scripts/bundle-client-relay.zsh "$app" "${slices[@]}"
/usr/bin/swift scripts/make-icon.swift "$app/Contents/Resources/RelayDesk.icns" \
    --preview "$app/Contents/Resources/RelayDesk.png"
version_short=$(/usr/bin/plutil -extract CFBundleShortVersionString raw scripts/Info.plist)
version_build=$(/usr/bin/plutil -extract CFBundleVersion raw scripts/Info.plist)
/usr/bin/plutil -lint "$app/Contents/Info.plist"
if [[ -n "${RELAY_SIGN_IDENTITY:-}" ]]; then
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$app/Contents/Helpers/mihomo"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$app/Contents/Helpers/client-relay"
    /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$app"
else
    /usr/bin/codesign --force --sign - "$app/Contents/Helpers/mihomo"
    /usr/bin/codesign --force --sign - "$app/Contents/Helpers/client-relay"
    /usr/bin/codesign --force --sign - "$app"
fi
/usr/bin/codesign --verify --deep --strict "$app"
/usr/bin/lipo -archs "$app/Contents/MacOS/RelayDesk"
/bin/rm -rf -- "$PWD/dist/RelayDesk.app"
/bin/mv "$app" "$PWD/dist/RelayDesk.app"
/bin/mkdir -p "$stage/package"
/usr/bin/ditto "$PWD/dist/RelayDesk.app" "$stage/package/RelayDesk.app"

typeset -a launchers=(
    "Antigravity via RelayDesk.app|scripts/AntigravityLauncher.plist|scripts/antigravity-launcher"
    "BB via RelayDesk.app|scripts/BBLauncher.plist|scripts/bb-launcher"
    "Claude via RelayDesk.app|scripts/ClaudeLauncher.plist|scripts/claude-launcher"
)
for spec in "${launchers[@]}"; do
    IFS='|' read -r bundle_name plist_src script_src <<< "$spec"
    bundle="$stage/$bundle_name"
    /bin/mkdir -p "$bundle/Contents/MacOS" "$bundle/Contents/Resources"
    /bin/cp "$plist_src" "$bundle/Contents/Info.plist"
    /usr/bin/plutil -replace CFBundleShortVersionString -string "$version_short" "$bundle/Contents/Info.plist"
    /usr/bin/plutil -replace CFBundleVersion -string "$version_build" "$bundle/Contents/Info.plist"
    /bin/cp "$PWD/dist/RelayDesk.app/Contents/Resources/RelayDesk.icns" "$bundle/Contents/Resources/RelayDesk.icns"
    /usr/bin/install -m 0755 "$script_src" "$bundle/Contents/MacOS/launch"
    /usr/bin/plutil -lint "$bundle/Contents/Info.plist"
    if [[ -n "${RELAY_SIGN_IDENTITY:-}" ]]; then
        /usr/bin/codesign --force --options runtime --timestamp --sign "$RELAY_SIGN_IDENTITY" "$bundle"
    else
        /usr/bin/codesign --force --sign - "$bundle"
    fi
    /usr/bin/codesign --verify --deep --strict "$bundle"
    /bin/rm -rf -- "$PWD/dist/$bundle_name"
    /bin/mv "$bundle" "$PWD/dist/$bundle_name"
    /usr/bin/ditto "$PWD/dist/$bundle_name" "$stage/package/$bundle_name"
done

rm -f -- "$PWD/dist/RelayDesk-macOS.zip"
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
