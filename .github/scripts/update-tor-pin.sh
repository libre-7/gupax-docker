#!/usr/bin/env bash
# =============================================================================
# Check the pinned Tor package against the Tor Project's apt pool and bump it
# when the pinned version is gone (enhancement 2026-12-27).
#
# The image pins tor=<pin> from deb.torproject.org. When the Tor Project
# removes that version from the pool the build fails at apt — twice in six
# weeks (0.4.9.14 -> 0.4.9.16 -> 0.4.9.18) before this tracker existed. This
# script is the detection half of the scheduled track-tor workflow: it reads
# ARG TOR_VERSION from the Dockerfile, derives the apt suite from the pin
# suffix (0.4.9.18-1~resolute+1 -> resolute), fetches the suite's Packages
# index, and when the pinned version is no longer listed, rewrites the ARG to
# the newest version of that suite.
#
# Outputs (written to $GITHUB_OUTPUT when set, otherwise stdout):
#   changed=true|false
#   old, new, suite   (when changed=true)
#
# Test seams: TOR_PACKAGES_FILE (local Packages index), TOR_DOCKERFILE (copy).
#
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026  libre-7
# =============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DOCKERFILE=${TOR_DOCKERFILE:-"$ROOT/Dockerfile"}
OUT=${GITHUB_OUTPUT:-}

emit() {
    if [ -n "$OUT" ]; then
        printf '%s\n' "$1" >> "$OUT"
    else
        printf '%s\n' "$1"
    fi
}

die() {
    echo "ERROR: $*" >&2
    exit 1
}

PIN=$(sed -n 's/^ARG TOR_VERSION=//p' "$DOCKERFILE" | head -1)
[ -n "$PIN" ] || die "could not read ARG TOR_VERSION from $DOCKERFILE"

# The Debian version carries its suite: 0.4.9.18-1~resolute+1 -> resolute.
SUITE=$(printf '%s\n' "$PIN" | sed -n 's/.*~\([a-z][a-z]*\)+.*/\1/p')
[ -n "$SUITE" ] || die "could not derive the apt suite from TOR_VERSION=$PIN"

if [ -n "${TOR_PACKAGES_FILE:-}" ]; then
    INDEX=$(cat "$TOR_PACKAGES_FILE") || die "could not read TOR_PACKAGES_FILE=$TOR_PACKAGES_FILE"
else
    INDEX=$(curl -fsSL "https://deb.torproject.org/torproject.org/dists/${SUITE}/main/binary-amd64/Packages") \
        || die "could not download the ${SUITE} Packages index"
fi

VERSIONS=$(printf '%s\n' "$INDEX" | awk '/^Package: /{p=$2} /^Version: /{if (p=="tor") print $2}')

LATEST=$(printf '%s\n' "$VERSIONS" | grep -F "~${SUITE}+" | sort -V | tail -1 || true)
[ -n "$LATEST" ] || die "no tor version for suite ${SUITE} in the pool (current pin: ${PIN})"

if [ "$PIN" = "$LATEST" ]; then
    echo "Tor pin $PIN is already the newest in the ${SUITE} pool"
    emit "changed=false"
    exit 0
fi

if grep -Fxq "$PIN" <<< "$VERSIONS"; then
    REASON="newer"
else
    REASON="removed"
fi

sed -i "s|^ARG TOR_VERSION=.*|ARG TOR_VERSION=${LATEST}|" "$DOCKERFILE"
echo "Tor pin moved ${PIN} -> ${LATEST} (${SUITE}, reason: ${REASON})"
emit "changed=true"
emit "old=${PIN}"
emit "new=${LATEST}"
emit "suite=${SUITE}"
emit "reason=${REASON}"
