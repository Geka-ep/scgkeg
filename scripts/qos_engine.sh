#!/system/bin/sh
# SCGKEG — ownership-aware Linux traffic-control engine
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# Commands:
#   reconcile                  re-apply saved policy if the interface is ready
#   apply-global RATE [IFACE]  apply a global TBF policy
#   clear-global               remove only SCGKEG-owned global state
#   apply-device IP RATE IFACE apply a per-device HTB class
#   remove-device IP           remove a recorded per-device class
#   cleanup                    remove recorded SCGKEG-owned rules
#   status                     show verified qdisc state
#
# Safety model: this script never flushes an interface blindly. It records the
# exact interface and class/qdisc handles it creates and removes only those
# records. A pre-existing foreign root qdisc is not overwritten.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCGKEG_ROOT="$ROOTDIR"
export SCGKEG_ROOT

COMMON="$ROOTDIR/scripts/common.sh"
if [ ! -f "$COMMON" ]; then
    printf 'qos_engine.sh: common.sh is missing\n' >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$COMMON" || exit 1

scgkeg_init_state || exit 1

POLICY_FILE="$SCGKEG_DATA_DIR/global.conf"
DEVICE_FILE="$SCGKEG_DATA_DIR/qos.devices"
OWNER_FILE="$SCGKEG_DATA_DIR/qos.owner"
ERROR_FILE="$SCGKEG_DATA_DIR/qos.error"

write_error() {
    message="$*"
    printf '%s\n' "$message" > "${ERROR_FILE}.new" 2>/dev/null || true
    "$SCGKEG_MV" -f "${ERROR_FILE}.new" "$ERROR_FILE" 2>/dev/null || true
    scgkeg_error "$message"
}

clear_error() {
    rm -f "$ERROR_FILE" 2>/dev/null || true
}

require_tc() {
    scgkeg_require_root || return 1
    if [ ! -x "$SCGKEG_TC" ]; then
        write_error "tc is missing or not executable: $SCGKEG_TC"
        return 1
    fi
    if [ ! -x "$SCGKEG_IP" ]; then
        write_error "ip is missing or not executable: $SCGKEG_IP"
        return 1
    fi
    return 0
}

iface_from_state() {
    if [ -f "$SCGKEG_RUN_DIR/active_iface" ]; then
        iface=$(scgkeg_trim "$($SCGKEG_CAT "$SCGKEG_RUN_DIR/active_iface" 2>/dev/null)")
        if scgkeg_iface_exists "$iface"; then
            printf '%s\n' "$iface"
            return 0
        fi
    fi
    hotspot="$ROOTDIR/scripts/hotspot.sh"
    if [ -f "$hotspot" ]; then
        iface=$("$hotspot" detect 2>/dev/null || true)
        if scgkeg_iface_exists "$iface"; then
            printf '%s\n' "$iface"
            return 0
        fi
    fi
    return 1
}

root_is_scgkeg_owned() {
    iface="$1"
    [ -f "$OWNER_FILE" ] || return 1
    "$SCGKEG_GREP" -q "^iface=${iface}$" "$OWNER_FILE" 2>/dev/null || return 1
    "$SCGKEG_GREP" -q '^root=1:$' "$OWNER_FILE" 2>/dev/null
}

save_owner() {
    iface="$1"
    kind="$2"
    printf 'iface=%s\nroot=1:\nkind=%s\n' "$iface" "$kind" > "${OWNER_FILE}.new" || return 1
    "$SCGKEG_MV" -f "${OWNER_FILE}.new" "$OWNER_FILE" 2>/dev/null || return 1
    chmod 0600 "$OWNER_FILE" 2>/dev/null || true
}

root_qdisc_line() {
    iface="$1"
    "$SCGKEG_TC" qdisc show dev "$iface" 2>/dev/null | "$SCGKEG_SED" -n '1p'
}

apply_global() {
    rate="$1"
    iface="${2:-$(iface_from_state 2>/dev/null || true)}"
    [ -n "$iface" ] || { write_error "no hotspot interface available"; return 1; }
    scgkeg_iface_exists "$iface" || { write_error "interface does not exist: $iface"; return 1; }
    tc_rate=$(scgkeg_rate_tc "$rate") || { write_error "invalid rate: $rate"; return 1; }
    kbps=$(scgkeg_rate_kbps "$rate") || { write_error "invalid rate: $rate"; return 1; }
    require_tc || return 1

    existing=$(root_qdisc_line "$iface")
    if [ -n "$existing" ] && ! root_is_scgkeg_owned "$iface"; then
        write_error "refusing to replace foreign root qdisc on $iface: $existing"
        return 1
    fi

    if root_is_scgkeg_owned "$iface"; then
        "$SCGKEG_TC" qdisc replace dev "$iface" root handle 1: tbf rate "$tc_rate" burst 16kbit latency 200ms 2>"$ERROR_FILE" || {
            write_error "failed to replace SCGKEG root qdisc on $iface"
            return 1
        }
    else
        "$SCGKEG_TC" qdisc add dev "$iface" root handle 1: tbf rate "$tc_rate" burst 16kbit latency 200ms 2>"$ERROR_FILE" || {
            write_error "failed to add SCGKEG root qdisc on $iface"
            return 1
        }
    fi

    verified=$(root_qdisc_line "$iface")
    case "$verified" in
        *' tbf '*|*' tbf '* ) : ;;
        *)
            write_error "tc verification failed on $iface after applying $kbps kps"
            return 1
            ;;
    esac

    save_owner "$iface" global || { write_error "could not save QoS ownership state"; return 1; }
    printf 'LIMIT_KPS=%s\nLIMIT_KBIT=%s\nIFACE=%s\nMODE=global\nTS=%s\n' \
        "$kbps" "$tc_rate" "$iface" "$(scgkeg_now)" > "${POLICY_FILE}.new" || return 1
    "$SCGKEG_MV" -f "${POLICY_FILE}.new" "$POLICY_FILE" 2>/dev/null || return 1
    chmod 0600 "$POLICY_FILE" 2>/dev/null || true
    clear_error
    scgkeg_log "global QoS applied: iface=$iface rate=${kbps}kps qdisc=tbf"
    printf 'Applied global limit: %skbit/s on %s\n' "$kbps" "$iface"
    return 0
}

clear_global() {
    require_tc || return 1
    [ -f "$OWNER_FILE" ] || { rm -f "$POLICY_FILE"; return 0; }
    iface=$(scgkeg_get_config "$OWNER_FILE" iface 2>/dev/null || true)
    if [ -n "$iface" ] && root_is_scgkeg_owned "$iface" && scgkeg_iface_exists "$iface"; then
        "$SCGKEG_TC" qdisc del dev "$iface" root 2>/dev/null || {
            write_error "failed to remove SCGKEG root qdisc from $iface"
            return 1
        }
        scgkeg_log "global QoS removed: iface=$iface"
    fi
    rm -f "$OWNER_FILE" "$POLICY_FILE" "$ERROR_FILE" 2>/dev/null || true
    return 0
}

class_minor_for_ip() {
    address="$1"
    last=$(printf '%s\n' "$address" | "$SCGKEG_AWK" -F. '{print $4}')
    if ! scgkeg_valid_uint "$last"; then
        return 1
    fi
    minor=$((100 + (last % 100)))
    printf '%s\n' "$minor"
}

apply_device() {
    address="$1"
    rate="$2"
    iface="$3"
    case "$address" in
        ''|*:*|*[!0-9.]* ) write_error "per-device IPv4 address required: $address"; return 1 ;;
    esac
    iface="${iface:-$(iface_from_state 2>/dev/null || true)}"
    scgkeg_iface_exists "$iface" || { write_error "interface does not exist: $iface"; return 1; }
    kbps=$(scgkeg_rate_kbps "$rate") || { write_error "invalid device rate: $rate"; return 1; }
    require_tc || return 1

    if ! root_is_scgkeg_owned "$iface"; then
        # Do not replace a foreign root qdisc. Device classes require an owned
        # HTB hierarchy and will be implemented after the global policy exists.
        write_error "device shaping requires an SCGKEG-owned root qdisc on $iface"
        return 1
    fi

    # TBF is a leaf root qdisc and cannot safely host device classes. Refuse
    # rather than silently pretending a per-device rule was installed.
    qdisc=$(root_qdisc_line "$iface")
    case "$qdisc" in
        *' htb '*|*' htb '*) : ;;
        *) write_error "per-device shaping unavailable while root qdisc is not HTB"; return 1 ;;
    esac

    minor=$(class_minor_for_ip "$address") || { write_error "cannot derive class for $address"; return 1; }
    classid="1:$minor"
    tc_rate="${kbps}kbit"
    "$SCGKEG_TC" class replace dev "$iface" parent 1: classid "$classid" htb rate "$tc_rate" ceil "$tc_rate" 2>"$ERROR_FILE" || {
        write_error "failed to install device class $classid for $address"
        return 1
    }
    "$SCGKEG_TC" filter replace dev "$iface" parent 1: protocol ip pref "$minor" u32 \
        match ip dst "$address"/32 flowid "$classid" 2>>"$ERROR_FILE" || {
        "$SCGKEG_TC" class del dev "$iface" classid "$classid" 2>/dev/null || true
        write_error "failed to install device filter for $address"
        return 1
    }
    "$SCGKEG_AWK" -F'|' -v ip="$address" '$1 != ip' "$DEVICE_FILE" 2>/dev/null > "${DEVICE_FILE}.new" || :
    printf '%s|%s|%s|%s\n' "$address" "$kbps" "$classid" "$iface" >> "${DEVICE_FILE}.new"
    "$SCGKEG_MV" -f "${DEVICE_FILE}.new" "$DEVICE_FILE" 2>/dev/null || return 1
    chmod 0600 "$DEVICE_FILE" 2>/dev/null || true
    clear_error
    scgkeg_log "device QoS applied: ip=$address rate=${kbps}kps iface=$iface class=$classid"
    printf 'Applied device limit: %skbit/s for %s on %s\n' "$kbps" "$address" "$iface"
}

remove_device() {
    address="$1"
    require_tc || return 1
    [ -f "$DEVICE_FILE" ] || return 0
    found=0
    : > "${DEVICE_FILE}.new" || return 1
    while IFS='|' read -r dip dkps dclass dif; do
        [ -n "$dip" ] || continue
        if [ "$dip" = "$address" ]; then
            found=1
            if scgkeg_iface_exists "$dif"; then
                "$SCGKEG_TC" filter del dev "$dif" parent 1: pref "${dclass#1:}" u32 2>/dev/null || true
                "$SCGKEG_TC" class del dev "$dif" classid "$dclass" 2>/dev/null || true
            fi
            scgkeg_log "device QoS removed: ip=$address class=$dclass iface=$dif"
        else
            printf '%s|%s|%s|%s\n' "$dip" "$dkps" "$dclass" "$dif" >> "${DEVICE_FILE}.new"
        fi
    done < "$DEVICE_FILE"
    "$SCGKEG_MV" -f "${DEVICE_FILE}.new" "$DEVICE_FILE" 2>/dev/null || return 1
    return "$found"
}

reconcile() {
    [ -f "$POLICY_FILE" ] || return 0
    rate=$(scgkeg_get_config "$POLICY_FILE" LIMIT_KPS 2>/dev/null || true)
    iface=$(scgkeg_get_config "$POLICY_FILE" IFACE 2>/dev/null || true)
    [ -n "$rate" ] || return 0
    apply_global "$rate" "$iface"
}

cleanup() {
    if [ -f "$DEVICE_FILE" ]; then
        while IFS='|' read -r dip dkps dclass dif; do
            [ -n "$dif" ] || continue
            if scgkeg_iface_exists "$dif"; then
                "$SCGKEG_TC" filter del dev "$dif" parent 1: pref "${dclass#1:}" u32 2>/dev/null || true
                "$SCGKEG_TC" class del dev "$dif" classid "$dclass" 2>/dev/null || true
            fi
        done < "$DEVICE_FILE"
    fi
    clear_global
    rm -f "$DEVICE_FILE" "$ERROR_FILE" 2>/dev/null || true
    return 0
}

status() {
    iface=$(scgkeg_get_config "$POLICY_FILE" IFACE 2>/dev/null || true)
    printf 'Interface: %s\n' "${iface:-<none>}"
    printf 'Saved policy: %s\n' "$(scgkeg_get_config "$POLICY_FILE" LIMIT_KPS 2>/dev/null || printf '<none>')"
    if [ -n "$iface" ] && scgkeg_iface_exists "$iface" && [ -x "$SCGKEG_TC" ]; then
        printf 'Verified qdisc:\n'
        "$SCGKEG_TC" -s qdisc show dev "$iface" 2>/dev/null | "$SCGKEG_SED" -n '1,20p'
    else
        printf 'Verified qdisc: unavailable\n'
    fi
    [ -f "$ERROR_FILE" ] && { printf 'Last error: '; "$SCGKEG_CAT" "$ERROR_FILE"; }
}

case "${1:-status}" in
    reconcile) reconcile ;;
    apply-global) apply_global "$2" "$3" ;;
    clear-global) clear_global ;;
    apply-device) apply_device "$2" "$3" "$4" ;;
    remove-device) remove_device "$2" ;;
    cleanup) cleanup ;;
    status) status ;;
    *) printf 'Usage: %s {reconcile|apply-global|clear-global|apply-device|remove-device|cleanup|status}\n' "$0" >&2; exit 2 ;;
esac
