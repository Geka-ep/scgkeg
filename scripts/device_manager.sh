#!/system/bin/sh
# SCGKEG — connected-device management
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# Commands:
#   refresh                 refresh hotspot discovery and device records
#   list                    print current device records
#   apply IP RATE [IFACE]   delegate a per-device QoS policy
#   remove IP              remove the device QoS policy
#   clear                   remove all recorded device policies
#   status                  show the current device database
#
# Device identity is based on MAC when available and IP otherwise. IP and MAC
# are stored on the same record so address changes do not create unrelated
# display entries when a stable MAC is present.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCGKEG_ROOT="$ROOTDIR"
export SCGKEG_ROOT

COMMON="$ROOTDIR/scripts/common.sh"
HOTSPOT="$ROOTDIR/scripts/hotspot.sh"
QOS="$ROOTDIR/scripts/qos_engine.sh"
if [ ! -f "$COMMON" ]; then
    printf 'device_manager.sh: common.sh is missing\n' >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$COMMON" || exit 1
scgkeg_init_state || exit 1

CLIENTS_FILE="$SCGKEG_DATA_DIR/clients.snapshot"
DEVICES_FILE="$SCGKEG_DATA_DIR/devices.conf"
TMP_FILE="$SCGKEG_RUN_DIR/devices.$$"

identity_for() {
    mac="$1"
    ip="$2"
    if [ -n "$mac" ] && [ "$mac" != "-" ]; then
        printf 'mac:%s\n' "$mac" | "$SCGKEG_SED" 's/[^A-Za-z0-9:._-]/_/g'
    else
        printf 'ip:%s\n' "$ip" | "$SCGKEG_SED" 's/[^A-Za-z0-9:._-]/_/g'
    fi
}

refresh() {
    [ -f "$HOTSPOT" ] || { scgkeg_error "hotspot.sh is missing"; return 1; }
    "$HOTSPOT" reconcile >/dev/null 2>&1 || scgkeg_warn "hotspot discovery did not find an active interface"
    : > "$TMP_FILE" || return 1
    now=$(scgkeg_now)

    if [ -f "$CLIENTS_FILE" ]; then
        while IFS='|' read -r ip mac state iface; do
            [ -n "$ip" ] || continue
            id=$(identity_for "$mac" "$ip")
            old_policy=$("$SCGKEG_AWK" -F'|' -v id="$id" '$1 == id { print $6; exit }' "$DEVICES_FILE" 2>/dev/null || true)
            old_quota=$("$SCGKEG_AWK" -F'|' -v id="$id" '$1 == id { print $7; exit }' "$DEVICES_FILE" 2>/dev/null || true)
            [ -n "$old_policy" ] || old_policy="-"
            [ -n "$old_quota" ] || old_quota="-"
            # id|ip|mac|state|iface|policy|quota|last_seen
            printf '%s|%s|%s|%s|%s|%s|%s|%s\n' \
                "$id" "$ip" "$mac" "$state" "$iface" "$old_policy" "$old_quota" "$now" >> "$TMP_FILE"
        done < "$CLIENTS_FILE"
    fi

    # Preserve known offline devices and their policies. A stale record is not
    # treated as connected; its state is explicitly marked offline.
    if [ -f "$DEVICES_FILE" ]; then
        while IFS='|' read -r oid oip omac ostate oiface opolicy oquota olast; do
            [ -n "$oid" ] || continue
            "$SCGKEG_GREP" -q "^${oid}|" "$TMP_FILE" 2>/dev/null && continue
            printf '%s|%s|%s|offline|%s|%s|%s|%s\n' \
                "$oid" "$oip" "$omac" "$oiface" "${opolicy:--}" "${oquota:--}" "$olast" >> "$TMP_FILE"
        done < "$DEVICES_FILE"
    fi

    # Deduplicate by stable identity. The first line wins to avoid destructive
    # changes when an adapter briefly reports duplicate neighbor entries.
    if [ -s "$TMP_FILE" ]; then
        "$SCGKEG_AWK" -F'|' '!seen[$1]++' "$TMP_FILE" > "${TMP_FILE}.dedup" 2>/dev/null && \
            "$SCGKEG_MV" -f "${TMP_FILE}.dedup" "$TMP_FILE" 2>/dev/null || true
    fi
    "$SCGKEG_MV" -f "$TMP_FILE" "$DEVICES_FILE" 2>/dev/null || return 1
    chmod 0600 "$DEVICES_FILE" 2>/dev/null || true
    scgkeg_log "device database refreshed: records=$(wc -l < "$DEVICES_FILE" 2>/dev/null || printf 0)"
}

list_devices() {
    [ -f "$DEVICES_FILE" ] || { printf '<no devices>\n'; return 0; }
    printf 'ID|IP|MAC|STATE|INTERFACE|POLICY|QUOTA|LAST_SEEN\n'
    "$SCGKEG_CAT" "$DEVICES_FILE"
}

apply_policy() {
    ip="$1"
    rate="$2"
    iface="$3"
    [ -n "$ip" ] && [ -n "$rate" ] || { printf 'Usage: %s apply IP RATE [IFACE]\n' "$0" >&2; return 2; }
    [ -f "$QOS" ] || { scgkeg_error "qos_engine.sh is missing"; return 1; }
    "$QOS" apply-device "$ip" "$rate" "$iface" || return 1
    refresh >/dev/null 2>&1 || true
    kbps=$(scgkeg_rate_kbps "$rate" 2>/dev/null || printf '%s' "$rate")
    if [ -f "$DEVICES_FILE" ]; then
        "$SCGKEG_AWK" -F'|' -v ip="$ip" -v policy="${kbps}kps" '{ if ($2 == ip) { $6 = policy } print }' \
            "$DEVICES_FILE" > "${DEVICES_FILE}.new" && "$SCGKEG_MV" -f "${DEVICES_FILE}.new" "$DEVICES_FILE"
    fi
}

remove_policy() {
    ip="$1"
    [ -n "$ip" ] || { printf 'Usage: %s remove IP\n' "$0" >&2; return 2; }
    [ -f "$QOS" ] || { scgkeg_error "qos_engine.sh is missing"; return 1; }
    "$QOS" remove-device "$ip" || {
        rc=$?
        [ "$rc" -eq 1 ] && rc=0
        return "$rc"
    }
    if [ -f "$DEVICES_FILE" ]; then
        "$SCGKEG_AWK" -F'|' -v ip="$ip" '{ if ($2 == ip) $6 = "-"; print }' \
            "$DEVICES_FILE" > "${DEVICES_FILE}.new" && "$SCGKEG_MV" -f "${DEVICES_FILE}.new" "$DEVICES_FILE"
    fi
}

clear_policies() {
    [ -f "$DEVICES_FILE" ] || return 0
    while IFS='|' read -r id ip mac state iface policy quota last_seen; do
        [ -n "$ip" ] || continue
        [ "$policy" = "-" ] || remove_policy "$ip" >/dev/null 2>&1 || true
    done < "$DEVICES_FILE"
    : > "$DEVICES_FILE"
    scgkeg_log "all recorded device policies cleared"
}

case "${1:-status}" in
    refresh) refresh ;;
    list) refresh >/dev/null 2>&1 || true; list_devices ;;
    apply) apply_policy "$2" "$3" "$4" ;;
    remove) remove_policy "$2" ;;
    clear) clear_policies ;;
    status) list_devices ;;
    *) printf 'Usage: %s {refresh|list|apply|remove|clear|status}\n' "$0" >&2; exit 2 ;;
esac
