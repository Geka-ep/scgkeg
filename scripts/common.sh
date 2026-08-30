#!/system/bin/sh
# SCGKEG — shared runtime helpers
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# This file is sourced by SCGKEG workers. It must remain POSIX-sh compatible
# with Android's shell and KernelSU BusyBox ash. It contains no privileged
# networking actions by itself.

# Callers may set SCGKEG_ROOT before sourcing this file. When they do not, use
# the directory containing the caller's script as a practical fallback.
if [ -z "${SCGKEG_ROOT:-}" ]; then
    SCGKEG_ROOT=${PWD:-/data/adb/modules/scgkeg}
fi

SCGKEG_STATE_DIR="${SCGKEG_STATE_DIR:-/data/adb/ksu/scgkeg}"
SCGKEG_CONFIG_DIR="${SCGKEG_CONFIG_DIR:-$SCGKEG_STATE_DIR/config}"
SCGKEG_DATA_DIR="${SCGKEG_DATA_DIR:-$SCGKEG_STATE_DIR/data}"
SCGKEG_RUN_DIR="${SCGKEG_RUN_DIR:-$SCGKEG_STATE_DIR/run}"
SCGKEG_LOG_DIR="${SCGKEG_LOG_DIR:-$SCGKEG_STATE_DIR/log}"
SCGKEG_LOG_FILE="${SCGKEG_LOG_FILE:-$SCGKEG_LOG_DIR/scgkeg.log}"
SCGKEG_LOCK_DIR="${SCGKEG_LOCK_DIR:-$SCGKEG_RUN_DIR/state.lock}"

KSU_BUSYBOX="${KSU_BUSYBOX:-/data/adb/ksu/bin/busybox}"

# Resolve Android/BusyBox commands once. Callers may override a path when a
# vendor implementation is required.
find_cmd() {
    common_cmd="$1"
    common_fallback="$2"
    command -v "$common_cmd" 2>/dev/null || printf '%s\n' "$common_fallback"
}

SCGKEG_DATE="${SCGKEG_DATE:-$(find_cmd date /system/bin/date)}"
SCGKEG_AWK="${SCGKEG_AWK:-$(find_cmd awk /system/bin/awk)}"
SCGKEG_SED="${SCGKEG_SED:-$(find_cmd sed /system/bin/sed)}"
SCGKEG_GREP="${SCGKEG_GREP:-$(find_cmd grep /system/bin/grep)}"
SCGKEG_CUT="${SCGKEG_CUT:-$(find_cmd cut /system/bin/cut)}"
SCGKEG_CAT="${SCGKEG_CAT:-$(find_cmd cat /system/bin/cat)}"
SCGKEG_MKDIR="${SCGKEG_MKDIR:-$(find_cmd mkdir /system/bin/mkdir)}"
SCGKEG_MV="${SCGKEG_MV:-$(find_cmd mv /system/bin/mv)}"
SCGKEG_RM="${SCGKEG_RM:-$(find_cmd rm /system/bin/rm)}"
SCGKEG_SLEEP="${SCGKEG_SLEEP:-$(find_cmd sleep /system/bin/sleep)}"
SCGKEG_ID="${SCGKEG_ID:-$(find_cmd id /system/bin/id)}"
SCGKEG_IP="${SCGKEG_IP:-$(find_cmd ip /system/bin/ip)}"
SCGKEG_TC="${SCGKEG_TC:-$(find_cmd tc /system/bin/tc)}"

scgkeg_init_state() {
    "$SCGKEG_MKDIR" -p "$SCGKEG_CONFIG_DIR" "$SCGKEG_DATA_DIR" \
        "$SCGKEG_RUN_DIR" "$SCGKEG_LOG_DIR" 2>/dev/null || return 1
    [ -f "$SCGKEG_LOG_FILE" ] || : > "$SCGKEG_LOG_FILE" 2>/dev/null || return 1
    chmod 0700 "$SCGKEG_STATE_DIR" "$SCGKEG_CONFIG_DIR" "$SCGKEG_DATA_DIR" \
        "$SCGKEG_RUN_DIR" "$SCGKEG_LOG_DIR" 2>/dev/null || true
    chmod 0600 "$SCGKEG_LOG_FILE" 2>/dev/null || true
    return 0
}

scgkeg_log() {
    scgkeg_init_state >/dev/null 2>&1 || true
    printf '[%s] %s\n' "$($SCGKEG_DATE '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" "$*" \
        >> "$SCGKEG_LOG_FILE" 2>/dev/null || true
}

scgkeg_warn() {
    scgkeg_log "WARNING: $*"
}

scgkeg_error() {
    scgkeg_log "ERROR: $*"
    return 1
}

scgkeg_require_root() {
    if [ "$($SCGKEG_ID -u 2>/dev/null)" != "0" ]; then
        scgkeg_error "root privileges are required"
        return 1
    fi
    return 0
}

scgkeg_has_cmd() {
    command -v "$1" >/dev/null 2>&1 || [ -x "$2" ]
}

scgkeg_trim() {
    printf '%s\n' "$1" | "$SCGKEG_SED" -e 's/^[[:space:]]*//' -e 's/[[:space:]]*$//'
}

# Read a single KEY=value entry without eval. This prevents configuration
# values from becoming shell code when state files are edited or corrupted.
scgkeg_get_config() {
    config_file="$1"
    config_key="$2"
    [ -f "$config_file" ] || return 1
    "$SCGKEG_SED" -n "s/^${config_key}=//p" "$config_file" | "$SCGKEG_SED" -n '1p'
}

# Atomic text replacement. The caller must pass a file in the same directory
# as its destination so rename remains atomic on Android filesystems.
scgkeg_atomic_write() {
    target="$1"
    temp="${target}.new.$$"
    shift
    if ! printf '%s\n' "$*" > "$temp" 2>/dev/null; then
        rm -f "$temp" 2>/dev/null || true
        return 1
    fi
    chmod 0600 "$temp" 2>/dev/null || true
    "$SCGKEG_MV" -f "$temp" "$target" 2>/dev/null
}

scgkeg_valid_uint() {
    case "$1" in
        ''|*[!0-9]*) return 1 ;;
        *) return 0 ;;
    esac
}

# Convert user rates to integer kilobits per second. Plain values and K/k are
# kilobits; M/m uses the project's documented 1 MiB-style 1024 multiplier.
scgkeg_rate_kbps() {
    rate=$(scgkeg_trim "$1")
    case "$rate" in
        ''|*[!0-9KkMm]*) return 1 ;;
        *[Mm])
            number=${rate%[Mm]}
            scgkeg_valid_uint "$number" || return 1
            "$SCGKEG_AWK" "BEGIN { printf \"%d\\n\", $number * 1024 }"
            ;;
        *[Kk])
            number=${rate%[Kk]}
            scgkeg_valid_uint "$number" || return 1
            printf '%s\n' "$number"
            ;;
        *)
            scgkeg_valid_uint "$rate" || return 1
            printf '%s\n' "$rate"
            ;;
    esac
}

scgkeg_rate_tc() {
    kbps=$(scgkeg_rate_kbps "$1") || return 1
    printf '%skbit\n' "$kbps"
}

scgkeg_valid_iface() {
    case "$1" in
        ''|*[!A-Za-z0-9_.:-]*) return 1 ;;
        *) return 0 ;;
    esac
}

scgkeg_now() {
    "$SCGKEG_DATE" +%s 2>/dev/null
}

scgkeg_sleep() {
    seconds="$1"
    "$SCGKEG_SLEEP" "$seconds"
}

# Do not use this as a replacement for ownership-aware cleanup. It only
# verifies that a named interface exists and has a usable link entry.
scgkeg_iface_exists() {
    iface="$1"
    scgkeg_valid_iface "$iface" || return 1
    "$SCGKEG_IP" link show dev "$iface" >/dev/null 2>&1
}

return 0 2>/dev/null || exit 0
