#!/bin/bash
# =============================================================================
# Fixtures for .github/scripts/update-tor-pin.sh (enhancement 2026-12-27)
#
# Runs the real script against a fixture Packages index and a copy of the
# Dockerfile (TOR_PACKAGES_FILE / TOR_DOCKERFILE test seams): pin present is a
# no-op, a removed pin is rewritten to the newest version of that suite, and
# an index with no version for the suite fails without touching the file.
#
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026  libre-7
# =============================================================================
set -e
set -o pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/.github/scripts/update-tor-pin.sh"
WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

pass=0
fail=0
report() {
    if [ "$1" -eq 0 ]; then
        echo "PASS: $2"
        pass=$((pass + 1))
    else
        echo "FAIL: $2"
        fail=$((fail + 1))
    fi
}

check_grep() {
    if grep -q "$1" "$2"; then report 0 "$3"; else report 1 "$3"; fi
}

check_no_grep() {
    if grep -q "$1" "$2"; then report 1 "$3"; else report 0 "$3"; fi
}

write_dockerfile() {
    printf 'FROM ubuntu:26.04\nARG TOR_VERSION=0.4.9.16-1~resolute+1\nARG TOR_KEYRING_SHA256=x\n' > "$1"
}

# Index 1: the pinned version is already the newest in the suite.
cat > "$WORK/index-latest" <<'IDX'
Package: tor
Version: 0.4.9.16-1~resolute+1

Package: tor
Version: 0.4.9.99-1~noble+1
IDX

# Index 2: the pinned version is still present, but a newer resolute version
# was published alongside it (proactive bump for security updates).
cat > "$WORK/index-newer" <<'IDX'
Package: tor
Version: 0.4.9.16-1~resolute+1

Package: tor
Version: 0.4.9.18-1~resolute+1
IDX

# Index 3: the pinned version is gone; a newer resolute version exists, plus a
# different suite that must not be chosen.
cat > "$WORK/index-gone" <<'IDX'
Package: tor
Version: 0.4.9.18-1~resolute+1

Package: tor
Version: 0.4.9.99-1~noble+1
IDX

# Index 4: no tor for this suite at all.
cat > "$WORK/index-nosuite" <<'IDX'
Package: tor
Version: 0.4.9.18-1~noble+1
IDX

write_dockerfile "$WORK/Dockerfile"
OUT1="$WORK/out1"
: > "$OUT1"
if TOR_PACKAGES_FILE="$WORK/index-latest" TOR_DOCKERFILE="$WORK/Dockerfile" \
   GITHUB_OUTPUT="$OUT1" bash "$SCRIPT" >"$WORK/log1" 2>&1; then
    report 0 "pin is latest exits 0"
else
    report 1 "pin is latest exits 0"
fi
check_grep '^changed=false$' "$OUT1" "pin is latest reports changed=false"
check_grep '^ARG TOR_VERSION=0\.4\.9\.16-1~resolute+1$' "$WORK/Dockerfile" \
    "pin is latest leaves the Dockerfile unchanged"

write_dockerfile "$WORK/Dockerfile"
OUT_NEW="$WORK/out-new"
: > "$OUT_NEW"
if TOR_PACKAGES_FILE="$WORK/index-newer" TOR_DOCKERFILE="$WORK/Dockerfile" \
   GITHUB_OUTPUT="$OUT_NEW" bash "$SCRIPT" >"$WORK/log-new" 2>&1; then
    report 0 "newer version alongside pin exits 0"
else
    report 1 "newer version alongside pin exits 0"
fi
check_grep '^changed=true$' "$OUT_NEW" "newer version reports changed=true"
check_grep '^reason=newer$' "$OUT_NEW" "newer version reports reason=newer"
check_grep '^ARG TOR_VERSION=0\.4\.9\.18-1~resolute+1$' "$WORK/Dockerfile" \
    "newer version updates Dockerfile to latest in suite"

write_dockerfile "$WORK/Dockerfile"
OUT2="$WORK/out2"
: > "$OUT2"
if TOR_PACKAGES_FILE="$WORK/index-gone" TOR_DOCKERFILE="$WORK/Dockerfile" \
   GITHUB_OUTPUT="$OUT2" bash "$SCRIPT" >"$WORK/log2" 2>&1; then
    report 0 "removed pin exits 0"
else
    report 1 "removed pin exits 0"
fi
check_grep '^changed=true$' "$OUT2" "removed pin reports changed=true"
check_grep '^reason=removed$' "$OUT2" "removed pin reports reason=removed"
check_grep '^ARG TOR_VERSION=0\.4\.9\.18-1~resolute+1$' "$WORK/Dockerfile" \
    "removed pin is rewritten to the newest version of the suite"
check_no_grep '0\.4\.9\.99' "$WORK/Dockerfile" "a different suite is not chosen"
check_grep '^new=0\.4\.9\.18-1~resolute+1$' "$OUT2" "output names the new pin"
check_grep '^suite=resolute$' "$OUT2" "output names the derived suite"

write_dockerfile "$WORK/Dockerfile"
cp "$WORK/Dockerfile" "$WORK/Dockerfile.before"
OUT3="$WORK/out3"
: > "$OUT3"
set +e
TOR_PACKAGES_FILE="$WORK/index-nosuite" TOR_DOCKERFILE="$WORK/Dockerfile" \
    GITHUB_OUTPUT="$OUT3" bash "$SCRIPT" >"$WORK/log3" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    report 0 "no version for the suite exits non-zero"
else
    report 1 "no version for the suite exits non-zero"
fi
if cmp -s "$WORK/Dockerfile" "$WORK/Dockerfile.before"; then
    report 0 "failed run leaves the Dockerfile unchanged"
else
    report 1 "failed run leaves the Dockerfile unchanged"
fi

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
