#!/system/bin/sh
# SCGKEG interface detection tests
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG

set -u

TEST_ROOT=${0%/*}
PROJECT_ROOT=${TEST_ROOT%/*}
HOTSPOT="$PROJECT_ROOT/scripts/hotspot.sh"
TMP_DIR="${TMPDIR:-/data/local/tmp}/scgkeg-interface-test.$$"
STATE_DIR="$TMP_DIR/state"
FAKE_IP="$TMP_DIR/ip"

fail() { printf 'FAIL: %s\n' "$*" >&2; rm -rf "$TMP_DIR" 2>/dev/null || true; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }
assert_eq() { [ "$1" = "$2" ] || fail "$3 (expected '$2', got '$1')"; }

mkdir -p "$TMP_DIR" "$STATE_DIR" || fail "cannot create temporary test directory"
trap 'rm -rf "$TMP_DIR" 2>/dev/null || true' EXIT INT TERM

cat > "$FAKE_IP" <<'EOF'
#!/system/bin/sh
case "$*" in
  "-o -4 addr show")
    printf '3: wlan1    inet 192.168.43.1/24 brd 192.168.43.255 scope global wlan1\n'
    printf '4: wlan0    inet 100.64.1.1/24 scope global wlan0\n'
    ;;
  "link show dev wlan1"|"link show wlan1") exit 0 ;;
  "link show dev wlan0"|"link show wlan0") exit 0 ;;
  "-o link show")
    printf '3: wlan1: <BROADCAST,UP> mtu 1500\n'
    ;;
  *) exit 1 ;;
esac
EOF
chmod 0755 "$FAKE_IP" || fail "cannot create fake ip command"

SCGKEG_STATE_DIR="$STATE_DIR" \
SCGKEG_CONFIG_DIR="$STATE_DIR/config" \
SCGKEG_DATA_DIR="$STATE_DIR/data" \
SCGKEG_RUN_DIR="$STATE_DIR/run" \
SCGKEG_LOG_DIR="$STATE_DIR/log" \
SCGKEG_LOG_FILE="$STATE_DIR/log/test.log" \
SCGKEG_IP="$FAKE_IP" \
SCGKEG_TC="/bin/false" \
    iface=$(/system/bin/sh "$HOTSPOT" detect 2>/dev/null) || fail "detect command returned non-zero"
assert_eq "$iface" "wlan1" "private hotspot address should be preferred"
pass "private IPv4 hotspot interface detection"

# Ensure an interface with an invalid-looking name is never selected by the
# fallback parser. The production validator rejects characters outside its
# documented interface-name set.
cat > "$FAKE_IP" <<'EOF'
#!/system/bin/sh
case "$*" in
  "-o -4 addr show") exit 0 ;;
  "-o link show") printf '8: wlan0@bad: <BROADCAST> mtu 1500\n' ;;
  "link show dev wlan0"|"link show wlan0") exit 0 ;;
  *) exit 1 ;;
esac
EOF
chmod 0755 "$FAKE_IP" || fail "cannot update fake ip command"
SCGKEG_STATE_DIR="$STATE_DIR" \
SCGKEG_CONFIG_DIR="$STATE_DIR/config" \
SCGKEG_DATA_DIR="$STATE_DIR/data" \
SCGKEG_RUN_DIR="$STATE_DIR/run" \
SCGKEG_LOG_DIR="$STATE_DIR/log" \
SCGKEG_LOG_FILE="$STATE_DIR/log/test.log" \
SCGKEG_IP="$FAKE_IP" \
SCGKEG_TC="/bin/false" \
    iface=$(/system/bin/sh "$HOTSPOT" detect 2>/dev/null) || fail "fallback should select known wlan0"
assert_eq "$iface" "wlan0" "known interface fallback should be used"
pass "known-name fallback and interface validation"

printf 'All interface detection tests passed.\n'
exit 0
