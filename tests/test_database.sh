#!/system/bin/sh
# SCGKEG database persistence tests
# Author: GEKA (@GEKA_EP)
# Channel: https://t.me/SCGKEG

set -u

TEST_ROOT=${0%/*}
PROJECT_ROOT=${TEST_ROOT%/*}
DATABASE="$PROJECT_ROOT/scripts/database.sh"
TMP_DIR="${TMPDIR:-/data/local/tmp}/scgkeg-database-test.$$"
STATE_DIR="$TMP_DIR/state"

fail() { printf 'FAIL: %s\n' "$*" >&2; rm -rf "$TMP_DIR" 2>/dev/null || true; exit 1; }
pass() { printf 'PASS: %s\n' "$*"; }
assert_eq() { [ "$1" = "$2" ] || fail "$3 (expected '$2', got '$1')"; }

mkdir -p "$TMP_DIR" || fail "cannot create temporary test directory"
trap 'rm -rf "$TMP_DIR" 2>/dev/null || true' EXIT INT TERM

run_db() {
    SCGKEG_STATE_DIR="$STATE_DIR" \
    SCGKEG_CONFIG_DIR="$STATE_DIR/config" \
    SCGKEG_DATA_DIR="$STATE_DIR/data" \
    SCGKEG_RUN_DIR="$STATE_DIR/run" \
    SCGKEG_LOG_DIR="$STATE_DIR/log" \
    SCGKEG_LOG_FILE="$STATE_DIR/log/test.log" \
        /system/bin/sh "$DATABASE" "$@"
}

run_db init || fail "database init returned non-zero"
[ -f "$STATE_DIR/config/schema.version" ] || fail "schema marker was not created"
[ -f "$STATE_DIR/data/global.conf" ] || fail "global state file was not created"
pass "database initialization"

run_db set global LIMIT_KPS 512 || fail "set failed"
value=$(run_db get global LIMIT_KPS 2>/dev/null) || fail "get failed"
assert_eq "$value" "512" "stored numeric value"
pass "set/get value"

run_db set global DESCRIPTION 'safe value | with separators' || fail "special value set failed"
value=$(run_db get global DESCRIPTION 2>/dev/null) || fail "special value get failed"
assert_eq "$value" 'safe value | with separators' "escaped separator value"
pass "safe value escaping"

run_db set global LIMIT_KPS 1024 || fail "replacement set failed"
value=$(run_db get global LIMIT_KPS 2>/dev/null) || fail "replacement get failed"
assert_eq "$value" "1024" "replacement should leave one key"
count=$(grep -c '^LIMIT_KPS=' "$STATE_DIR/data/global.conf" 2>/dev/null || printf 0)
assert_eq "$count" "1" "replacement should not duplicate keys"
pass "atomic key replacement"

run_db delete global DESCRIPTION || fail "delete failed"
if run_db get global DESCRIPTION >/dev/null 2>&1; then fail "deleted key is still readable"; fi
pass "key deletion"

run_db backup || fail "backup failed"
backup=$(ls -1dt "$STATE_DIR/backup"/* 2>/dev/null | sed -n '1p')
[ -d "$backup" ] || fail "backup directory was not created"
pass "backup creation"

printf 'CORRUPTED=1\n' > "$STATE_DIR/data/global.conf" || fail "cannot simulate corruption"
run_db repair || fail "repair failed"
value=$(run_db get global LIMIT_KPS 2>/dev/null) || fail "repaired key unavailable"
assert_eq "$value" "1024" "repair should restore backed-up state"
pass "backup repair"

printf 'All database tests passed.\n'
exit 0
