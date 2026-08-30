#!/system/bin/sh
# SCGKEG — hotspot interface and client discovery
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# Commands:
#   detect       print the selected hotspot interface
#   list         print ip|mac|state|interface records
#   reconcile    detect the interface and refresh the client snapshot
#   status       print a human-readable diagnostic
#
# This component discovers network state only. It does not change routes,
# firewall rules, tethering settings, or traffic-control policy.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCGKEG_ROOT="$ROOTDIR"
export SCGKEG_ROOT

COMMON="$ROOTDIR/scripts/common.sh"
if [ ! -f "$COMMON" ]; then
    printf 'hotspot.sh: common.sh is missing\n' >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$COMMON" || exit 1

scgkeg_init_state || exit 1

ACTIVE_IFACE_FILE="$SCGKEG_RUN_DIR/active_iface"
CLIENTS_FILE="$SCGKEG_DATA_DIR/clients.snapshot"
DISCOVERY_TMP="$SCGKEG_RUN_DIR/clients.$$"

# Prefer interfaces carrying private/tethering IPv4 addresses, then known OEM
# names, then a conservative wlan/ap-like fallback.
select_iface() {
    candidates="$SCGKEG_RUN_DIR/iface_candidates.$$"
    : > "$candidates" || return 1

    "$SCGKEG_IP" -o -4 addr show 2>/dev/null | while IFS=' ' read -r _ _ _ cidr _ iface _; do
        address=${cidr%%/*}
        case "$address" in
            192.168.*|172.16.*|172.17.*|172.18.*|172.19.*|172.20.*|172.21.*|172.22.*|172.23.*|172.24.*|172.25.*|172.26.*|172.27.*|172.28.*|172.29.*|172.30.*|172.31.*|10.*)
                scgkeg_valid_iface "$iface" && printf '%s\n' "$iface" >> "$candidates"
                ;;
        esac
    done

    iface=$("$SCGKEG_AWK" 'NF { print $1; exit }' "$candidates" 2>/dev/null)
    if [ -n "$iface" ] && scgkeg_iface_exists "$iface"; then
        rm -f "$candidates" 2>/dev/null || true
        printf '%s\n' "$iface"
        return 0
    fi

    for iface in wlan1 ap0 softap0 softap wlan0 swlan0 tether0; do
        if scgkeg_iface_exists "$iface"; then
            rm -f "$candidates" 2>/dev/null || true
            printf '%s\n' "$iface"
            return 0
        fi
    done

    iface=$("$SCGKEG_IP" -o link show 2>/dev/null | "$SCGKEG_AWK" -F': ' \
        '$2 ~ /^(wlan|ap|softap|swlan|tether)/ { sub(/@.*/, "", $2); print $2; exit }')
    rm -f "$candidates" 2>/dev/null || true
    if [ -n "$iface" ] && scgkeg_iface_exists "$iface"; then
        printf '%s\n' "$iface"
        return 0
    fi
    return 1
}

# Emit one record per neighbor. ip neigh is preferred; /proc/net/arp is only
# a fallback for IPv4 devices when neighbor output is unavailable.
collect_clients() {
    iface="$1"
    output="$2"
    : > "$output" || return 1

    "$SCGKEG_IP" neigh show dev "$iface" 2>/dev/null | while IFS=' ' read -r address _ _ mac state rest; do
        [ -n "$address" ] || continue
        [ "$mac" = 'lladdr' ] && { mac="$state"; state="$rest"; }
        case "$address" in
            *:*) : ;; # IPv6 is retained and handled by the same client record.
        esac
        [ -n "$mac" ] || mac="-"
        [ -n "$state" ] || state="unknown"
        printf '%s|%s|%s|%s\n' "$address" "$mac" "$state" "$iface" >> "$output"
    done

    if [ ! -s "$output" ] && [ -r /proc/net/arp ]; then
        "$SCGKEG_AWK" -v iface="$iface" 'NR > 1 && $6 == iface && $4 != "00:00:00:00:00:00" { print $1 "|" $4 "|ARP|" iface }' \
            /proc/net/arp >> "$output" 2>/dev/null || true
    fi

    # Stable deduplication prevents simultaneous ip-neigh and ARP records from
    # appearing as separate devices. Keep the first observed state.
    if [ -s "$output" ]; then
        "$SCGKEG_AWK" -F'|' '!seen[$1 FS $2]++' "$output" > "${output}.dedup" 2>/dev/null && \
            "$SCGKEG_MV" -f "${output}.dedup" "$output" 2>/dev/null || true
    fi
    return 0
}

reconcile() {
    iface=$(select_iface 2>/dev/null) || {
        rm -f "$ACTIVE_IFACE_FILE" "$CLIENTS_FILE" 2>/dev/null || true
        scgkeg_warn "no hotspot interface detected"
        return 1
    }

    if ! scgkeg_valid_iface "$iface"; then
        scgkeg_error "interface validation failed"
        return 1
    fi

    printf '%s\n' "$iface" > "${ACTIVE_IFACE_FILE}.new" || return 1
    "$SCGKEG_MV" -f "${ACTIVE_IFACE_FILE}.new" "$ACTIVE_IFACE_FILE" 2>/dev/null || return 1
    chmod 0600 "$ACTIVE_IFACE_FILE" 2>/dev/null || true

    collect_clients "$iface" "$DISCOVERY_TMP" || {
        rm -f "$DISCOVERY_TMP" 2>/dev/null || true
        return 1
    }
    "$SCGKEG_MV" -f "$DISCOVERY_TMP" "$CLIENTS_FILE" 2>/dev/null || return 1
    chmod 0600 "$CLIENTS_FILE" 2>/dev/null || true
    scgkeg_log "hotspot reconciled: iface=$iface clients=$(wc -l < "$CLIENTS_FILE" 2>/dev/null || printf 0)"
    return 0
}

show_status() {
    iface=$(select_iface 2>/dev/null || true)
    printf 'Interface: %s\n' "${iface:-<none>}"
    if [ -n "$iface" ]; then
        printf 'Link:\n'
        "$SCGKEG_IP" link show dev "$iface" 2>/dev/null | "$SCGKEG_SED" -n '1p'
        collect_clients "$iface" "$DISCOVERY_TMP" 2>/dev/null || true
        printf 'Clients: %s\n' "$(wc -l < "$DISCOVERY_TMP" 2>/dev/null || printf 0)"
        "$SCGKEG_CAT" "$DISCOVERY_TMP" 2>/dev/null || true
        rm -f "$DISCOVERY_TMP" 2>/dev/null || true
    fi
}

case "${1:-reconcile}" in
    detect)
        select_iface || exit 1
        ;;
    list)
        iface=$(select_iface) || exit 1
        collect_clients "$iface" "$DISCOVERY_TMP" || exit 1
        "$SCGKEG_CAT" "$DISCOVERY_TMP"
        rm -f "$DISCOVERY_TMP" 2>/dev/null || true
        ;;
    reconcile)
        reconcile
        ;;
    status)
        show_status
        ;;
    *)
        printf 'Usage: %s {detect|list|reconcile|status}\n' "$0" >&2
        exit 2
        ;;
esac
