#!/bin/zsh
# Prepare one full Sparkle update locally. Never publish or copy a private signing key.
set -euo pipefail
root="${0:A:h:h}"
app="${1:?Provide a signed RelayDesk.app folder}"
app="${app:a}"
plist="$app/Contents/Info.plist"
account=app.relaydesk.mac.updates
bins=("$root"/.build/artifacts/*/Sparkle/bin(N))
(( ${#bins} == 1 )) || { print -u2 "Run swift package resolve before packaging."; exit 1; }
bin="$bins[1]"
version=$(plutil -extract CFBundleShortVersionString raw "$plist")
[[ "$version" =~ ^[0-9]+[.][0-9]+[.][0-9]+$ && "${app:t}" == RelayDesk.app ]]
[[ $(plutil -extract CFBundleIdentifier raw "$plist") == app.relaydesk.mac ]]
feed=$(plutil -extract SUFeedURL raw "$plist")
prefix="${feed%/*}/"
case "$feed" in
  https://github.com/mitfleg/RelayDesk/releases/latest/download/appcast.xml)
    output="$root/dist/updates"
    prefix="https://github.com/mitfleg/RelayDesk/releases/download/v$version/" ;;
  http://127.0.0.1:4173/relaydesk/updates/appcast.xml) output="$root/website/.local/updates" ;;
  https://mitfleg.com/relaydesk/updates/appcast.xml) output="$root/dist/updates" ;;
  *) print -u2 "Unknown update feed."; exit 1 ;;
esac
notes="${2:-$root/docs/updates/$version.html}"
[[ -s "$notes" ]] || { print -u2 "Missing release notes for $version."; exit 1; }
codesign --verify --deep --strict "$app"
[[ $("$bin/generate_keys" --account "$account" -p) == $(plutil -extract SUPublicEDKey raw "$plist") ]] ||
  { print -u2 "Update key does not match app."; exit 1; }
mkdir -p "$output"
stage=$(mktemp -d "$output/.staging.XXXXXXXX")
trap 'rm -rf -- "$stage"' EXIT
file="RelayDesk-$version"
ditto -c -k --keepParent "$app" "$stage/$file.zip"
cp "$notes" "$stage/$file.html"
"$bin/generate_appcast" --account "$account" --embed-release-notes --maximum-deltas 0 \
  --download-url-prefix "$prefix" "$stage"
xml="$stage/appcast.xml"
enclosure='/rss/channel/item/enclosure'
[[ $(xmllint --xpath "string($enclosure/@url)" "$xml") == "$prefix$file.zip" ]]
signature=$(xmllint --xpath "string($enclosure/@*[local-name()='edSignature'])" "$xml")
[[ -n "$signature" ]]
"$bin/sign_update" --account "$account" --verify "$xml"
"$bin/sign_update" --account "$account" --verify "$stage/$file.zip" "$signature"
# Publish only inside the chosen local folder. Make the archive available before its feed.
mv -f "$stage/$file.zip" "$output/"
mv -f "$xml" "$output/"
print "Prepared $output/$file.zip and $output/appcast.xml"
