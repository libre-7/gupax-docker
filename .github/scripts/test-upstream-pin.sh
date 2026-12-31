#!/bin/bash
# =============================================================================
# Fixtures for .github/scripts/update-upstream-pin.sh (review L3)
#
# Runs the real script against a fixture release list and sums file (the
# GUPAX_RELEASES_FILE / GUPAX_SHA256SUMS_FILE / GUPAX_PIN_FILE test seams),
# asserting the pin line is appended once, that a second run is a no-op, and
# that a sums file without the asset fails without touching the pin file.
#
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026  libre-7
# =============================================================================
set -e
set -o pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
SCRIPT="$ROOT/.github/scripts/update-upstream-pin.sh"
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

check_count() {
    local n
    n=$(grep -c "$1" "$2" || true)
    if [ "$n" = "$3" ]; then report 0 "$4"; else report 1 "$4"; fi
}

cat > "$WORK/releases.json" <<'JSON'
[
  {"tag_name":"v9.9.9","prerelease":false,"published_at":"2026-12-27T00:00:00Z",
   "assets":[{"name":"gupax-v9.9.9-linux-x64.tar.gz"}]}
]
JSON
HASH=1111111111111111111111111111111111111111111111111111111111111111
cat > "$WORK/sums.txt" <<SUMS
-----BEGIN PGP SIGNED MESSAGE-----
Hash: SHA512

${HASH}  gupax-v9.9.9-linux-x64.tar.gz
-----BEGIN PGP SIGNATURE-----
SUMS
printf '# pin file\nv2.0.1 gupax-v2.0.1-linux-x64.tar.gz deadbeef\n' > "$WORK/pin.txt"
cp "$WORK/pin.txt" "$WORK/pin-orig.txt"
printf 'FROM ubuntu:26.04\nARG GUPAX_VERSION=v2.0.1\nARG GUPAX_ASSET=gupax-v2.0.1-linux-x64.tar.gz\n' > "$WORK/Dockerfile"
cp "$WORK/Dockerfile" "$WORK/Dockerfile-orig"

OUT="$WORK/out1"
: > "$OUT"
if GUPAX_RELEASES_FILE="$WORK/releases.json" \
   GUPAX_SHA256SUMS_FILE="$WORK/sums.txt" \
   GUPAX_PIN_FILE="$WORK/pin.txt" \
   GUPAX_DOCKERFILE="$WORK/Dockerfile" \
   GITHUB_OUTPUT="$OUT" \
   bash "$SCRIPT" >"$WORK/log1" 2>&1; then
    report 0 "first run exits 0"
else
    report 1 "first run exits 0"
fi
check_grep '^changed=true$' "$OUT" "first run reports changed=true"
check_grep "^v9.9.9 gupax-v9.9.9-linux-x64.tar.gz ${HASH}$" "$WORK/pin.txt" \
    "the pin line is appended"
check_count '^v9.9.9 ' "$WORK/pin.txt" 1 "exactly one v9.9.9 line"
check_grep '^ARG GUPAX_VERSION=v9\.9\.9$' "$WORK/Dockerfile" \
    "Dockerfile ARG GUPAX_VERSION is updated"
check_grep '^ARG GUPAX_ASSET=gupax-v9\.9\.9-linux-x64\.tar\.gz$' "$WORK/Dockerfile" \
    "Dockerfile ARG GUPAX_ASSET is updated"

OUT2="$WORK/out2"
: > "$OUT2"
if GUPAX_RELEASES_FILE="$WORK/releases.json" \
   GUPAX_SHA256SUMS_FILE="$WORK/sums.txt" \
   GUPAX_PIN_FILE="$WORK/pin.txt" \
   GUPAX_DOCKERFILE="$WORK/Dockerfile" \
   GITHUB_OUTPUT="$OUT2" \
   bash "$SCRIPT" >"$WORK/log2" 2>&1; then
    report 0 "second run exits 0"
else
    report 1 "second run exits 0"
fi
check_grep '^changed=false$' "$OUT2" "second run reports changed=false"
check_count '^v9.9.9 ' "$WORK/pin.txt" 1 "a second run does not duplicate the pin"

cat > "$WORK/sums-bad.txt" <<SUMS
${HASH}  gupax-v9.9.9-linux-arm64.tar.gz
SUMS
# A fresh copy without the v9.9.9 pin, so the script reaches the sums lookup
# instead of short-circuiting on "already pinned" from the positive runs.
cp "$WORK/pin-orig.txt" "$WORK/pin-bad.txt"
cp "$WORK/Dockerfile-orig" "$WORK/Dockerfile-bad"
OUT3="$WORK/out3"
: > "$OUT3"
set +e
GUPAX_RELEASES_FILE="$WORK/releases.json" \
GUPAX_SHA256SUMS_FILE="$WORK/sums-bad.txt" \
GUPAX_PIN_FILE="$WORK/pin-bad.txt" \
GUPAX_DOCKERFILE="$WORK/Dockerfile-bad" \
GITHUB_OUTPUT="$OUT3" \
    bash "$SCRIPT" >"$WORK/log3" 2>&1
rc=$?
set -e
if [ "$rc" -ne 0 ]; then
    report 0 "missing asset hash exits non-zero"
else
    report 1 "missing asset hash exits non-zero"
fi
if cmp -s "$WORK/pin-bad.txt" "$WORK/pin-orig.txt"; then
    report 0 "failed run leaves the pin file unchanged"
else
    report 1 "failed run leaves the pin file unchanged"
fi
if cmp -s "$WORK/Dockerfile-bad" "$WORK/Dockerfile-orig"; then
    report 0 "failed run leaves the Dockerfile unchanged"
else
    report 1 "failed run leaves the Dockerfile unchanged"
fi
if grep -q 'changed=true' "$OUT3"; then
    report 1 "failed run does not report changed=true"
else
    report 0 "failed run does not report changed=true"
fi

echo
echo "RESULT: $pass passed, $fail failed"
[ "$fail" -eq 0 ]
