#!/usr/bin/env bash
# Automated test suite for https-time-sync.
# Runs completely offline using mocked curl/date/timedatectl/fake-hwclock binaries.
#
# Author: Artur Frangian
# SPDX-License-Identifier: MIT

set -euo pipefail

REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SCRIPT="${REPO_ROOT}/bin/https-time-sync"
REAL_DATE="$(command -v date)"

TMP_ROOT="$(mktemp -d)"
trap 'rm -rf "$TMP_ROOT"' EXIT

PASS_COUNT=0
FAIL_COUNT=0

pass() {
    PASS_COUNT=$(( PASS_COUNT + 1 ))
    printf '  [PASS] %s\n' "$1"
}

fail() {
    FAIL_COUNT=$(( FAIL_COUNT + 1 ))
    printf '  [FAIL] %s\n' "$1" >&2
}

assert_eq() {
    local expected="$1"
    local actual="$2"
    local label="$3"
    if [[ "$expected" == "$actual" ]]; then
        pass "$label"
    else
        fail "$label (expected='$expected', actual='$actual')"
    fi
}

assert_contains() {
    local haystack="$1"
    local needle="$2"
    local label="$3"
    if [[ "$haystack" == *"$needle"* ]]; then
        pass "$label"
    else
        fail "$label (expected output to contain '$needle'; got: $haystack)"
    fi
}

assert_not_contains() {
    local haystack="$1"
    local needle="$2"
    local label="$3"
    if [[ "$haystack" != *"$needle"* ]]; then
        pass "$label"
    else
        fail "$label (expected output NOT to contain '$needle'; got: $haystack)"
    fi
}

# Create a fresh mock sandbox directory with mock binaries on PATH
setup_sandbox() {
    local name="$1"
    SANDBOX="${TMP_ROOT}/${name}"
    MOCK_BIN="${SANDBOX}/bin"
    mkdir -p "$MOCK_BIN"

    STAMP_PATH="${SANDBOX}/https-time-sync.stamp"
    LOCK_PATH="${SANDBOX}/https-time-sync.lock"
    CFG_PATH="${SANDBOX}/https-time-sync.conf"
    CLOCK_STATE="${SANDBOX}/clock_epoch"
    SET_LOG="${SANDBOX}/date_set.log"
    CURL_LOG="${SANDBOX}/curl.log"
    FHW_LOG="${SANDBOX}/fake_hwclock.log"
    MONO_STATE="${SANDBOX}/mono_cs"
    NTP_STATE="${SANDBOX}/ntp_synced"

    printf '1700000000\n' > "$CLOCK_STATE"
    printf '10000\n' > "$MONO_STATE"
    printf 'no\n' > "$NTP_STATE"
    : > "$SET_LOG"
    : > "$CURL_LOG"
    : > "$FHW_LOG"

    # Mock date: delegates -d parsing to real GNU date; intercepts +%s and -s "@epoch"
    cat > "${MOCK_BIN}/date" <<EOF
#!/usr/bin/env bash
set -euo pipefail
REAL_DATE="${REAL_DATE}"
CLOCK_STATE="${CLOCK_STATE}"
SET_LOG="${SET_LOG}"
FAIL_SET="${SANDBOX}/fail_date_set"

args=("\$@")
for (( i = 0; i < \${#args[@]}; i++ )); do
    if [[ "\${args[\$i]}" == "-s" ]]; then
        target="\${args[\$(( i + 1 ))]}"
        if [[ -f "\$FAIL_SET" ]]; then
            echo "date: cannot set date: Operation not permitted" >&2
            exit 1
        fi
        epoch="\${target#@}"
        printf '%s\n' "\$epoch" > "\$CLOCK_STATE"
        printf '%s\n' "\$epoch" >> "\$SET_LOG"
        exit 0
    fi
done

# Intercept bare current-time +%s queries so tests control the simulated system clock
if [[ "\$*" == "-u +%s" || "\$*" == "+%s" ]]; then
    cat "\$CLOCK_STATE"
    exit 0
fi

exec "\$REAL_DATE" "\$@"
EOF
    chmod +x "${MOCK_BIN}/date"

    # Mock timedatectl
    cat > "${MOCK_BIN}/timedatectl" <<EOF
#!/usr/bin/env bash
if [[ "\$*" == *"NTPSynchronized"* ]]; then
    cat "${NTP_STATE}"
    exit 0
fi
if [[ "\$*" == *"-p NTP"* ]]; then
    printf 'yes\n'
    exit 0
fi
exit 0
EOF
    chmod +x "${MOCK_BIN}/timedatectl"

    # Mock fake-hwclock
    cat > "${MOCK_BIN}/fake-hwclock" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${FHW_LOG}"
exit 0
EOF
    chmod +x "${MOCK_BIN}/fake-hwclock"

    # Default config
    cat > "$CFG_PATH" <<'EOF'
ENDPOINTS="https://ep1.test https://ep2.test https://ep3.test https://ep4.test"
MIN_QUORUM=2
MAX_SKEW_SEC=60
MIN_STEP_SEC=2
ALLOW_SINGLE_FALLBACK=true
ALLOW_INSECURE_BOOTSTRAP=true
MIN_VALID_YEAR=2025
MAX_VALID_YEAR=2045
CONNECT_TIMEOUT=3
MAX_TIME=6
RETRY_INITIAL_SEC=1
RETRY_MAX_SEC=4
NTP_GRACE_SEC=0
FORCE_IPV4="auto"
EOF
}

run_sync() {
    PATH="${MOCK_BIN}:${PATH}" \
    HTTPS_TIME_SYNC_STAMP_FILE="${STAMP_PATH}" \
    HTTPS_TIME_SYNC_LOCK_FILE="${LOCK_PATH}" \
    HTTPS_TIME_SYNC_MONO_CMD="cat '${MONO_STATE}'" \
    bash "$SCRIPT" --config "$CFG_PATH" "$@"
}

printf '=== 1. Syntax & Line-Ending Checks ===\n'

for f in \
    "${REPO_ROOT}/bin/https-time-sync" \
    "${REPO_ROOT}/cli/menu.sh" \
    "${REPO_ROOT}/install.sh" \
    "${REPO_ROOT}/uninstall.sh" \
    "${REPO_ROOT}/scripts/build.sh" \
    "${REPO_ROOT}/tests/test_https_time_sync.sh"; do
    if bash -n "$f"; then
        pass "bash -n $(basename "$f")"
    else
        fail "bash -n $(basename "$f")"
    fi
done

# Detect a working Python 3 interpreter (avoids Windows Microsoft Store stub)
PYTHON3_BIN=""
if command -v python3 >/dev/null 2>&1 && python3 -c 'import sys; assert sys.version_info[0] == 3' >/dev/null 2>&1; then
    PYTHON3_BIN="python3"
elif command -v python >/dev/null 2>&1 && python -c 'import sys; assert sys.version_info[0] == 3' >/dev/null 2>&1; then
    PYTHON3_BIN="python"
fi

if [[ -n "$PYTHON3_BIN" ]]; then
    if "$PYTHON3_BIN" -B -c "import py_compile; py_compile.compile('${REPO_ROOT}/gui/https-time-sync-gui.py', cfile='${TMP_ROOT}/gui.pyc', doraise=True)" 2>/dev/null; then
        pass "python3 py_compile https-time-sync-gui.py"
    else
        fail "python3 py_compile https-time-sync-gui.py"
    fi
fi

for f in \
    "${REPO_ROOT}/hooks/90-https-time-sync-nm" \
    "${REPO_ROOT}/hooks/90-https-time-sync-dhcpcd" \
    "${REPO_ROOT}/hooks/90-https-time-sync-networkd"; do
    if sh -n "$f"; then
        pass "sh -n $(basename "$f")"
    else
        fail "sh -n $(basename "$f")"
    fi
done

cr_found=false
for f in \
    "${REPO_ROOT}/bin/https-time-sync" \
    "${REPO_ROOT}/cli/menu.sh" \
    "${REPO_ROOT}/gui/https-time-sync-gui.py" \
    "${REPO_ROOT}/desktop/https-time-sync.desktop" \
    "${REPO_ROOT}/etc/https-time-sync.conf" \
    "${REPO_ROOT}/systemd/https-time-sync.service" \
    "${REPO_ROOT}/hooks/90-https-time-sync-nm" \
    "${REPO_ROOT}/hooks/90-https-time-sync-dhcpcd" \
    "${REPO_ROOT}/hooks/90-https-time-sync-networkd" \
    "${REPO_ROOT}/install.sh" \
    "${REPO_ROOT}/uninstall.sh" \
    "${REPO_ROOT}/scripts/build.sh"; do
    if LC_ALL=C grep -q $'\r' "$f"; then
        fail "Unexpected CR byte in $(basename "$f")"
        cr_found=true
    fi
done
if [[ "$cr_found" == false ]]; then
    pass "All repo scripts, hooks, service, and config use pure LF line endings"
fi

printf '\n=== 2. Unit Tests (Pure Functions) ===\n'

# shellcheck source=/dev/null
source "$SCRIPT"

# Test extract_last_date_header with CRLF and HTTPS proxy CONNECT block
proxy_headers=$'HTTP/1.1 200 Connection Established\r\nDate: Mon, 01 Jan 2025 00:00:00 GMT\r\n\r\nHTTP/2 200\r\ndate:   Wed, 16 Dec 2026 08:37:55 GMT  \r\nserver: test\r\n'
extracted="$(extract_last_date_header "$proxy_headers")"
assert_eq "Wed, 16 Dec 2026 08:37:55 GMT" "$extracted" "extract_last_date_header strips CR, trims spaces, and picks origin Date over proxy CONNECT Date"
assert_eq "" "$(extract_last_date_header $'HTTP/2 200\r\nserver: test\r\n')" "extract_last_date_header returns empty when Date missing"

# Test safe config parser: CRLF + RCE prevention
rce_marker="${TMP_ROOT}/rce_triggered"
crlf_cfg="${TMP_ROOT}/crlf.conf"
printf 'MIN_QUORUM=3\r\nFORCE_IPV4="false"\r\nTIMEZONE="$(touch %s)"\r\nENDPOINTS="https://a.test/?x=* https://b.test http://insecure.test"\r\n' "$rce_marker" > "$crlf_cfg"
load_config "$crlf_cfg"
validate_config 2>/dev/null
assert_eq "3" "$MIN_QUORUM" "load_config strips CRLF on integer fields"
assert_eq "false" "$FORCE_IPV4" "load_config strips CRLF and quotes on string fields"
if [[ ! -e "$rce_marker" ]]; then
    pass "load_config does not execute embedded command substitutions"
else
    fail "load_config executed embedded command substitution!"
fi
assert_eq "2" "${#ENDPOINT_LIST[@]}" "validate_config keeps https:// endpoints without globbing and drops http://"
assert_eq "https://a.test/?x=*" "${ENDPOINT_LIST[0]}" "validate_config preserves glob chars literally in ENDPOINTS"

# Test legacy config key RESYNC_INTERVAL_SEC is ignored silently (no WARN), while real typos warn
legacy_cfg="${TMP_ROOT}/legacy.conf"
printf 'RESYNC_INTERVAL_SEC=3600\nENDPOINTS="https://1.1.1.1"\n' > "$legacy_cfg"
VERBOSE=false
legacy_warn="$(load_config "$legacy_cfg" 2>&1)"
assert_eq "" "$legacy_warn" "load_config ignores legacy RESYNC_INTERVAL_SEC without warning"

typo_cfg="${TMP_ROOT}/typo.conf"
printf 'BOGUS_TYPO_KEY=123\n' > "$typo_cfg"
typo_warn="$(load_config "$typo_cfg" 2>&1)"
assert_contains "$typo_warn" "Ignoring unknown config key 'BOGUS_TYPO_KEY'" "load_config still warns on genuine unknown/typo keys"

# Test config validation rejects RETRY_INITIAL_SEC=0 and MIN_QUORUM=0
bad_cfg="${TMP_ROOT}/bad.conf"
printf 'RETRY_INITIAL_SEC=0\nMIN_QUORUM=0\n' > "$bad_cfg"
load_config "$bad_cfg"
val_rc=0
validate_config 2>/dev/null || val_rc=$?
assert_eq "69" "$val_rc" "validate_config rejects RETRY_INITIAL_SEC=0 and MIN_QUORUM=0 with RC_FATAL"

# Test find_quorum median & outlier rejection
MAX_SKEW_SEC=60
MIN_QUORUM=2
VALID_OFFSETS=(176587420000 176587420400 176599999900 176587420200)
VALID_SOURCES=("https://a" "https://b" "https://outlier" "https://c")
find_quorum
assert_eq "3" "$QUORUM_COUNT" "find_quorum finds 3-of-4 agreeing cluster ignoring outlier"
assert_eq "176587420200" "$QUORUM_OFFSET_CS" "find_quorum selects exact median of agreeing cluster"

# Test MIN_QUORUM=3 with 2 disagreeing endpoints does NOT silently fall into single fallback
MIN_QUORUM=3
ALLOW_SINGLE_FALLBACK=true
VALID_OFFSETS=(176587420000 176999999900)
VALID_SOURCES=("https://a" "https://b")
sc_rc=0
select_consensus "" 2>/dev/null || sc_rc=$?
assert_eq "1" "$sc_rc" "MIN_QUORUM=3 with 2 responding does not bypass quorum via ALLOW_SINGLE_FALLBACK"

printf '\n=== 3. End-to-End Mock Tests ===\n'

# --- Test 3.1: Monotonic compensation + verified TLS (no --insecure) ---
setup_sandbox "t_monotonic"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CURL_LOG}"
url="\${@: -1}"
mono=\$(cat "${MONO_STATE}")
case "\$url" in
    https://ep1.test)
        # Respond immediately at mono=100.00s with 2026-12-16 08:36:40 GMT (epoch 1797410200)
        printf '%d\n' \$(( mono + 20 )) > "${MONO_STATE}"
        printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
        exit 0
        ;;
    https://ep2.test|https://ep3.test)
        # Timeout taking 6 seconds each (600 cs)
        printf '%d\n' \$(( mono + 600 )) > "${MONO_STATE}"
        echo "curl: (28) Operation timed out" >&2
        exit 28
        ;;
    https://ep4.test)
        # Respond 12s later with 2026-12-16 08:36:52 GMT (epoch 1797410212)
        printf '%d\n' \$(( mono + 20 )) > "${MONO_STATE}"
        printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:52 GMT\r\n\r\n'
        exit 0
        ;;
esac
EOF
chmod +x "${MOCK_BIN}/curl"

out="$(run_sync --verbose 2>&1)"
rc=$?
assert_eq "0" "$rc" "Monotonic-compensated verified TLS quorum succeeds"
assert_not_contains "$(cat "$CURL_LOG")" "--insecure" "Verified TLS pass never passes --insecure to curl"
set_epoch="$(tail -n 1 "$SET_LOG")"
# Expected: ep1 (1797410200 at mono=10020, rtt=20 -> offset=179741009990)
#           ep4 (1797410212 at mono=11240, rtt=20 -> offset=179741009970)
#           at now=11240 -> median = 179741009980 + 11240 = 179741021220 -> rounded 1797410212
assert_eq "1797410212" "$set_epoch" "Monotonic compensation sets fresh time (1797410212) instead of stale ep1 time (1797410200)"
assert_eq "1797410212" "$(cat "$STAMP_PATH")" "Stamp file written with synced epoch"
assert_contains "$(cat "$FHW_LOG")" "save" "fake-hwclock save invoked after sync"

# --- Test 3.2: date -u -s failure must NOT write stamp or claim success ---
setup_sandbox "t_date_fail"
touch "${SANDBOX}/fail_date_set"
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "69" "$rc" "date -u -s failure returns RC_FATAL (69)"
assert_not_contains "$out" "Synced system clock" "date -u -s failure does not falsely log success"
if [[ ! -e "$STAMP_PATH" ]]; then
    pass "date -u -s failure does not write stamp file"
else
    fail "date -u -s failure wrote stamp file!"
fi
assert_eq "" "$(cat "$FHW_LOG")" "date -u -s failure does not persist unsynced clock to fake-hwclock"

# --- Test 3.3: Cold-boot TLS bootstrap succeeds after post-sync verified TLS ---
setup_sandbox "t_tls_bootstrap_ok"
printf '1577836800\n' > "$CLOCK_STATE"  # Year 2020 (stale clock)
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CURL_LOG}"
insecure=false
for a in "\$@"; do
    [[ "\$a" == "--insecure" ]] && insecure=true
done
cur_clock=\$(cat "${CLOCK_STATE}")
if [[ "\$insecure" == false ]] && (( cur_clock < 1790000000 )); then
    echo "curl: (60) SSL certificate problem: certificate is not yet valid" >&2
    exit 60
fi
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "Cold-boot TLS bootstrap succeeds once post-sync verified TLS passes"
assert_contains "$out" "[verified]" "Bootstrap success logs verified confirmation"
assert_eq "1797410200" "$(cat "$CLOCK_STATE")" "Clock updated to bootstrapped verified epoch"
assert_eq "1797410200" "$(cat "$STAMP_PATH")" "Stamp written after verified bootstrap"

# --- Test 3.4: Captive portal / MITM rejected & clock rolled back ---
setup_sandbox "t_captive_portal_rollback"
printf '1750000000\n' > "$CLOCK_STATE"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CURL_LOG}"
insecure=false
for a in "\$@"; do
    [[ "\$a" == "--insecure" ]] && insecure=true
done
if [[ "\$insecure" == false ]]; then
    # Generic cert verification error (always fails regardless of clock -> MITM/captive portal)
    echo "curl: (60) SSL certificate problem: certificate verify failed" >&2
    exit 60
fi
# Captive portal serves bogus 2026 date when --insecure is used
printf 'HTTP/1.1 302 Found\r\nDate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "1" "$rc" "Captive portal / MITM fails post-bootstrap verification with rc=1"
assert_contains "$out" "restored previous clock" "Captive portal rollback logged"
assert_eq "1750000000" "$(cat "$CLOCK_STATE")" "Clock restored to previous epoch after captive portal rejection"
if [[ ! -e "$STAMP_PATH" ]]; then
    pass "Captive portal rejection does not write stamp file"
else
    fail "Captive portal rejection wrote stamp file!"
fi

# --- Test 3.5: Explicit self-signed cert rejected immediately without --insecure ---
setup_sandbox "t_self_signed"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CURL_LOG}"
echo "curl: (60) SSL certificate problem: self-signed certificate" >&2
exit 60
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "1" "$rc" "Explicit self-signed cert rejected with rc=1"
assert_not_contains "$(cat "$CURL_LOG")" "--insecure" "Self-signed cert does not trigger --insecure bootstrap"

# --- Test 3.6: MIN_STEP_SEC avoids stepping already-accurate clock ---
setup_sandbox "t_min_step"
printf '1797410201\n' > "$CLOCK_STATE"  # Within 1s of 1797410200
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "Small delta within MIN_STEP_SEC succeeds"
assert_contains "$out" "no step needed" "Small delta logs no step needed"
assert_eq "" "$(cat "$SET_LOG")" "Small delta does not call date -u -s"
assert_eq "1797410200" "$(cat "$STAMP_PATH")" "Small delta still writes boot stamp"

# Now --force should override MIN_STEP_SEC
rc=0
out="$(run_sync --force 2>&1)" || rc=$?
assert_eq "0" "$rc" "--force succeeds even when within MIN_STEP_SEC"
assert_eq "1797410200" "$(tail -n 1 "$SET_LOG")" "--force steps clock despite small delta"

# --- Test 3.7: Native NTP active skips curl ---
setup_sandbox "t_native_ntp"
printf 'yes\n' > "$NTP_STATE"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf 'CALLED\n' >> "${CURL_LOG}"
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "Native NTP active exits 0"
assert_eq "" "$(cat "$CURL_LOG")" "Native NTP active skips querying curl"
assert_eq "ntp" "$(cat "$STAMP_PATH")" "Native NTP active writes 'ntp' stamp"

# --- Test 3.8: --version, --dry-run / --check table, and rich --status ---
setup_sandbox "t_dry_run"
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

ver_out="$(run_sync --version 2>&1)"
assert_contains "$ver_out" "https-time-sync 2.3.1" "--version prints script version"

rc=0
out="$(run_sync --check 2>&1)" || rc=$?
assert_eq "0" "$rc" "--check exits 0"
assert_contains "$out" "Server Time (UTC)" "--check prints per-endpoint table header"
assert_contains "$out" "verified" "--check table shows verified TLS status"
assert_contains "$out" "2026-12-16 08:36:40" "--check table shows formatted UTC server time"
assert_contains "$out" "DRY-RUN" "--check prints dry-run summary"
assert_eq "" "$(cat "$SET_LOG")" "--check does not modify clock"
if [[ ! -e "$STAMP_PATH" ]]; then
    pass "--check does not write stamp file"
else
    fail "--check wrote stamp file!"
fi

# Test rich --status with epoch boot stamp and detected hook
mkdir -p "${SANDBOX}/root/etc/NetworkManager/dispatcher.d"
touch "${SANDBOX}/root/etc/NetworkManager/dispatcher.d/90-https-time-sync"
printf '1797410200\n' > "$STAMP_PATH"
status_out="$(HTTPS_TIME_SYNC_ROOT="${SANDBOX}/root" run_sync --status 2>&1)"
assert_contains "$status_out" "https-time-sync v2.3.1" "--status shows version"
assert_contains "$status_out" "Timezone:" "--status prints timezone"
assert_contains "$status_out" "Native NTP sync:" "--status prints NTP status"
assert_contains "$status_out" "Boot stamp:" "--status prints boot stamp status"
assert_contains "$status_out" "08:36:40 UTC" "--status formats epoch stamp as human-readable timestamp"
assert_contains "$status_out" "Service state:" "--status prints service state"
assert_contains "$status_out" "Network hooks:    NetworkManager" "--status lists detected network hooks"
assert_contains "$status_out" "Persistence:" "--status lists persistence backends"

# Test offline actionable hint without --verbose, and --check failure table
setup_sandbox "t_offline_hint"
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl: (6) Could not resolve host" >&2
exit 6
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "75" "$rc" "Offline one-shot returns RC_TEMPFAIL (75)"
assert_contains "$out" "--check" "Offline one-shot prints actionable --check/--verbose hint"

rc=0
out="$(run_sync --check 2>&1)" || rc=$?
assert_eq "75" "$rc" "Offline --check returns RC_TEMPFAIL (75)"
assert_contains "$out" "failed" "Offline --check prints failed endpoint rows"
assert_contains "$out" "Could not resolve host" "Offline --check shows curl failure reason in table"

rc=0
off_json="$(run_sync check --json 2>&1)" || rc=$?
assert_eq "75" "$rc" "Offline 'check --json' returns RC_TEMPFAIL (75)"
assert_contains "$off_json" '"ok": false' "Offline 'check --json' reports ok=false"
assert_contains "$off_json" '"mode": "offline"' "Offline 'check --json' reports mode=offline"
if [[ -n "$PYTHON3_BIN" ]]; then
    if printf '%s' "$off_json" | "$PYTHON3_BIN" -B -c 'import json, sys; d = json.load(sys.stdin); assert d["ok"] is False and d["mode"] == "offline"' 2>/dev/null; then
        pass "Offline 'check --json' emits valid JSON"
    else
        fail "Offline 'check --json' emitted invalid JSON: $off_json"
    fi
fi

# --- Test 3.8b: v2.3.1 git-style subcommands, JSON output, combined short flags, typo hints, completion ---
setup_sandbox "t_cli_conventions"
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
sub_status="$(run_sync status --no-color 2>&1)" || rc=$?
assert_eq "0" "$rc" "git-style 'status' subcommand exits 0"
assert_contains "$sub_status" "https-time-sync v2.3.1" "git-style 'status' prints version"

rc=0
json_status="$(run_sync status --json 2>&1)" || rc=$?
assert_eq "0" "$rc" "'status --json' exits 0"
assert_contains "$json_status" '"version": "2.3.1"' "'status --json' contains version"
assert_contains "$json_status" '"timezone":' "'status --json' contains timezone"
if [[ -n "$PYTHON3_BIN" ]]; then
    if printf '%s' "$json_status" | "$PYTHON3_BIN" -B -c 'import json, sys; d = json.load(sys.stdin); assert d["version"] == "2.3.1"' 2>/dev/null; then
        pass "'status --json' emits valid JSON"
    else
        fail "'status --json' emitted invalid JSON: $json_status"
    fi
fi

rc=0
json_check="$(run_sync check --json 2>&1)" || rc=$?
assert_eq "0" "$rc" "'check --json' exits 0"
assert_contains "$json_check" '"ok": true' "'check --json' reports ok=true"
if [[ -n "$PYTHON3_BIN" ]]; then
    if printf '%s' "$json_check" | "$PYTHON3_BIN" -B -c 'import json, sys; d = json.load(sys.stdin); assert d["ok"] is True and len(d["endpoints"]) >= 2' 2>/dev/null; then
        pass "'check --json' emits valid JSON with endpoint array"
    else
        fail "'check --json' emitted invalid JSON: $json_check"
    fi
fi

rc=0
comb_out="$(run_sync sync -nv --color=never 2>&1)" || rc=$?
assert_eq "0" "$rc" "POSIX combined short flags ('sync -nv') succeed"
assert_contains "$comb_out" "DRY-RUN" "'sync -nv' runs dry-run without stepping clock"
assert_eq "" "$(cat "$SET_LOG")" "'sync -nv' does not modify clock"

rc=0
quiet_out="$(run_sync check -q 2>&1)" || rc=$?
assert_eq "0" "$rc" "'check -q' exits 0"
assert_eq "" "$quiet_out" "'check -q' suppresses non-error output"

rc=0
help_sub="$(run_sync help status 2>&1)" || rc=$?
assert_eq "0" "$rc" "'help status' exits 0"
assert_contains "$help_sub" "Usage: https-time-sync status" "'help status' shows subcommand usage"

rc=0
sub_help="$(run_sync check --help 2>&1)" || rc=$?
assert_eq "0" "$rc" "'check --help' exits 0"
assert_contains "$sub_help" "Usage: https-time-sync check" "'check --help' shows subcommand usage"

rc=0
comp_out="$(run_sync completion bash 2>&1)" || rc=$?
assert_eq "0" "$rc" "'completion bash' exits 0"
assert_contains "$comp_out" "complete -F _https_time_sync_completions https-time-sync" "'completion bash' outputs bash completion function"

rc=0
typo_out="$(run_sync staus 2>&1)" || rc=$?
assert_eq "2" "$rc" "Unknown command 'staus' returns exit code 2"
assert_contains "$typo_out" "Did you mean:" "Unknown command 'staus' prints concise Did you mean hint"
assert_contains "$typo_out" "status" "Unknown command 'staus' suggests 'status'"

# Non-TTY cli/menu.sh must not hang and must print concise usage
rc=0
nontty_out="$(bash "${REPO_ROOT}/cli/menu.sh" < /dev/null 2>&1)" || rc=$?
assert_eq "0" "$rc" "cli/menu.sh with 0 args on non-TTY exits 0 without hanging"
assert_contains "$nontty_out" "Usage:" "cli/menu.sh non-TTY prints concise usage"

rc=0
menu_typo="$(bash "${REPO_ROOT}/cli/menu.sh" sttus 2>&1)" || rc=$?
assert_eq "2" "$rc" "cli/menu.sh unknown command returns exit code 2"
assert_contains "$menu_typo" "Did you mean:" "cli/menu.sh suggests typo fix"
assert_contains "$menu_typo" "status" "cli/menu.sh suggests 'status' for 'sttus'"

rc=0
menu_pre="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_STAMP_FILE="${STAMP_PATH}" bash "${REPO_ROOT}/cli/menu.sh" --no-color --json status --config "$CFG_PATH" 2>&1)" || rc=$?
assert_eq "0" "$rc" "cli/menu.sh accepts global flags before subcommand"
assert_contains "$menu_pre" '"version": "2.3.1"' "cli/menu.sh forwards leading --json to status"

# --- Test 3.9: FORCE_IPV4=auto falls back to IPv6/default when IPv4 fails ---
setup_sandbox "t_ipv6_fallback"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CURL_LOG}"
for a in "\$@"; do
    if [[ "\$a" == "--ipv4" ]]; then
        echo "curl: (7) Failed to connect over IPv4" >&2
        exit 7
    fi
done
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "FORCE_IPV4=auto succeeds via fallback when IPv4 fails"
assert_eq "1797410200" "$(cat "$CLOCK_STATE")" "FORCE_IPV4=auto fallback updates clock"

# --- Test 3.10: --wait mode wakes immediately on SIGUSR1 ---
setup_sandbox "t_wait_sigusr1"
sed -i 's/RETRY_INITIAL_SEC=1/RETRY_INITIAL_SEC=30/' "$CFG_PATH"
sed -i 's/RETRY_MAX_SEC=4/RETRY_MAX_SEC=60/' "$CFG_PATH"
ONLINE_FLAG="${SANDBOX}/online"
WAIT_LOG="${SANDBOX}/wait.log"
cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
if [[ ! -f "${ONLINE_FLAG}" ]]; then
    echo "curl: (6) Could not resolve host" >&2
    exit 6
fi
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

t_start="$(date +%s)"
PATH="${MOCK_BIN}:${PATH}" \
HTTPS_TIME_SYNC_STAMP_FILE="${STAMP_PATH}" \
HTTPS_TIME_SYNC_LOCK_FILE="${LOCK_PATH}" \
HTTPS_TIME_SYNC_MONO_CMD="cat '${MONO_STATE}'" \
bash "$SCRIPT" --config "$CFG_PATH" --wait >"$WAIT_LOG" 2>&1 &
WAIT_PID=$!

# Wait until the first offline attempt finishes and enters sleep
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if grep -q "waiting silently" "$WAIT_LOG" 2>/dev/null; then
        break
    fi
    sleep 0.2
done
sleep 0.2
touch "$ONLINE_FLAG"
kill -USR1 "$WAIT_PID" 2>/dev/null || true
wait_rc=0
wait "$WAIT_PID" || wait_rc=$?
t_end="$(date +%s)"
elapsed=$(( t_end - t_start ))
assert_eq "0" "$wait_rc" "--wait mode exits 0 after SIGUSR1 wake and sync"
if (( elapsed < 15 )); then
    pass "--wait mode woke promptly on SIGUSR1 (${elapsed}s < 30s backoff)"
else
    fail "--wait mode did not wake promptly on SIGUSR1 (${elapsed}s)"
fi
assert_eq "1797410200" "$(cat "$CLOCK_STATE")" "--wait mode synced clock after SIGUSR1 wake"

# --- Test 3.10b: --wait mode exits cleanly on SIGTERM during sleep ---
setup_sandbox "t_wait_sigterm"
sed -i 's/RETRY_INITIAL_SEC=1/RETRY_INITIAL_SEC=30/' "$CFG_PATH"
WAIT_LOG="${SANDBOX}/wait_term.log"
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
echo "curl: (6) Could not resolve host" >&2
exit 6
EOF
chmod +x "${MOCK_BIN}/curl"

t_start="$(date +%s)"
PATH="${MOCK_BIN}:${PATH}" \
HTTPS_TIME_SYNC_STAMP_FILE="${STAMP_PATH}" \
HTTPS_TIME_SYNC_LOCK_FILE="${LOCK_PATH}" \
HTTPS_TIME_SYNC_MONO_CMD="cat '${MONO_STATE}'" \
bash "$SCRIPT" --config "$CFG_PATH" --wait >"$WAIT_LOG" 2>&1 &
WAIT_PID=$!

for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
    if grep -q "waiting silently" "$WAIT_LOG" 2>/dev/null; then
        break
    fi
    sleep 0.2
done
sleep 0.2
kill -TERM "$WAIT_PID" 2>/dev/null || true
wait_rc=0
wait "$WAIT_PID" || wait_rc=$?
t_end="$(date +%s)"
elapsed=$(( t_end - t_start ))
assert_eq "0" "$wait_rc" "--wait mode exits 0 cleanly on SIGTERM"
if (( elapsed < 15 )); then
    pass "--wait mode exited promptly on SIGTERM (${elapsed}s < 30s backoff)"
else
    fail "--wait mode did not exit promptly on SIGTERM (${elapsed}s)"
fi

# --- Test 3.11: --wait mode exits immediately on fatal error ---
setup_sandbox "t_wait_fatal"
touch "${SANDBOX}/fail_date_set"
cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
out="$(run_sync --wait 2>&1)" || rc=$?
assert_eq "69" "$rc" "--wait exits immediately with RC_FATAL on fatal error instead of looping forever"

# --- Test 3.12: install.sh and uninstall.sh CLI safety ---
rc=0
out="$(bash "${REPO_ROOT}/install.sh" --help 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh --help exits 0 without requiring root"
assert_contains "$out" "--timezone" "install.sh --help documents --timezone"

rc=0
out="$(bash "${REPO_ROOT}/uninstall.sh" --help 2>&1)" || rc=$?
assert_eq "0" "$rc" "uninstall.sh --help exits 0 without uninstalling"
assert_contains "$out" "--purge" "uninstall.sh --help documents --purge"

rc=0
out="$(bash "${REPO_ROOT}/uninstall.sh" --bogus-flag 2>&1)" || rc=$?
assert_eq "2" "$rc" "uninstall.sh rejects unknown flags with exit code 2"

if [[ "${EUID}" -ne 0 ]]; then
    rc=0
    perm_sync="$(bash "$SCRIPT" sync < /dev/null 2>&1)" || rc=$?
    assert_eq "3" "$rc" "Non-root 'https-time-sync sync' fails fast with RC_PERMISSION (3)"
    assert_contains "$perm_sync" "Administrator privileges required" "Non-root sync explains missing permissions"
    assert_contains "$perm_sync" "sudo https-time-sync sync" "Non-root sync shows exact copy-paste sudo fix"

    rc=0
    perm_inst="$(bash "${REPO_ROOT}/install.sh" --no-sync < /dev/null 2>&1)" || rc=$?
    assert_eq "3" "$rc" "Non-root install.sh fails fast with exit code 3"
    assert_contains "$perm_inst" "Administrator privileges required" "Non-root install.sh explains missing permissions"
    assert_contains "$perm_inst" "--dry-run" "Non-root install.sh includes -n/--dry-run tip"

    rc=0
    perm_un="$(bash "${REPO_ROOT}/uninstall.sh" < /dev/null 2>&1)" || rc=$?
    assert_eq "3" "$rc" "Non-root uninstall.sh fails fast with exit code 3"
    assert_contains "$perm_un" "Administrator privileges required" "Non-root uninstall.sh explains missing permissions"
fi

# --- Test 3.13: install.sh fresh install, update, dry-run, --update-config, and TZ warnings ---
setup_sandbox "t_install_update"
FAKE_ROOT="${SANDBOX}/root"
mkdir -p \
    "${FAKE_ROOT}/etc/NetworkManager/dispatcher.d" \
    "${FAKE_ROOT}/etc/bash_completion.d" \
    "${FAKE_ROOT}/etc/systemd/system" \
    "${FAKE_ROOT}/usr/local/bin"

cat > "${MOCK_BIN}/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "${MOCK_BIN}/systemctl"

cat > "${MOCK_BIN}/timedatectl" <<'EOF'
#!/usr/bin/env bash
if [[ "$*" == *"Timezone"* ]]; then
    printf 'Etc/UTC\n'
    exit 0
fi
if [[ "$1" == "set-timezone" && "$2" == "Invalid/Zone" ]]; then
    exit 1
fi
exit 0
EOF
chmod +x "${MOCK_BIN}/timedatectl"

cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

# 0) Dry-run preview before fresh install does not create files
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --dry-run 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh --dry-run succeeds"
assert_contains "$out" "Would install: ${FAKE_ROOT}/usr/local/bin/https-time-sync" "install.sh --dry-run previews files to install"
assert_contains "$out" "Dry-run complete!" "install.sh --dry-run prints summary"
if [[ ! -e "${FAKE_ROOT}/usr/local/bin/https-time-sync" ]]; then
    pass "install.sh --dry-run does not write files"
else
    fail "install.sh --dry-run wrote binary!"
fi

# 1) Fresh install
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh fresh install succeeds"
assert_contains "$out" "Performing fresh installation of https-time-sync v2.3.1" "Fresh install logs fresh installation banner with version"
if [[ -f "${FAKE_ROOT}/etc/bash_completion.d/https-time-sync" ]]; then
    pass "Fresh install installs Bash completion into /etc/bash_completion.d/https-time-sync"
else
    fail "Fresh install did not install Bash completion"
fi
assert_contains "$out" "Installed:  ${FAKE_ROOT}/usr/local/bin/https-time-sync" "Fresh install logs Installed for binary"
assert_contains "$out" "https-time-sync.conf.example" "Fresh install installs reference config example"
assert_contains "$out" "Keeping existing system timezone (Etc/UTC)" "Fresh install shows active system timezone"
assert_contains "$out" "Hooks:    NetworkManager" "Fresh install summary lists installed hooks"
assert_contains "$out" "Installation complete" "Fresh install logs Installation complete"

# 2) Smart migration when upgrading from older v1 config (+ legacy timer + old duplicate ENDPOINTS + RESYNC_INTERVAL_SEC)
printf '# older unversioned script\n' > "${FAKE_ROOT}/usr/local/bin/https-time-sync"
printf '# older service\n' > "${FAKE_ROOT}/etc/systemd/system/https-time-sync.service"
printf '# legacy timer\n' > "${FAKE_ROOT}/etc/systemd/system/https-time-sync.timer"
cat > "${FAKE_ROOT}/etc/https-time-sync.conf" <<'EOF'
TIMEZONE="Asia/Yerevan"
ENDPOINTS="https://www.google.com https://cloudflare.com https://deb.debian.org https://1.1.1.1"
MIN_QUORUM=2
MAX_SKEW_SEC=60
ALLOW_SINGLE_FALLBACK=true
MIN_VALID_YEAR=2025
MAX_VALID_YEAR=2045
CONNECT_TIMEOUT=3
MAX_TIME=6
RETRY_INITIAL_SEC=5
RETRY_MAX_SEC=120
FORCE_IPV4=true
RESYNC_INTERVAL_SEC=3600
EOF

# 2a) Dry-run previews smart migration without touching config
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --dry-run 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh --dry-run on legacy config succeeds"
assert_contains "$out" "Would migrate: ${FAKE_ROOT}/etc/https-time-sync.conf" "--dry-run previews smart config migration"
assert_contains "$(cat "${FAKE_ROOT}/etc/https-time-sync.conf")" "RESYNC_INTERVAL_SEC=3600" "--dry-run leaves legacy config untouched"

# 2b) Real update performs smart migration
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh smart-migration update succeeds"
assert_contains "$out" "Existing https-time-sync installation detected; updating (legacy -> v2.3.1)" "Update logs version transition banner"
assert_contains "$out" "Migrating configuration (preserving existing settings)" "Update runs smart config migration"
assert_contains "$out" "Backed up:  ${FAKE_ROOT}/etc/https-time-sync.conf.bak" "Smart migration backs up old config to .bak"
assert_contains "$out" "Migrated:   ${FAKE_ROOT}/etc/https-time-sync.conf" "Smart migration writes migrated config"
assert_contains "$out" "Added new options:" "Smart migration reports added options"
assert_contains "$out" "Removed legacy options: RESYNC_INTERVAL_SEC" "Smart migration reports removed legacy options"
assert_contains "$out" "Upgraded default ENDPOINTS" "Smart migration upgrades old duplicate default endpoints"
assert_contains "$out" "Updating sync script and documentation" "Update logs Updating sync script"
assert_contains "$out" "Updated:    ${FAKE_ROOT}/usr/local/bin/https-time-sync" "Update logs Updated for changed binary"
assert_contains "$out" "Updated:    ${FAKE_ROOT}/etc/systemd/system/https-time-sync.service" "Update logs Updated for changed service"
assert_contains "$out" "Removed legacy: ${FAKE_ROOT}/etc/systemd/system/https-time-sync.timer" "Update logs removal of legacy timer"
assert_contains "$out" "Update complete" "Update logs Update complete"
assert_not_contains "$out" "Installation complete" "Update does not say Installation complete"

migrated_cfg="$(cat "${FAKE_ROOT}/etc/https-time-sync.conf")"
assert_contains "$migrated_cfg" 'TIMEZONE="Asia/Yerevan"' "Smart migration preserves user TIMEZONE"
assert_contains "$migrated_cfg" 'FORCE_IPV4="true"' "Smart migration preserves user FORCE_IPV4"
assert_contains "$migrated_cfg" 'MIN_STEP_SEC=2' "Smart migration adds MIN_STEP_SEC"
assert_contains "$migrated_cfg" 'ALLOW_INSECURE_BOOTSTRAP=true' "Smart migration adds ALLOW_INSECURE_BOOTSTRAP"
assert_contains "$migrated_cfg" 'NTP_GRACE_SEC=2' "Smart migration adds NTP_GRACE_SEC"
assert_contains "$migrated_cfg" 'https://www.apple.com' "Smart migration upgrades duplicate cloudflare.com to apple.com"
assert_not_contains "$migrated_cfg" 'RESYNC_INTERVAL_SEC' "Smart migration removes RESYNC_INTERVAL_SEC"
assert_contains "$(cat "${FAKE_ROOT}/etc/https-time-sync.conf.bak")" 'RESYNC_INTERVAL_SEC=3600' ".conf.bak keeps exact pre-migration config"

# 2c) Smart migration preserves custom ENDPOINTS without overwriting them
printf 'TIMEZONE="Europe/Berlin"\nENDPOINTS="https://custom.local https://1.1.1.1"\nRESYNC_INTERVAL_SEC=60\n' > "${FAKE_ROOT}/etc/https-time-sync.conf"
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "Smart migration with custom ENDPOINTS succeeds"
assert_contains "$(cat "${FAKE_ROOT}/etc/https-time-sync.conf")" 'ENDPOINTS="https://custom.local https://1.1.1.1"' "Smart migration preserves custom ENDPOINTS"
assert_contains "$(cat "${FAKE_ROOT}/etc/https-time-sync.conf")" 'TIMEZONE="Europe/Berlin"' "Smart migration preserves custom TIMEZONE"

# 3) --update-config backs up existing config to .bak and replaces it completely with template
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --update-config --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh --update-config succeeds"
assert_contains "$out" "Backed up:  ${FAKE_ROOT}/etc/https-time-sync.conf.bak" "--update-config logs backup path"
assert_contains "$out" "Updated:    ${FAKE_ROOT}/etc/https-time-sync.conf" "--update-config replaces config"
assert_contains "$(cat "${FAKE_ROOT}/etc/https-time-sync.conf.bak")" "https://custom.local" ".conf.bak preserves previous config"

# 4) Invalid --timezone emits explicit warning
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --timezone Invalid/Zone --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh continues cleanly on invalid timezone"
assert_contains "$out" "WARN: Failed to set timezone 'Invalid/Zone'" "install.sh warns explicitly when set-timezone fails"

# 5) Re-run when already up to date (idempotent: does NOT re-migrate)
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh re-run when up to date succeeds"
assert_contains "$out" "Up to date: ${FAKE_ROOT}/etc/https-time-sync.conf (keeping existing settings)" "Re-run does not re-migrate already-migrated config"
assert_contains "$out" "Up to date: ${FAKE_ROOT}/usr/local/bin/https-time-sync" "Re-run logs Up to date for unchanged binary"
assert_contains "$out" "Update complete" "Re-run logs Update complete"

# 6) --with-gui installs GUI helper, Start Menu .desktop entry, and uninstall helper; uninstall.sh cleans them up
rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/install.sh" --with-gui --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "install.sh --with-gui succeeds"
if [[ -f "${FAKE_ROOT}/usr/local/bin/https-time-sync-gui" && -f "${FAKE_ROOT}/usr/local/share/applications/https-time-sync.desktop" && -f "${FAKE_ROOT}/usr/local/share/https-time-sync/uninstall.sh" ]]; then
    pass "install.sh --with-gui installs GUI binary, Start Menu .desktop, and uninstall helper"
else
    fail "install.sh --with-gui missing one or more GUI files"
fi

rc=0
uninst_dry="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/uninstall.sh" -n 2>&1)" || rc=$?
assert_eq "0" "$rc" "uninstall.sh -n (dry-run) succeeds without removing files"
assert_contains "$uninst_dry" "[DRY-RUN] Complete" "uninstall.sh -n reports dry-run summary"
if [[ -f "${FAKE_ROOT}/usr/local/bin/https-time-sync" ]]; then
    pass "uninstall.sh -n preserves installed binary"
else
    fail "uninstall.sh -n deleted binary!"
fi

rc=0
out="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$FAKE_ROOT" bash "${REPO_ROOT}/uninstall.sh" --purge 2>&1)" || rc=$?
assert_eq "0" "$rc" "uninstall.sh --purge succeeds against fake root"
if [[ ! -e "${FAKE_ROOT}/usr/local/bin/https-time-sync-gui" && ! -e "${FAKE_ROOT}/usr/local/share/applications/https-time-sync.desktop" && ! -e "${FAKE_ROOT}/etc/bash_completion.d/https-time-sync" && ! -e "${FAKE_ROOT}/etc/https-time-sync.conf" && ! -e "${FAKE_ROOT}/etc/https-time-sync.conf.bak" ]]; then
    pass "uninstall.sh --purge removes GUI, Start Menu .desktop, bash completion, config, and .bak"
else
    fail "uninstall.sh --purge left files behind"
fi

printf '\n=== 4. Single-File Build & Bundle Tests ===\n'

setup_sandbox "t_build_bundles"
DIST_TEST="${SANDBOX}/dist"
BUNDLE_ROOT="${SANDBOX}/bundle_root"
mkdir -p \
    "${BUNDLE_ROOT}/etc/NetworkManager/dispatcher.d" \
    "${BUNDLE_ROOT}/etc/systemd/system" \
    "${BUNDLE_ROOT}/usr/local/bin"

cat > "${MOCK_BIN}/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
chmod +x "${MOCK_BIN}/systemctl"

cat > "${MOCK_BIN}/curl" <<'EOF'
#!/usr/bin/env bash
printf 'HTTP/2 200\r\ndate: Wed, 16 Dec 2026 08:36:40 GMT\r\n\r\n'
exit 0
EOF
chmod +x "${MOCK_BIN}/curl"

rc=0
build_out="$(bash "${REPO_ROOT}/scripts/build.sh" --out-dir "$DIST_TEST" 2>&1)" || rc=$?
assert_eq "0" "$rc" "scripts/build.sh succeeds"

CLI_BUNDLE="${DIST_TEST}/v2.3.1/https-time-sync-cli-v2.3.1.sh"
GUI_BUNDLE="${DIST_TEST}/v2.3.1/HTTPS-Time-Sync-v2.3.1.desktop"
DEB_BUNDLE="${DIST_TEST}/v2.3.1/https-time-sync_2.3.1_all.deb"

if [[ -f "$CLI_BUNDLE" && -f "$GUI_BUNDLE" ]]; then
    pass "build.sh outputs version-separated dist/v2.3.1/ CLI and GUI .desktop bundles"
else
    fail "build.sh did not create expected files in dist/v2.3.1/"
fi

if [[ -n "$PYTHON3_BIN" ]]; then
    if [[ -f "$DEB_BUNDLE" ]]; then
        pass "build.sh outputs native dist/v2.3.1/https-time-sync_2.3.1_all.deb package"
    else
        fail "build.sh did not create expected .deb package"
    fi
    if command -v dpkg-deb >/dev/null 2>&1; then
        deb_info="$(dpkg-deb --info "$DEB_BUNDLE" 2>&1)"
        assert_contains "$deb_info" "Package: https-time-sync" "dpkg-deb --info accepts https-time-sync .deb"
        assert_contains "$deb_info" "Version: 2.3.1" "dpkg-deb --info shows Version 2.3.1"
        deb_list="$(dpkg-deb --contents "$DEB_BUNDLE" 2>&1)"
        assert_contains "$deb_list" "./usr/bin/https-time-sync" ".deb contains /usr/bin/https-time-sync"
        assert_contains "$deb_list" "./usr/bin/https-time-sync-gui" ".deb contains /usr/bin/https-time-sync-gui"
        assert_contains "$deb_list" "./usr/share/applications/https-time-sync.desktop" ".deb contains Applications Menu .desktop"
        assert_contains "$deb_list" "./usr/share/https-time-sync/install.sh" ".deb contains /usr/share/https-time-sync/install.sh"
    fi
fi

if bash -n "$CLI_BUNDLE"; then
    pass "Single-file CLI bundle passes bash -n"
else
    fail "Single-file CLI bundle failed bash -n"
fi

if ! LC_ALL=C grep -q $'\r' "$CLI_BUNDLE" && ! LC_ALL=C grep -q $'\r' "$GUI_BUNDLE"; then
    pass "Single-file CLI and GUI bundles contain pure LF line endings"
else
    fail "CR bytes found in built single-file bundles"
fi

# Verify single-file CLI bundle executes version, gui --version, check, install, status, and uninstall end-to-end
cli_ver="$(bash "$CLI_BUNDLE" --version 2>&1)"
assert_contains "$cli_ver" "https-time-sync-cli 2.3.1" "Single-file CLI bundle --version works"

if [[ -n "$PYTHON3_BIN" ]]; then
    cli_gui_ver="$(bash "$CLI_BUNDLE" gui --version 2>&1)"
    assert_contains "$cli_gui_ver" "https-time-sync-gui 2.3.1" "Single-file CLI bundle 'gui --version' works"
fi

rc=0
cli_inst="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$BUNDLE_ROOT" bash "$CLI_BUNDLE" install --with-gui --no-sync 2>&1)" || rc=$?
assert_eq "0" "$rc" "Single-file CLI bundle 'install --with-gui --no-sync' succeeds"
assert_contains "$cli_inst" "Installation complete" "Single-file CLI bundle installs cleanly"

rc=0
cli_chk="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$BUNDLE_ROOT" bash "$CLI_BUNDLE" check 2>&1)" || rc=$?
assert_eq "0" "$rc" "Single-file CLI bundle 'check' succeeds"
assert_contains "$cli_chk" "verified" "Single-file CLI bundle 'check' runs endpoint probe table"

# Verify [Desktop Entry] is on line 1 (byte 0) for shared-mime-info magic compatibility on Buster/pcmanfm
assert_eq "[Desktop Entry]" "$(head -n 1 "${REPO_ROOT}/desktop/https-time-sync.desktop")" "Start Menu .desktop starts with [Desktop Entry] at byte 0"
assert_eq "[Desktop Entry]" "$(head -n 1 "$GUI_BUNDLE")" "Single-file GUI .desktop starts with [Desktop Entry] at byte 0"

# Verify trilingual EN (default) / RU / HY keys in both .desktop files
for dfile in "${REPO_ROOT}/desktop/https-time-sync.desktop" "$GUI_BUNDLE"; do
    dtext="$(head -n 40 "$dfile")"
    assert_contains "$dtext" "Name[ru]=" "$(basename "$dfile") includes Russian Name[ru]"
    assert_contains "$dtext" "Name[hy]=" "$(basename "$dfile") includes Armenian Name[hy]"
    assert_contains "$dtext" "Comment[ru]=" "$(basename "$dfile") includes Russian Comment[ru]"
    assert_contains "$dtext" "Comment[hy]=" "$(basename "$dfile") includes Armenian Comment[hy]"
done

# Verify single-file GUI .desktop Exec= line is spec-clean and decodes cleanly
exec_line="$(grep '^Exec=' "$GUI_BUNDLE")"
assert_contains "$exec_line" "%k" "GUI .desktop Exec= line includes %k self-path"
assert_not_contains "$exec_line" '\' "GUI .desktop Exec= line has no backslashes that could break desktop parsers"

boot_b64="$(printf '%s' "$exec_line" | sed -E "s/^Exec=python3 -c \"import base64;exec\\(base64\\.b64decode\\('([^']+)'\\)\\)\" %k$/\1/")"
boot_decoded="$(printf '%s' "$boot_b64" | base64 -d 2>/dev/null || true)"
assert_contains "$boot_decoded" "def find_self(argv):" "GUI .desktop base64 bootstrapper decodes and includes %k fallback finder"
assert_contains "$boot_decoded" "--no-markup" "GUI .desktop bootstrapper passes --no-markup to zenity error dialog"
assert_contains "$boot_decoded" "def bfs_find(" "GUI .desktop bootstrapper uses deep BFS self-discovery"
assert_contains "$(cat "${REPO_ROOT}/gui/https-time-sync-gui.py")" "def has_passwordless_sudo(" "GUI checks passwordless sudo before falling back to pkexec"

# Verify embedded payload inside GUI .desktop decodes cleanly in pure shell (no Python required)
desktop_listing="$(awk '/^#__PAYLOAD_BEGIN__$/{f=1;next}/^#__PAYLOAD_END__$/{f=0}f{sub(/^#/,"");print}' "$GUI_BUNDLE" | base64 -d | tar -tzf - 2>/dev/null || true)"
assert_contains "$desktop_listing" "gui/https-time-sync-gui.py" "GUI .desktop payload contains gui/https-time-sync-gui.py"
assert_contains "$desktop_listing" "bin/https-time-sync" "GUI .desktop payload contains bin/https-time-sync"
assert_contains "$desktop_listing" "install.sh" "GUI .desktop payload contains install.sh"
assert_contains "$desktop_listing" "desktop/https-time-sync.desktop" "GUI .desktop payload contains Start Menu .desktop"

# Verify CLI single-file bundle interactive menu/uninstall works too
rc=0
cli_uninst="$(PATH="${MOCK_BIN}:${PATH}" HTTPS_TIME_SYNC_ROOT="$BUNDLE_ROOT" bash "$CLI_BUNDLE" uninstall --purge 2>&1)" || rc=$?
assert_eq "0" "$rc" "Single-file CLI bundle 'uninstall --purge' succeeds"
assert_contains "$cli_uninst" "Uninstall complete" "Single-file CLI bundle uninstalls cleanly"

if [[ -n "$PYTHON3_BIN" ]]; then
    # Verify GUI i18n parity (EN default + RU + HY) and Python 3.6.9 compatibility
    if "$PYTHON3_BIN" -B -c "import importlib.util; s = importlib.util.spec_from_file_location('g', '${REPO_ROOT}/gui/https-time-sync-gui.py'); m = importlib.util.module_from_spec(s); s.loader.exec_module(m); assert m.DEFAULT_LANG == 'en'; en = set(m.STRINGS['en']); assert en == set(m.STRINGS['ru']) == set(m.STRINGS['hy']) and len(en) >= 50" 2>/dev/null; then
        pass "GUI has EN (default), RU, and HY translations with 100% key parity"
    else
        fail "GUI translation catalog failed parity or default-EN check"
    fi

    # Test the exact Python snippet embedded in the .desktop Exec= line (with spaces, file:// URI, AND missing %k!)
    SPACE_DIR="${SANDBOX}/USB Drive With Spaces"
    mkdir -p "$SPACE_DIR"
    cp "$GUI_BUNDLE" "${SPACE_DIR}/HTTPS-Time-Sync-v2.3.1.desktop"
    py_snippet="$(printf '%s' "$exec_line" | sed -E 's/^Exec=python3 -c "(.*)" %k$/\1/')"

    gui_ver="$("$PYTHON3_BIN" -B -c "$py_snippet" "${SPACE_DIR}/HTTPS-Time-Sync-v2.3.1.desktop" --version 2>&1)"
    assert_contains "$gui_ver" "https-time-sync-gui 2.3.1" "Single-file GUI .desktop unpacks and runs --version from path with spaces"

    # Simulate pcmanfm on Buster dropping %k completely while cwd is the file's directory
    gui_nok="$(cd "$SPACE_DIR" && "$PYTHON3_BIN" -B -c "$py_snippet" --version 2>&1)"
    assert_contains "$gui_nok" "https-time-sync-gui 2.3.1" "Single-file GUI .desktop works even when pcmanfm drops %k"

    gui_empty="$(HTTPS_TIME_SYNC_ROOT="$BUNDLE_ROOT" "$PYTHON3_BIN" -B -c "$py_snippet" "file://${SPACE_DIR// /%20}/HTTPS-Time-Sync-v2.3.1.desktop" --dump-state 2>&1)"
    assert_contains "$gui_empty" '"mode": "not_installed"' "Single-file GUI .desktop handles file:// URI and detects not_installed"

    OLD_ROOT="${SANDBOX}/old_root"
    mkdir -p "${OLD_ROOT}/usr/local/bin"
    printf 'readonly VERSION="2.0.0"\n' > "${OLD_ROOT}/usr/local/bin/https-time-sync"
    gui_old="$(HTTPS_TIME_SYNC_ROOT="$OLD_ROOT" "$PYTHON3_BIN" -B -c "$py_snippet" "${SPACE_DIR}/HTTPS-Time-Sync-v2.3.1.desktop" --dump-state 2>&1)"
    assert_contains "$gui_old" '"mode": "update_available"' "GUI state detects update_available when v2.0.0 is installed"

    CUR_ROOT="${SANDBOX}/cur_root"
    mkdir -p "${CUR_ROOT}/usr/local/bin"
    printf 'readonly VERSION="2.3.1"\n' > "${CUR_ROOT}/usr/local/bin/https-time-sync"
    gui_cur="$(HTTPS_TIME_SYNC_ROOT="$CUR_ROOT" "$PYTHON3_BIN" -B -c "$py_snippet" "${SPACE_DIR}/HTTPS-Time-Sync-v2.3.1.desktop" --dump-state 2>&1)"
    assert_contains "$gui_cur" '"mode": "up_to_date"' "GUI state detects up_to_date when v2.3.1 is installed"
fi

printf '\n========================================\n'
printf 'Passed: %d  Failed: %d\n' "$PASS_COUNT" "$FAIL_COUNT"
if (( FAIL_COUNT > 0 )); then
    exit 1
fi
exit 0
