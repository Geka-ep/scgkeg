#!/system/bin/sh
# SCGKEG — KernelSU / KernelSU-Next uninstall cleanup
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# Uninstallation must be conservative: remove only SCGKEG-owned traffic-control
# state and files. The QoS engine owns rule cleanup; this hook does not issue
# broad tc flush commands that could destroy unrelated administrator rules.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCRIPTDIR="$ROOTDIR/scripts"

STATE_DIR="/data/adb/ksu/scgkeg"
RUN_DIR="$STATE_DIR/run"
LOG_DIR="$STATE_DIR/log"
LOG_FILE="$LOG_DIR/uninstall.log"
STOP_FILE="$RUN_DIR/stop"
LOCK_DIR="$RUN_DIR/service.lock"
QOS="$SCRIPTDIR/qos_engine.sh"

KSU_BUSYBOX="/data/adb/ksu/bin/busybox"
if [ -x "$KSU_BUSYBOX" ]; then
    PATH="/data/adb/ksu/bin:/data/adb/ksu/bin/ksu:$PATH"
    export PATH
fi

mkdir -p "$RUN_DIR" "$LOG_DIR" 2>/dev/null || true

log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "$LOG_FILE" 2>/dev/null || true
}

run_sh() {
    script="$1"
    shift
    [ -f "$script" ] || return 127
    if [ -x "$KSU_BUSYBOX" ]; then
        ASH_STANDALONE=1 "$KSU_BUSYBOX" sh "$script" "$@"
    else
        /system/bin/sh "$script" "$@"
    fi
}

log "uninstall cleanup started; module=$ROOTDIR"

# Ask the long-running supervisor to stop before changing its state directory.
: > "$STOP_FILE" 2>/dev/null || log "WARNING: could not create stop marker"

# Give the service a short, bounded window to finish its current worker call.
waited=0
while [ -d "$LOCK_DIR" ] && [ "$waited" -lt 10 ]; do
    sleep 1
    waited=$((waited + 1))
done

if [ -d "$LOCK_DIR" ]; then
    log "WARNING: service lock remained after ${waited}s; continuing conservatively"
else
    log "service supervisor stopped"
fi

# Let the QoS engine remove only rules it recorded as SCGKEG-owned. If the
# engine is unavailable, leave network state untouched and report the issue.
if [ -f "$QOS" ]; then
    if run_sh "$QOS" cleanup >> "$LOG_FILE" 2>&1; then
        log "owned QoS cleanup completed"
    else
        log "WARNING: QoS cleanup returned non-zero; no broad tc flush performed"
    fi
else
    log "WARNING: qos_engine.sh is missing; leaving traffic-control state untouched"
fi

# Remove the transient stop/lock markers. Persistent state is removed only at
# the end, after cleanup has had access to the saved policy records.
rm -f "$STOP_FILE" "$RUN_DIR/module_root" 2>/dev/null || true
rm -rf "$LOCK_DIR" 2>/dev/null || true

# KernelSU removes the module directory itself. Delete the separate SCGKEG
# state directory because it is module-owned; failure is logged but harmless.
if rm -rf "$STATE_DIR" 2>/dev/null; then
    :
else
    log "WARNING: could not remove persistent state directory $STATE_DIR"
fi

exit 0
