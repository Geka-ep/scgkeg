#!/system/bin/sh
# SCGKEG — traffic analytics and bounded history
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG
#
# Commands:
#   sample                 collect one interface traffic sample
#   status                 show latest sample and calculated rate
#   history [daily|raw]    print retained history
#   prune                  apply retention limits
#
# This layer records interface counters supplied by the kernel. It does not
# infer per-device usage from aggregate counters and never presents aggregate
# values as device-specific measurements.

MODDIR=${0%/*}
ROOTDIR=${MODDIR%/*}
SCGKEG_ROOT="$ROOTDIR"
export SCGKEG_ROOT

COMMON="$ROOTDIR/scripts/common.sh"
HOTSPOT="$ROOTDIR/scripts/hotspot.sh"
if [ ! -f "$COMMON" ]; then
    printf 'analytics.sh: common.sh is missing\n' >&2
    exit 1
fi
# shellcheck disable=SC1090
. "$COMMON" || exit 1
scgkeg_init_state || exit 1

RAW_FILE="$SCGKEG_DATA_DIR/analytics.samples"
DAILY_FILE="$SCGKEG_DATA_DIR/analytics.daily"
LAST_FILE="$SCGKEG_RUN_DIR/analytics.last"
RETENTION_RAW=86400
RETENTION_DAILY=2592000

iface_from_state() {
    iface=$(scgkeg_get_config "$SCGKEG_RUN_DIR/active_iface" iface 2>/dev/null || true)
    # active_iface is a plain file, not KEY=value.
    if [ -f "$SCGKEG_RUN_DIR/active_iface" ]; then
        iface=$(scgkeg_trim "$($SCGKEG_CAT "$SCGKEG_RUN_DIR/active_iface" 2>/dev/null)")
        scgkeg_iface_exists "$iface" && { printf '%s\n' "$iface"; return 0; }
    fi
    if [ -f "$HOTSPOT" ]; then
        iface=$("$HOTSPOT" detect 2>/dev/null || true)
        scgkeg_iface_exists "$iface" && { printf '%s\n' "$iface"; return 0; }
    fi
    return 1
}

read_counters() {
    iface="$1"
    rx_file="/sys/class/net/$iface/statistics/rx_bytes"
    tx_file="/sys/class/net/$iface/statistics/tx_bytes"
    [ -r "$rx_file" ] && [ -r "$tx_file" ] || return 1
    rx=$("$SCGKEG_CAT" "$rx_file" 2>/dev/null)
    tx=$("$SCGKEG_CAT" "$tx_file" 2>/dev/null)
    scgkeg_valid_uint "$rx" || return 1
    scgkeg_valid_uint "$tx" || return 1
    printf '%s|%s\n' "$rx" "$tx"
}

prune() {
    now=$(scgkeg_now)
    if [ -f "$RAW_FILE" ]; then
        "$SCGKEG_AWK" -F'|' -v cutoff=$((now - RETENTION_RAW)) 'NF >= 4 && $1 >= cutoff' "$RAW_FILE" > "${RAW_FILE}.new" 2>/dev/null || true
        [ -f "${RAW_FILE}.new" ] && "$SCGKEG_MV" -f "${RAW_FILE}.new" "$RAW_FILE" 2>/dev/null || true
    fi
    if [ -f "$DAILY_FILE" ]; then
        "$SCGKEG_AWK" -F'|' -v cutoff=$((now - RETENTION_DAILY)) 'NF >= 5 && $1 >= cutoff' "$DAILY_FILE" > "${DAILY_FILE}.new" 2>/dev/null || true
        [ -f "${DAILY_FILE}.new" ] && "$SCGKEG_MV" -f "${DAILY_FILE}.new" "$DAILY_FILE" 2>/dev/null || true
    fi
}

sample() {
    iface=$(iface_from_state 2>/dev/null || true)
    [ -n "$iface" ] || { scgkeg_warn "analytics sample skipped: no hotspot interface"; return 1; }
    counters=$(read_counters "$iface" 2>/dev/null) || {
        scgkeg_warn "analytics sample skipped: counters unavailable for $iface"
        return 1
    }
    rx=${counters%%|*}
    tx=${counters#*|}
    now=$(scgkeg_now)
    printf '%s|%s|%s|%s\n' "$now" "$iface" "$rx" "$tx" >> "$RAW_FILE" || return 1

    # Aggregate only the counter deltas observed since the previous sample.
    if [ -f "$LAST_FILE" ]; then
        IFS='|' read -r last_ts last_iface last_rx last_tx < "$LAST_FILE"
        if [ "$last_iface" = "$iface" ] && scgkeg_valid_uint "$last_ts" && \
            scgkeg_valid_uint "$last_rx" && scgkeg_valid_uint "$last_tx" && [ "$now" -gt "$last_ts" ]; then
            elapsed=$((now - last_ts))
            [ "$elapsed" -gt 0 ] || elapsed=1
            case "$rx" in ''|*[!0-9]*) rx_delta=0 ;; *) [ "$rx" -ge "$last_rx" ] && rx_delta=$((rx-last_rx)) || rx_delta=0 ;; esac
            case "$tx" in ''|*[!0-9]*) tx_delta=0 ;; *) [ "$tx" -ge "$last_tx" ] && tx_delta=$((tx-last_tx)) || tx_delta=0 ;; esac
            rx_rate=$((rx_delta * 8 / elapsed))
            tx_rate=$((tx_delta * 8 / elapsed))
            day=$(date -d "@$now" '+%Y-%m-%d' 2>/dev/null || date '+%Y-%m-%d')
            printf '%s|%s|%s|%s|%s|%s\n' "$now" "$day" "$iface" "$rx_delta" "$tx_delta" "$elapsed" >> "$DAILY_FILE" || true
        fi
    fi
    printf '%s|%s|%s|%s\n' "$now" "$iface" "$rx" "$tx" > "${LAST_FILE}.new" || return 1
    "$SCGKEG_MV" -f "${LAST_FILE}.new" "$LAST_FILE" 2>/dev/null || return 1
    chmod 0600 "$RAW_FILE" "$DAILY_FILE" "$LAST_FILE" 2>/dev/null || true
    prune
    scgkeg_log "analytics sample: iface=$iface rx=$rx tx=$tx"
    printf 'Sampled %s\n' "$iface"
}

status() {
    if [ -f "$LAST_FILE" ]; then
        IFS='|' read -r ts iface rx tx < "$LAST_FILE"
        printf 'Interface: %s\nTimestamp: %s\nRX bytes: %s\nTX bytes: %s\n' "$iface" "$ts" "$rx" "$tx"
    else
        printf 'No analytics samples recorded.\n'
    fi
    printf 'Raw samples: %s\nDaily aggregates: %s\n' \
        "$(wc -l < "$RAW_FILE" 2>/dev/null || printf 0)" \
        "$(wc -l < "$DAILY_FILE" 2>/dev/null || printf 0)"
}

case "${1:-status}" in
    sample) sample ;;
    status) status ;;
    history)
        case "${2:-raw}" in
            daily) "$SCGKEG_CAT" "$DAILY_FILE" 2>/dev/null || true ;;
            raw) "$SCGKEG_CAT" "$RAW_FILE" 2>/dev/null || true ;;
            *) printf 'Usage: %s history {raw|daily}\n' "$0" >&2; exit 2 ;;
        esac
        ;;
    prune) prune ;;
    *) printf 'Usage: %s {sample|status|history|prune}\n' "$0" >&2; exit 2 ;;
esac
