#!/bin/zsh
set -euo pipefail
cd "${0:A:h:h:h:h}"

fixture_dir="$PWD/Tests/Fixtures/DebianVPS"
fixture_data=$(/usr/bin/mktemp -d /tmp/relaydesk-debian.XXXXXX)
suffix=$(/usr/bin/uuidgen | tr '[:upper:]' '[:lower:]')
primary="relaydesk-debian-$suffix-a"
secondary="relaydesk-debian-$suffix-b"
image="relaydesk-debian-fixture:$suffix"
cleanup() {
    docker container rm -f "$primary" "$secondary" >/dev/null 2>&1 || true
    docker image rm "$image" >/dev/null 2>&1 || true
    /bin/rm -rf -- "$fixture_data"
}
trap cleanup EXIT

/usr/bin/ssh-keygen -q -t ed25519 -N '' -f "$fixture_data/client"
docker build --tag "$image" "$fixture_dir"
# The fixture needs to see the listener's owner after Tinyproxy drops privileges.
# SYS_PTRACE applies within its private PID namespace. There are no host mounts.
start_fixture() {
    local name="$1" port
    docker run --detach --name "$name" --cap-add SYS_PTRACE --publish 127.0.0.1::22 "$image" >/dev/null
    docker exec -i "$name" sh -c 'umask 077; mkdir -p /root/.ssh; cat >/root/.ssh/authorized_keys' <"$fixture_data/client.pub"
    port=$(docker port "$name" 22/tcp | awk -F: '$1=="127.0.0.1" {print $2}')
    for _ in {1..16}; do
        if /usr/bin/nc -z -G 1 127.0.0.1 "$port" 2>/dev/null; then
            print -- "$port"
            return
        fi
        /bin/sleep 0.25
    done
    print -u2 -- "Не запустился тестовый SSH: $name"
    return 1
}
port=$(start_fixture "$primary")
alt_port=$(start_fixture "$secondary")
mkdir -p .build/clang
export CLANG_MODULE_CACHE_PATH="$PWD/.build/clang"
export SWIFTPM_MODULECACHE_OVERRIDE="$PWD/.build/clang"
if ! RELAYDESK_DEBIAN_PORT="$port" RELAYDESK_DEBIAN_ALT_PORT="$alt_port" RELAYDESK_DEBIAN_KEY="$fixture_data/client" \
    /usr/bin/swift test --disable-sandbox --manifest-cache local --filter DebianVPSTests; then
    for name in "$primary" "$secondary"; do
        docker exec "$name" sh -c '
        dpkg-query -W tinyproxy
        ss -H -ltnp "sport = :8888"
        if test -f /tmp/relaydesk-tinyproxy-sockets.log; then cat /tmp/relaydesk-tinyproxy-sockets.log; fi
        if test -f /tmp/relaydesk-tinyproxy.log; then tail -20 /tmp/relaydesk-tinyproxy.log; fi
        ' >&2 || true
    done
    exit 1
fi
