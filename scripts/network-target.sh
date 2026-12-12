#!/bin/bash
# 047: the network target, a real network on this Mac for development and the network test suite.
#
#   scripts/network-target.sh up        start it (idempotent); waits until every server lists its shares
#   scripts/network-target.sh down      stop it and unmount its shares
#   scripts/network-target.sh status    show what runs; exit 1 if anything is missing
#   scripts/network-target.sh restart   down, then up
#
# Two Samba servers in Docker (ports on 127.0.0.1 and ::1 only) and three Bonjour computers seen only by this Mac:
#   AFM Dev NAS      afm-dev-nas.local:14450      public (guest, rw), media (guest, ro), private (afm / afm-dev-pass)
#   AFM Dev Studio   afm-dev-studio.local:14451   work (dev / dev-pass); no guest access at all
#   AFM Dev Vault    afm-dev-vault.local:14452    as the Studio, but nothing ever signs in to it: the refusal tests' server
#                                                 (macOS shares one SMB session per server and user, research R14)
#   AFM Dev Offline  afm-dev-offline.local:14459  advertised, nothing listens (the unreachable case)
# See Tests/NetworkTarget/README.md. Test/dev only; never part of the app.
#
# FM_NETWORK_HOST=<ssh host> runs the two servers in Docker on that computer of the LAN instead (over ssh, its own
# `docker`); their ports are bound to its LAN IPv4 address only, and this Mac's advertiser points the names there.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
SRC="$ROOT/Tests/NetworkTarget"
STATE="$ROOT/.build/network-target"
IMAGE="afm-network-target:3"
ADVERTISER="$STATE/advertise"
PIDFILE="$STATE/advertise.pid"
LOG="$STATE/advertise.log"
SERVERS=("nas 14450" "studio 14451" "vault 14452")
ADVERTS=("AFM Dev NAS=afm-dev-nas:14450" "AFM Dev Studio=afm-dev-studio:14451" "AFM Dev Vault=afm-dev-vault:14452" "AFM Dev Offline=afm-dev-offline:14459")
WAIT_SECONDS=30
HOST="${FM_NETWORK_HOST:-}"
REMOTE_DIR="afm-network-target"

say() { printf '%s\n' "$*"; }
die() { printf 'network-target: %s\n' "$1" >&2; exit "${2:-1}"; }

# docker here, or on $HOST over ssh.
dk() {
    if [ -n "$HOST" ]; then ssh -o BatchMode=yes -o ConnectTimeout=10 "$HOST" docker "$@"
    else docker "$@"; fi
}

docker_ok() { dk info >/dev/null 2>&1; }

# The address the servers' ports are bound to: 127.0.0.1 here, the LAN IPv4 address of $HOST.
server_address() {
    if [ -z "$HOST" ]; then echo 127.0.0.1; return; fi
    local name; name="$(ssh -G "$HOST" 2>/dev/null | awk '/^hostname /{print $2}')"
    if [[ "$name" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then echo "$name"; return; fi
    dscacheutil -q host -a name "$name" | awk '/^ip_address:/{print $2; exit}'
}

running() { # container name
    [ "$(dk inspect -f '{{.State.Running}}' "$1" 2>/dev/null)" = "true" ]
}

advertiser_pid() {
    [ -f "$PIDFILE" ] || return 1
    local pid; pid="$(cat "$PIDFILE")"
    kill -0 "$pid" 2>/dev/null && ps -p "$pid" -o command= | grep -q "$ADVERTISER" && echo "$pid"
}

# The share list of each server, by host name (research R3: never by IP).
lists() { # server
    case "$1" in
    nas) smbutil view -g //afm-dev-nas.local:14450 ;;
    studio) smbutil view //dev:dev-pass@afm-dev-studio.local:14451 ;;
    # Never signed in to: it is up when it refuses a guest (not when it can't be reached).
    vault) { smbutil view -g //afm-dev-vault.local:14452 2>&1 || true; } | grep -qi "authentication" ;;
    esac
}

mounted_shares() {
    mount | awk '/smbfs/ && /(afm-dev-(nas|studio|vault)\.local|localhost:1445[012]|127\.0\.0\.1:1445[012])/ { print $3 }'
}

up() {
    if [ -n "$HOST" ]; then
        docker_ok || die "can't use Docker on $HOST over ssh" 2
    else
        docker_ok || die "Docker is not running (start Docker Desktop)" 2
    fi
    mkdir -p "$STATE"
    local address; address="$(server_address)"
    [ -n "$address" ] || die "can't find the IPv4 address of $HOST"
    if [ -n "$HOST" ]; then
        ssh -o BatchMode=yes "$HOST" mkdir -p "$REMOTE_DIR" || die "can't reach $HOST"
        scp -q "$SRC/Dockerfile" "$SRC/entrypoint.sh" "$HOST:$REMOTE_DIR/" || die "can't copy the image files to $HOST"
        dk build -q -t "$IMAGE" "$REMOTE_DIR" >/dev/null || die "image build failed on $HOST"
    else
        docker build -q -t "$IMAGE" "$SRC" >/dev/null || die "image build failed"
    fi
    for entry in "${SERVERS[@]}"; do
        set -- $entry
        # A container from an older image (the shares changed) starts again from this one.
        if running "afm-net-$1" && [ "$(docker inspect -f '{{.Config.Image}}' "afm-net-$1" 2>/dev/null)" != "$IMAGE" ]; then
            dk rm -f "afm-net-$1" >/dev/null 2>&1 || true
        fi
        if ! running "afm-net-$1"; then
            dk rm -f "afm-net-$1" >/dev/null 2>&1 || true
            if [ -n "$HOST" ]; then
                dk run -d --rm --name "afm-net-$1" -p "$address:$2:445" "$IMAGE" "$1" >/dev/null \
                    || die "can't start afm-net-$1 on $HOST (port $2 busy?)"
            else
                docker run -d --rm --name "afm-net-$1" -p "127.0.0.1:$2:445" -p "[::1]:$2:445" "$IMAGE" "$1" >/dev/null \
                    || die "can't start afm-net-$1 (port $2 busy?)"
            fi
        fi
    done
    if [ ! -x "$ADVERTISER" ] || [ "$SRC/advertise.swift" -nt "$ADVERTISER" ]; then
        swiftc -O -o "$ADVERTISER" "$SRC/advertise.swift" || die "can't build the advertiser"
    fi
    # The advertiser points the names at the servers: restart it when they moved (here <-> $HOST).
    local want="${HOST:-local}"
    if advertiser_pid >/dev/null && [ "$(cat "$STATE/advertise.where" 2>/dev/null)" != "$want" ]; then
        kill "$(advertiser_pid)" 2>/dev/null || true
        sleep 0.5
    fi
    if ! advertiser_pid >/dev/null; then
        local extra=()
        [ -n "$HOST" ] && extra=(--address "$address")
        echo "$want" > "$STATE/advertise.where"
        nohup "$ADVERTISER" ${extra[@]+"${extra[@]}"} "${ADVERTS[@]}" >"$LOG" 2>&1 < /dev/null &
        echo $! > "$PIDFILE"
        disown || true
    fi
    local deadline=$((SECONDS + WAIT_SECONDS))
    for entry in "${SERVERS[@]}"; do
        set -- $entry
        until lists "$1" >/dev/null 2>&1; do
            [ $SECONDS -lt $deadline ] || die "afm-net-$1 doesn't list its shares after ${WAIT_SECONDS}s"
            advertiser_pid >/dev/null || die "the advertiser stopped: $(tail -3 "$LOG")"
            sleep 0.5
        done
    done
    say "network target is up${HOST:+ on $HOST ($address)}"
    say "  AFM Dev NAS      smb://afm-dev-nas.local:14450      public, media (guest); private (afm / afm-dev-pass)"
    say "  AFM Dev Studio   smb://afm-dev-studio.local:14451   work (dev / dev-pass)"
    say "  AFM Dev Vault    smb://afm-dev-vault.local:14452    refuses everyone (the refusal tests)"
    say "  AFM Dev Offline  smb://afm-dev-offline.local:14459  unreachable"
}

down() {
    local point
    while IFS= read -r point; do
        [ -n "$point" ] && { umount "$point" 2>/dev/null || diskutil unmount force "$point" >/dev/null 2>&1 || true; }
    done < <(mounted_shares)
    local pid
    if pid="$(advertiser_pid)"; then kill "$pid" 2>/dev/null || true; fi
    rm -f "$PIDFILE"
    if docker_ok; then
        for entry in "${SERVERS[@]}"; do
            set -- $entry
            dk rm -f "afm-net-$1" >/dev/null 2>&1 || true
        done
    fi
    say "network target is down"
}

status() {
    local bad=0
    if docker_ok; then
        for entry in "${SERVERS[@]}"; do
            set -- $entry
            if running "afm-net-$1"; then say "server afm-net-$1: running on ${HOST:+$HOST }$(server_address):$2"
            else say "server afm-net-$1: STOPPED"; bad=1; fi
        done
    else
        say "Docker${HOST:+ on $HOST}: NOT RUNNING"; bad=1
    fi
    local pid
    if pid="$(advertiser_pid)"; then say "advertiser: running (pid $pid)"
    else say "advertiser: STOPPED"; bad=1; fi
    if [ $bad -eq 0 ]; then
        for entry in "${SERVERS[@]}"; do
            set -- $entry
            if lists "$1" >/dev/null 2>&1; then say "shares of $1: listed"
            else say "shares of $1: NOT LISTED"; bad=1; fi
        done
    fi
    local mounts; mounts="$(mounted_shares)"
    [ -n "$mounts" ] && say "mounted: $mounts"
    return $bad
}

case "${1:-}" in
up) up ;;
down) down ;;
status) status ;;
restart) down; up ;;
*) die "usage: $0 up|down|status|restart" 64 ;;
esac
