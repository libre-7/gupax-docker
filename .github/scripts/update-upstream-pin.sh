#!/usr/bin/env bash
# =============================================================================
# Check the newest upstream Gupax release against gupax-checksums.txt and add
# a pin when a new release appears (review L3).
#
# The image build auto-detects the newest semver-tagged upstream release, but
# nothing triggers a build when that changes: the publish workflow only runs
# on a push to main or a manual dispatch. This script is the detection half of
# the scheduled tracker workflow: it resolves the newest release with
# detect-gupax-version.sh, and if that release is not yet pinned in
# gupax-checksums.txt, it reads the release's SHA256SUMS, extracts the Linux
# x64 asset hash, and appends the pin line.
#
# Outputs (written to $GITHUB_OUTPUT when set, otherwise stdout):
#   changed=true|false
#   version, asset, sha256   (when changed=true)
#
# Test seams: GUPAX_RELEASES_FILE (passed through to detect-gupax-version.sh),
# GUPAX_SHA256SUMS_FILE (local sums instead of the download), GUPAX_PIN_FILE
# (alternate pin file), GUPAX_DOCKERFILE (alternate Dockerfile).
#
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026  libre-7
# =============================================================================
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/../.." && pwd)
DETECT="$ROOT/.github/scripts/detect-gupax-version.sh"
PIN=${GUPAX_PIN_FILE:-"$ROOT/gupax-checksums.txt"}
DOCKERFILE=${GUPAX_DOCKERFILE:-"$ROOT/Dockerfile"}
OUT=${GITHUB_OUTPUT:-}

emit() {
    if [ -n "$OUT" ]; then
        printf '%s\n' "$1" >> "$OUT"
    else
        printf '%s\n' "$1"
    fi
}

WORK=$(mktemp -d)
trap 'rm -rf "$WORK"' EXIT

# detect-gupax-version.sh writes release.env into its working directory.
(
    cd "$WORK"
    bash "$DETECT" >/dev/null
)
# shellcheck disable=SC1091
. "$WORK/release.env"

if awk -v v="$VERSION" -v a="$GUPAX_ASSET" \
    '$1 == v && $2 == a { found = 1 } END { exit !found }' "$PIN"; then
    echo "Upstream release $VERSION ($GUPAX_ASSET) is already pinned"
    emit "changed=false"
    exit 0
fi

if [ -n "${GUPAX_SHA256SUMS_FILE:-}" ]; then
    SUMS=$(cat "$GUPAX_SHA256SUMS_FILE") || {
        echo "ERROR: could not read GUPAX_SHA256SUMS_FILE=$GUPAX_SHA256SUMS_FILE" >&2
        exit 1
    }
else
    SUMS=$(curl -fsSL "https://github.com/gupax-io/gupax/releases/download/${VERSION}/SHA256SUMS") || {
        echo "ERROR: could not download SHA256SUMS for $VERSION" >&2
        exit 1
    }
fi

HASH=$(printf '%s\n' "$SUMS" | awk -v a="$GUPAX_ASSET" '$2 == a { print $1; exit }')
if ! grep -Eq '^[0-9a-f]{64}$' <<< "$HASH"; then
    echo "ERROR: no valid SHA256 for $GUPAX_ASSET in the SHA256SUMS of $VERSION" >&2
    exit 1
fi

printf '%s %s %s\n' "$VERSION" "$GUPAX_ASSET" "$HASH" >> "$PIN"
if [ -f "$DOCKERFILE" ]; then
    sed -i "s|^ARG GUPAX_VERSION=.*|ARG GUPAX_VERSION=${VERSION}|" "$DOCKERFILE"
    sed -i "s|^ARG GUPAX_ASSET=.*|ARG GUPAX_ASSET=${GUPAX_ASSET}|" "$DOCKERFILE"
fi
echo "Pinned new release: $VERSION $GUPAX_ASSET $HASH"
emit "changed=true"
emit "version=$VERSION"
emit "asset=$GUPAX_ASSET"
emit "sha256=$HASH"
