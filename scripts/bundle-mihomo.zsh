#!/bin/zsh
set -euo pipefail

app=$1
shift
version=1.19.30
cache="$PWD/.build/mihomo/$version"
resources="$app/Contents/Resources/Mihomo"
helper="$app/Contents/Helpers/mihomo"
/bin/mkdir -p "$cache" "$resources" "${helper:h}"

fetch_verified() {
    local url=$1 target=$2 checksum=$3 pending
    if [[ -f "$target" ]] && print -r -- "$checksum  $target" | /usr/bin/shasum -a 256 --check --status; then
        return
    fi
    pending=$(/usr/bin/mktemp "$cache/.mihomo.XXXXXX")
    if ! /usr/bin/curl -q --fail --silent --show-error --location --proto '=https' --max-time 120 -o "$pending" "$url" ||
       ! print -r -- "$checksum  $pending" | /usr/bin/shasum -a 256 --check --status; then
        /bin/rm -f -- "$pending"
        print -u2 "Не удалось получить проверенный компонент Mihomo: ${target:t}"
        return 1
    fi
    /bin/mv -f -- "$pending" "$target"
}

typeset -a binaries
for arch in "$@"; do
    case "$arch" in
        arm64)
            platform=arm64
            checksum=2c7f3a7904fa1cee291e124123e630e7b1ebd13765dd9bf26c0a28432004d9f4
            ;;
        x86_64)
            platform=amd64-compatible
            checksum=6e75de0732e8afabe413ff7c235e8f16226ce136672371c60787cbf9607402c5
            ;;
        *) print -u2 "Mihomo: архитектура $arch не поддерживается"; exit 2 ;;
    esac
    asset="mihomo-darwin-$platform-v$version.gz"
    fetch_verified "https://github.com/MetaCubeX/mihomo/releases/download/v$version/$asset" "$cache/$asset" "$checksum"
    binary="${app:h}/mihomo-$arch"
    /usr/bin/gzip -dc "$cache/$asset" > "$binary"
    binaries+=("$binary")
done
if (( ${#binaries[@]} == 1 )); then
    /bin/cp "${binaries[1]}" "$helper"
else
    /usr/bin/lipo -create "${binaries[@]}" -output "$helper"
fi
/bin/chmod 0755 "$helper"

fetch_verified "https://raw.githubusercontent.com/MetaCubeX/mihomo/v$version/LICENSE" "$cache/LICENSE" \
    3972dc9744f6499f0f9b2dbf76696f2ae7ad8af9b23dde66d6af86c9dfb36986
/bin/cp "$cache/LICENSE" "$resources/LICENSE"
print -r -- "Mihomo v$version — GNU GPL v3" "https://github.com/MetaCubeX/mihomo/tree/v$version" > "$resources/Source.txt"
