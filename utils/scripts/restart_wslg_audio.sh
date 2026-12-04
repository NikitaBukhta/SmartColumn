#!/bin/bash

set -euo pipefail

readonly WSLG_PULSE=/mnt/wslg/PulseServer
# How long WSLGd takes to bring pulseaudio back, in seconds
readonly WAIT_SEC=15

function log() {
    echo "==> $*"
}

function die() {
    echo "ERROR: $*" >&2
    exit 1
}

function usage() {
    cat <<EOF
Usage: $(basename -- "$0") [--if-hung]

Restarts WSLg's sound server (${WSLG_PULSE}) without 'wsl --shutdown'.

It is a pulseaudio in WSL's system distro, which hangs for good once Windows
stops taking its sound. Its sound goes to Windows through weston's RDP
connection, which hangs too, so both are killed; WSLGd starts them again
together with the connection to Windows.

Open Linux GUI windows close: weston is their display server.

    --if-hung   when the server answers, only bring back a lost microphone
    -h, --help  show this help
EOF
}

function is_wsl() {
    [ -n "${WSL_DISTRO_NAME:-}" ] || grep -qi microsoft /proc/sys/kernel/osrelease 2>/dev/null
}

function server_answers() {
    timeout 3 pactl --server="unix:${WSLG_PULSE}" info >/dev/null 2>&1
}

function has_mic() {
    timeout 3 pactl --server="unix:${WSLG_PULSE}" list sources short 2>/dev/null |
        cut -f2 | grep -qx RDPSource
}

# A fresh pulseaudio tries weston's microphone socket only once, often before
# weston opens it, and then runs without RDPSource. Loading it again is enough.
function ensure_mic() {
    has_mic && return
    log "WSLg has no microphone (RDPSource), loading it again"
    local i
    for i in $(seq "${WAIT_SEC}"); do
        timeout 3 pactl --server="unix:${WSLG_PULSE}" load-module module-rdp-source \
            source_name=RDPSource >/dev/null 2>&1 || true
        has_mic && return
        sleep 1
    done
    die "WSLg's microphone did not come up in ${WAIT_SEC}s; check that Windows lets apps use the microphone"
}

function main() {
    local if_hung=0

    while [ $# -gt 0 ]; do
        case "$1" in
        --if-hung) if_hung=1 ;;
        -h | --help)
            usage
            exit 0
            ;;
        *) die "unknown argument: $1, see: $(basename -- "$0") --help" ;;
        esac
        shift
    done

    is_wsl || die "not WSL, there is no WSLg sound server here"
    [ -S "${WSLG_PULSE}" ] ||
        die "${WSLG_PULSE} not found: WSLg is off or too old, run 'wsl --update' in Windows"
    command -v pactl >/dev/null ||
        die "pactl not found, install it with: sudo apt install pulseaudio-utils"
    # sudo drops Windows' dirs from PATH, so the usual place is the fallback
    local wsl_exe
    wsl_exe="$(command -v wsl.exe || echo /mnt/c/Windows/System32/wsl.exe)"
    [ -x "${wsl_exe}" ] ||
        die "wsl.exe not found: Windows interop is off, enable '[interop]' in /etc/wsl.conf"
    # sudo drops WSL_DISTRO_NAME too; without -d it is the default distro,
    # which shares the same system distro
    local distro=()
    [ -z "${WSL_DISTRO_NAME:-}" ] || distro=(-d "${WSL_DISTRO_NAME}")

    if [ "${if_hung}" = 1 ] && server_answers; then
        ensure_mic
        return
    fi

    log "Restarting WSLg's sound server (open Linux GUI windows close)"
    # The system distro is shared by all distros, it is reached through any of them.
    # A new pulseaudio waits forever for the old weston's RDP sound channel, so
    # killing pulseaudio alone gives a server that refuses connections.
    # wsl.exe joins its arguments into one line for a shell, quotes get lost,
    # so the commands go through stdin. pkill fails when nothing matched: fine.
    # It runs from / since the system distro cannot open this distro's cwd.
    (cd / && "${wsl_exe}" "${distro[@]}" --system -u root sh -s) <<'EOF' ||
pkill -9 -x pulseaudio
pkill -9 -x weston
exit 0
EOF
        die "could not kill pulseaudio in WSL's system distro; restart WSL with 'wsl --shutdown' in Windows"

    local i
    for i in $(seq "${WAIT_SEC}"); do
        sleep 1
        if server_answers; then
            log "WSLg's sound server is back"
            ensure_mic
            return
        fi
    done
    die "WSLg's sound server did not come back in ${WAIT_SEC}s; restart WSL with 'wsl --shutdown' in Windows"
}

main "$@"
