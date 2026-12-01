set -Eeuo pipefail
umask 077
conf=/etc/tinyproxy/tinyproxy.conf
unit=tinyproxy.service
exec 9>/run/lock/relaydesk-tinyproxy.lock
flock -n 9 || { echo RD:BUSY >&2; exit 40; }
old=missing
if [ -f "$conf" ]; then
  old=$(sha256sum "$conf" | cut -d ' ' -f1)
fi
[ "$old" = "$expected_hash" ] || { echo RD:CHANGED >&2; exit 42; }
check_service() {
  local attempt sockets
  for attempt in 1 2 3 4 5; do
    sockets=$(ss -H -ltnp 'sport = :8888')
    if [ -n "$sockets" ]; then
      printf '%s\n' "$sockets" | awk '$4=="127.0.0.1:8888" && /tinyproxy/ { good++ } END { exit !(NR == 1 && good == 1) }' ||
        { echo RD:UNSAFE >&2; return 1; }
      systemctl is-active --quiet "$unit" || { echo RD:UNSAFE >&2; return 1; }
      break
    fi
    sleep 0.5
  done
  [ -n "$sockets" ] || { echo RD:UNSAFE >&2; return 1; }
  curl -q -4fsS --max-filesize 256 --connect-timeout 5 --max-time 12 --noproxy '' \
    --proxy http://127.0.0.1:8888 https://api4.ipify.org >/dev/null 2>&1 ||
    curl -q -fsS --max-filesize 256 --connect-timeout 5 --max-time 12 --noproxy '' \
      --proxy http://127.0.0.1:8888 https://api6.ipify.org >/dev/null || { echo RD:EGRESS >&2; return 1; }
}
if [ "$mode" = reuse ]; then
  check_service
  echo RD:READY
  exit
fi

[ ! -L "$conf" ] || { echo RD:UNSAFE >&2; exit 44; }
if systemctl is-active --quiet "$unit" && [ "$old" = missing ]; then
  echo RD:UNSAFE >&2; exit 44
fi

backup=
masked=0
changed=0
enabled=0
active=0
systemctl is-enabled --quiet "$unit" && enabled=1
systemctl is-active --quiet "$unit" && active=1
mkdir -p /etc/tinyproxy
tmp=$(mktemp /etc/tinyproxy/.relaydesk.XXXXXX)
rollback() {
  local rc=$?
  trap - EXIT
  rm -f -- "$tmp"
  if [ "$masked" = 1 ]; then systemctl unmask --runtime "$unit" >/dev/null 2>&1 || true; fi
  if [ "$rc" != 0 ] && [ "$changed" = 1 ]; then
    systemctl stop "$unit" >/dev/null 2>&1 || true
    if [ -n "$backup" ]; then cp -p -- "$backup" "$conf"; fi
    if [ "$enabled" = 0 ]; then systemctl disable "$unit" >/dev/null 2>&1 || true; fi
    if [ "$active" = 1 ] && [ -n "$backup" ]; then systemctl start "$unit" >/dev/null 2>&1 || true; fi
  fi
  exit "$rc"
}
trap rollback EXIT
cat >"$tmp" <<'RELAY_CONF'
# RelayDesk managed v2
User tinyproxy
Group tinyproxy
Port 8888
Listen 127.0.0.1
Allow 127.0.0.1
Timeout 600
MaxClients 100
Syslog On
LogLevel Connect
ConnectPort 443
RELAY_CONF
if ! cmp -s -- "$tmp" "$conf"; then
  if [ "$old" != missing ]; then
    backup_dir=$(mktemp -d /etc/tinyproxy/pre-relaydesk.XXXXXX)
    backup="$backup_dir/tinyproxy.conf"
    cp -p -- "$conf" "$backup"
  fi
  chmod 644 "$tmp"
  mv -f -- "$tmp" "$conf"
  changed=1
fi
if ! dpkg-query -W -f='${Status}' tinyproxy 2>/dev/null | grep -qx 'install ok installed'; then
  # Prevent package postinst from starting the stock listener before verification.
  systemctl mask --runtime "$unit" >/dev/null
  masked=1
  changed=1
  export DEBIAN_FRONTEND=noninteractive
  apt-get -q -o Acquire::Retries=1 update &&
    apt-get -qy --no-install-recommends -o Dpkg::Options::=--force-confold install tinyproxy curl ||
      { echo RD:APT >&2; exit 45; }
  systemctl unmask --runtime "$unit" >/dev/null
  masked=0
fi
if ! command -v curl >/dev/null; then
  export DEBIAN_FRONTEND=noninteractive
  apt-get -q -o Acquire::Retries=1 update && apt-get -qy --no-install-recommends install curl ||
    { echo RD:APT >&2; exit 45; }
fi
grep -q '^# RelayDesk managed v2$' "$conf" || { echo RD:CHANGED >&2; exit 42; }
if [ "$enabled" = 0 ] || [ "$active" = 0 ]; then changed=1; fi
systemctl enable "$unit" >/dev/null
if [ "$changed" = 1 ]; then systemctl restart "$unit"; fi
check_service
echo RD:READY
