set -eu
. /etc/os-release
case "${ID:-}:${VERSION_ID:-}" in
  ubuntu:22.04|ubuntu:24.04|ubuntu:26.04|debian:12) ;;
  *) echo RD:UNSUPPORTED >&2; exit 41 ;;
esac
for utility in apt-get systemctl ss flock sha256sum; do
  command -v "$utility" >/dev/null || { echo RD:UNSUPPORTED >&2; exit 41; }
done
test -d /run/systemd/system || {
  echo RD:UNSUPPORTED >&2; exit 41;
}
conf=/etc/tinyproxy/tinyproxy.conf
if test -f "$conf"; then
  hash=$(sha256sum "$conf" | cut -d ' ' -f1)
  printf 'RD:CONFIG=%s\n' "$hash"
  if grep -q '^# RelayDesk managed v2$' "$conf"; then
    echo RD:MANAGED
  else
    echo RD:EXISTING
  fi
else
  echo RD:CONFIG=missing
fi
