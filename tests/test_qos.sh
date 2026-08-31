#!/system/bin/sh
# SCGKEG QoS engine tests
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG

set -u

TEST_ROOT=${0%/*}
PROJECT_ROOT=${TEST_ROOT%/*}
QOS="$PROJECT_ROOT/scripts/qos_engine.sh"
TMP_DIR="${TMPDIR:-/data/local/tmp}/scgkeg-qos-test.$$"
STATE_DIR="$TMP_DIR/state"
FAKE_BIN="$TMP_DIR/bin"
FAKE_TC="$FAKE_BIN/tc"
FAKE_IP="$FAKE_BIN/ip"
FAKE_ID="$FAKE_BIN/id"
TC_STATE="$TMP_DIR/tc.state"

fail() { printf 'FAIL: %s\n' "$*" >&2; rm -rf "$TMP_DIR" 2>/dev/null || true; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }
assert_eq() { [ "$1" = "$2" ] || fail "$3 (expected '$2', got '$1')"; }

mkdir -p "$FAKE_BIN" "$STATE_DIR" || fail "cannot create temporary test directory"
trap 'rm -rf "$TMP_DIR" 2>/dev/null || true' EXIT INT TERM

cat > "$FAKE_ID" <<'EOF'
#!/system/bin/sh
[ "$1" = "-u" ] && { printf '0\n'; exit 0; }
printf 'root\n'
EOF

cat > "$FAKE_IP" <<'EOF'
#!/system/bin/sh
case "$*" in
  "link show dev wlan1"|"link show wlan1") exit 0 ;;
  *) exit 1 ;;
esac
EOF

cat > "$FAKE_TC" <<'EOF'
#!/system/bin/sh
state="__TC_STATE__"
case "$*" in
  "qdisc show dev wlan1") [ -f "$state" ] && cat "$state"; exit 0 ;;
  "qdisc add dev wlan1 root handle 1: tbf"*) printf '%s\n' 'qdisc tbf 1: root rate 512kbit' > "$state"; exit 0 ;;
  "qdisc replace dev wlan1 root handle 1: tbf"*) printf '%s\n' 'qdisc tbf 1: root rate 512kbit' > "$state"; exit 0 ;;
  "qdisc del dev wlan1 root") rm -f "$state"; exit 0 ;;
  *) exit 0 ;;
esac
EOF
sed "s#__TC_STATE__#$TC_STATE#g" "$FAKE_TC" > "$FAKE_TC.new" && mv "$FAKE_TC.new" "$FAKE_TC"
chmod 0755 "$FAKE_ID" "$FAKE_IP" "$FAKE_TC" || fail "cannot install fake commands"

run_qos() {
    SCGKEG_STATE_DIR="$STATE_DIR" \
    SCGKEG_CONFIG_DIR="$STATE_DIR/config" \
    SCGKEG_DATA_DIR="$STATE_DIR/data" \
    SCGKEG_RUN_DIR="$STATE_DIR/run" \
    SCGKEG_LOG_DIR="$STATE_DIR/log" \
    SCGKEG_LOG_FILE="$STATE_DIR/log/test.log" \
    SCGKEG_IP="$FAKE_IP" \
    SCGKEG_TC="$FAKE_TC" \
    SCGKEG_ID="$FAKE_ID" \
        /system/bin/sh "$QOS" "$@"
}

run_qos apply-global 512 wlan1 >/dev/null || fail "owned global policy should apply"
[ -f "$STATE_DIR/data/global.conf" ] || fail "global policy file was not created"
[ -f "$STATE_DIR/data/qos.owner" ] || fail "ownership file was not created"
assert_eq "$(grep '^LIMIT_KPS=' "$STATE_DIR/data/global.conf" | cut -d= -f2)" "512" "saved global rate"
pass "global policy application and ownership recording"

run_qos apply-global 1024 wlan1 >/dev/null || fail "owned policy replacement should apply"
assert_eq "$(grep '^LIMIT_KPS=' "$STATE_DIR/data/global.conf" | cut -d= -f2)" "1024" "replaced global rate"
pass "idempotent owned policy replacement"

rm -f "$STATE_DIR/data/qos.owner" "$STATE_DIR/data/global.conf"
printf '%s\n' 'qdisc fq_codel 0: root' > "$TC_STATE"
if run_qos apply-global 512 wlan1 >/dev/null 2>&1; then
    fail "foreign root qdisc must not be replaced"
fi
pass "foreign qdisc protection"

rm -f "$TC_STATE"
run_qos clear-global >/dev/null || fail "clear without owned qdisc should be harmless"
pass "safe clear with no ownership state"

if run_qos apply-global 'not-a-rate' wlan1 >/dev/null 2>&1; then
    fail "invalid rate must be rejected"
fi
pass "rate validation"

printf 'All QoS tests passed.\n'
exit 0
