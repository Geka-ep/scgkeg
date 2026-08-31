#!/system/bin/sh
# SCGKEG — controlled WebUI CGI bridge
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# This script is an optional backend bridge for WebUI clients that prefer a
# CGI-style JSON interface. It accepts only allowlisted actions and never
# evaluates request data as shell code. KernelSU's built-in WebUI may instead
# call the same backend scripts directly through its exec API.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCGKEG_ROOT="$ROOTDIR"
export SCGKEG_ROOT

COMMON="$ROOTDIR/../scripts/common.sh"
[ -f "$COMMON" ] || { printf 'Content-Type: application/json\r\n\r\n{"ok":false,"error":"common.sh missing"}\n'; exit 1; }
# shellcheck disable=SC1090
. "$COMMON" || exit 1
scgkeg_init_state >/dev/null 2>&1 || true

HOTSPOT="$ROOTDIR/../scripts/hotspot.sh"
QOS="$ROOTDIR/../scripts/qos_engine.sh"
DEVICES="$ROOTDIR/../scripts/device_manager.sh"
ANALYTICS="$ROOTDIR/../scripts/analytics.sh"
LOG_FILE="/data/adb/ksu/scgkeg/log/service.log"

json_escape() {
    printf '%s' "$1" | "$SCGKEG_SED" 's/\\/\\\\/g; s/"/\\"/g; s/\r/\\r/g; s/\n/\\n/g'
}

json_error() {
    printf 'Content-Type: application/json\r\n\r\n{"ok":false,"error":"%s"}\n' "$(json_escape "$1")"
    exit 1
}

json_text() {
    printf 'Content-Type: application/json\r\n\r\n{"ok":true,"data":"%s"}\n' "$(json_escape "$1")"
}

url_decode() {
    value=$(printf '%s' "$1" | "$SCGKEG_SED" 's/+/ /g; s/%/\\x/g')
    # BusyBox printf supports hexadecimal escapes; malformed sequences are
    # rejected by validation before this function is used for shell arguments.
    printf '%b' "$value"
}

param() {
    wanted="$1"
    query="$QUERY_STRING"
    [ "${REQUEST_METHOD:-GET}" = "POST" ] && query="${query}&$(cat 2>/dev/null || true)"
    oldifs="$IFS"
    IFS='&'
    for pair in $query; do
        key=${pair%%=*}
        val=${pair#*=}
        [ "$key" = "$wanted" ] && { IFS="$oldifs"; url_decode "$val"; return 0; }
    done
    IFS="$oldifs"
    return 1
}

is_rate() { printf '%s\n' "$1" | "$SCGKEG_GREP" -qE '^[0-9]+[kKmM]?$'; }
is_ipv4() { printf '%s\n' "$1" | "$SCGKEG_GREP" -qE '^[0-9]{1,3}(\.[0-9]{1,3}){3}$'; }
is_iface() { scgkeg_valid_iface "$1"; }

# CGI requests are expected to run as root under the KernelSU-controlled
# environment. Refuse state-changing operations without root.
require_root_api() {
    scgkeg_require_root || json_error "root privileges are required"
}

method="${REQUEST_METHOD:-GET}"
action=$(param action 2>/dev/null || printf 'status')

case "$action" in
    status)
        iface=$("$HOTSPOT" detect 2>/dev/null || printf '')
        qos=$([ -f "$QOS" ] && "$QOS" status 2>/dev/null || printf 'qos engine unavailable')
        json_text "interface=$iface\n$qos"
        ;;
    devices)
        [ -f "$DEVICES" ] || json_error "device manager unavailable"
        [ "$method" = "GET" ] || json_error "devices requires GET"
        data=$("$DEVICES" list 2>/dev/null || true)
        json_text "$data"
        ;;
    refresh)
        require_root_api
        [ "$method" = "POST" ] || json_error "refresh requires POST"
        [ -f "$DEVICES" ] || json_error "device manager unavailable"
        "$DEVICES" refresh >/dev/null 2>&1 || json_error "device refresh failed"
        json_text "refreshed"
        ;;
    apply_global)
        require_root_api
        [ "$method" = "POST" ] || json_error "apply_global requires POST"
        rate=$(param rate 2>/dev/null || true)
        is_rate "$rate" || json_error "invalid rate"
        [ -f "$QOS" ] || json_error "qos engine unavailable"
        "$QOS" apply-global "$rate" >/dev/null 2>&1 || json_error "global policy was not applied"
        json_text "applied"
        ;;
    clear_global)
        require_root_api
        [ "$method" = "POST" ] || json_error "clear_global requires POST"
        [ -f "$QOS" ] || json_error "qos engine unavailable"
        "$QOS" clear-global >/dev/null 2>&1 || json_error "global policy was not cleared"
        json_text "cleared"
        ;;
    apply_device)
        require_root_api
        [ "$method" = "POST" ] || json_error "apply_device requires POST"
        ip=$(param ip 2>/dev/null || true); rate=$(param rate 2>/dev/null || true); iface=$(param iface 2>/dev/null || true)
        is_ipv4 "$ip" || json_error "invalid IPv4 address"
        is_rate "$rate" || json_error "invalid rate"
        [ -z "$iface" ] || is_iface "$iface" || json_error "invalid interface"
        [ -f "$DEVICES" ] || json_error "device manager unavailable"
        "$DEVICES" apply "$ip" "$rate" "$iface" >/dev/null 2>&1 || json_error "device policy was not applied"
        json_text "applied"
        ;;
    remove_device)
        require_root_api
        [ "$method" = "POST" ] || json_error "remove_device requires POST"
        ip=$(param ip 2>/dev/null || true); is_ipv4 "$ip" || json_error "invalid IPv4 address"
        "$DEVICES" remove "$ip" >/dev/null 2>&1 || json_error "device policy was not removed"
        json_text "removed"
        ;;
    analytics)
        [ -f "$ANALYTICS" ] || json_error "analytics unavailable"
        data=$("$ANALYTICS" status 2>/dev/null || true)
        json_text "$data"
        ;;
    history)
        [ -f "$ANALYTICS" ] || json_error "analytics unavailable"
        format=$(param format 2>/dev/null || printf 'daily')
        case "$format" in daily|raw) ;; *) json_error "invalid history format" ;; esac
        data=$("$ANALYTICS" history "$format" 2>/dev/null || true)
        json_text "$data"
        ;;
    logs)
        [ -r "$LOG_FILE" ] || json_text ""
        json_text "$(tail -n 200 "$LOG_FILE" 2>/dev/null || true)"
        ;;
    *) json_error "unknown action" ;;
esac
