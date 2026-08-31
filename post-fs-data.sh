#!/system/bin/sh
# SCGKEG — KernelSU / KernelSU-Next early-boot initialization
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# This hook performs filesystem preparation only. It must not probe hotspot
# interfaces or modify tc state during post-fs-data, because Android networking
# may not be ready yet. The late-start service handles runtime reconciliation.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}

STATE_DIR="/data/adb/ksu/scgkeg"
CONFIG_DIR="$STATE_DIR/config"
DATA_DIR="$STATE_DIR/data"
RUN_DIR="$STATE_DIR/run"
LOG_DIR="$STATE_DIR/log"
BACKUP_DIR="$STATE_DIR/backup"

KSU_BUSYBOX="/data/adb/ksu/bin/busybox"
if [ -x "$KSU_BUSYBOX" ]; then
    PATH="/data/adb/ksu/bin:/data/adb/ksu/bin/ksu:$PATH"
    export PATH
fi

mkdir -p "$CONFIG_DIR" "$DATA_DIR" "$RUN_DIR" "$LOG_DIR" "$BACKUP_DIR" 2>/dev/null || exit 1

LOG_FILE="$LOG_DIR/boot.log"
log() {
    printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" >> "$LOG_FILE" 2>/dev/null || true
}

# Keep state private. KernelSU will set module script contexts itself; these
# modes protect configuration and history from ordinary applications.
chmod 0700 "$STATE_DIR" "$CONFIG_DIR" "$DATA_DIR" "$RUN_DIR" "$LOG_DIR" "$BACKUP_DIR" 2>/dev/null || true
chmod 0600 "$LOG_FILE" 2>/dev/null || true

# Create versioned empty state files without truncating existing user data.
# The later database/persistence layer can migrate these files explicitly.
if [ ! -f "$CONFIG_DIR/state.version" ]; then
    printf '1\n' > "$CONFIG_DIR/state.version" 2>/dev/null || {
        log "ERROR: unable to create state.version"
        exit 1
    }
    chmod 0600 "$CONFIG_DIR/state.version" 2>/dev/null || true
fi

for state_file in global.conf devices.conf quotas.db analytics.db; do
    if [ ! -e "$DATA_DIR/$state_file" ]; then
        : > "$DATA_DIR/$state_file" 2>/dev/null || {
            log "ERROR: unable to create $DATA_DIR/$state_file"
            exit 1
        }
        chmod 0600 "$DATA_DIR/$state_file" 2>/dev/null || true
    fi
done

# A stale stop marker would prevent service.sh from starting after reboot.
# Runtime locks are also invalid after a reboot and may safely be removed.
rm -f "$RUN_DIR/stop" 2>/dev/null || true
rm -rf "$RUN_DIR/service.lock" 2>/dev/null || true

# Preserve the module root for diagnostics without exposing privileged logic.
printf '%s\n' "$ROOTDIR" > "$RUN_DIR/module_root" 2>/dev/null || true
chmod 0600 "$RUN_DIR/module_root" 2>/dev/null || true

log "post-fs-data initialization complete; module=$ROOTDIR"
exit 0
