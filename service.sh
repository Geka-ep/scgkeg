#!/system/bin/sh
# SCGKEG — KernelSU / KernelSU-Next service supervisor
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# This script is intentionally limited to lifecycle supervision. Privileged
# networking operations belong in scripts/hotspot.sh and scripts/qos_engine.sh.
# It is safe to install before the remaining project files are present: missing
# optional workers are reported and skipped rather than causing a boot loop.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCRIPTDIR="$ROOTDIR/scripts"

# KernelSU supplies BusyBox ash for module scripts. Keep a stable PATH so the
# worker scripts can find Android utilities and KernelSU's bundled tools.
KSU_BUSYBOX="/data/adb/ksu/bin/busybox"
if [ -x "$KSU_BUSYBOX" ]; then
    PATH="/data/adb/ksu/bin:/data/adb/ksu/bin/ksu:$PATH"
    export PATH
fi

STATE_DIR="/data/adb/ksu/scgkeg"
RUN_DIR="$STATE_DIR/run"
LOG_DIR="$STATE_DIR/log"
LOG_FILE="$LOG_DIR/service.log"
LOCK_DIR="$RUN_DIR/service.lock"
STOP_FILE="$RUN_DIR/stop"
INTERVAL=5

mkdir -p "$RUN_DIR" "$LOG_DIR" 2>/dev/null || exit 1

log() {
    # Logging must never prevent the supervisor from continuing.
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "$LOG_FILE" 2>/dev/null || true
}

run_sh() {
    script="$1"
    shift
    if [ ! -f "$script" ]; then
        return 127
    fi
    if [ -x "$KSU_BUSYBOX" ]; then
        ASH_STANDALONE=1 "$KSU_BUSYBOX" sh "$script" "$@"
    else
        /system/bin/sh "$script" "$@"
    fi
}

cleanup() {
    rm -rf "$LOCK_DIR" 2>/dev/null || true
    rm -f "$STOP_FILE" 2>/dev/null || true
    log "service supervisor stopped"
}

trap cleanup EXIT INT TERM HUP

# mkdir is an atomic lock on Android filesystems. Do not start a second
# supervisor if KernelSU invokes the service more than once.
if ! mkdir "$LOCK_DIR" 2>/dev/null; then
    log "another service supervisor is already running; exiting"
    exit 0
fi

# A service script may run before Android framework boot is complete. Waiting
# here avoids probing a transient or not-yet-created hotspot interface.
boot_wait=0
while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ] && [ "$boot_wait" -lt 60 ]; do
    sleep 2
    boot_wait=$((boot_wait + 2))
done

if [ "$(id -u 2>/dev/null)" != "0" ]; then
    log "ERROR: service is not running as root; refusing privileged operations"
    exit 1
fi

COMMON="$SCRIPTDIR/common.sh"
HOTSPOT="$SCRIPTDIR/hotspot.sh"
QOS="$SCRIPTDIR/qos_engine.sh"
ANALYTICS="$SCRIPTDIR/analytics.sh"

# Source only the shared, non-privileged definitions if the file exists. The
# remaining workers are executed as separate processes to contain failures.
if [ -f "$COMMON" ]; then
    # shellcheck disable=SC1090
    . "$COMMON" 2>/dev/null || log "WARNING: common.sh could not be sourced"
fi

log "service supervisor started; module=$ROOTDIR boot_wait=${boot_wait}s"

while [ ! -e "$STOP_FILE" ]; do
    # Interface discovery/recovery is optional until hotspot.sh is installed.
    if [ -f "$HOTSPOT" ]; then
        run_sh "$HOTSPOT" reconcile >> "$LOG_FILE" 2>&1 ||
            log "hotspot reconcile returned non-zero"
    else
        log "WARNING: hotspot.sh is not installed yet"
    fi

    # Reconcile is expected to be idempotent and to verify actual tc state.
    if [ -f "$QOS" ]; then
        run_sh "$QOS" reconcile >> "$LOG_FILE" 2>&1 ||
            log "qos reconcile returned non-zero"
    else
        log "WARNING: qos_engine.sh is not installed yet"
    fi

    # Analytics sampling is deliberately best-effort and must not block QoS.
    if [ -f "$ANALYTICS" ]; then
        run_sh "$ANALYTICS" sample >> "$LOG_FILE" 2>&1 ||
            log "analytics sample returned non-zero"
    fi

    sleep "$INTERVAL"
done

exit 0
