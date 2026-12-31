#!/bin/bash
# =============================================================================
# Gupax-docker Startup Script
# Starts Xvfb → openbox → x11vnc → websockify → Gupax
# Optional Tor daemon for monerod-over-Tor (TOR_ENABLED=true)
# SPDX-License-Identifier: GPL-3.0-or-later
# Copyright (C) 2024-2026  libre-7
# =============================================================================

set -e
set -o pipefail

# Stop one background process and wait for it.
#
# NEVER call a bare `wait` in teardown: with no operand it waits for *every*
# child of this script, so a cleanup that runs before a PID variable is
# assigned (a SIGTERM during startup, including the up-to-75s Tor bootstrap)
# would block on a still-running service until Docker SIGKILLs the container
# (#review H1).
#
#   $1 = PID (may be empty; then this is a no-op)
#   $2 = optional user[:group] to signal as. CAP_KILL is dropped in the shipped
#        capability profile, so root cannot signal Gupax (PUID) or Tor
#        (debian-tor) directly — a same-UID signal needs no capability.
stop_pid() {
    local pid="${1:-}" run_as="${2:-}"
    [ -n "$pid" ] || return 0
    if [ -n "$run_as" ] && command -v gosu >/dev/null 2>&1; then
        gosu "$run_as" kill "$pid" 2>/dev/null || kill "$pid" 2>/dev/null || true
    else
        kill "$pid" 2>/dev/null || true
    fi
    wait "$pid" 2>/dev/null || true
}

# Check whether a process is alive, signalling as its owner when CAP_KILL is
# dropped (root cannot `kill -0` a process owned by another UID).
pid_alive() {
    local pid="${1:-}" run_as="${2:-}"
    [ -n "$pid" ] || return 1
    if [ -n "$run_as" ] && command -v gosu >/dev/null 2>&1; then
        gosu "$run_as" kill -0 "$pid" 2>/dev/null
    else
        kill -0 "$pid" 2>/dev/null
    fi
}

# Cleanup function — stops all background processes gracefully.
#
# Idempotent on purpose: the signal path and the normal exit path both call it,
# and running teardown twice printed a duplicate shutdown sequence for no
# benefit (#review M1).
CLEANED=0
cleanup() {
    [ "$CLEANED" -eq 0 ] || return 0
    CLEANED=1

    echo ""
    echo "[*] Shutting down..."

    # Resolve the identity the GUI/mining stack runs as, once. PUID/PGID can be
    # unset if the signal arrives before start.sh assigned them.
    local gupax_id=""
    if [ -n "${PUID:-}" ] && [ -n "${PGID:-}" ] && [ "$PUID" != "0" ]; then
        gupax_id="$PUID:$PGID"
    fi

    echo "[*] Stopping Gupax..."
    stop_pid "${GUPAX_PID:-}" "$gupax_id"
    echo "[*] Stopping xdg-desktop-portal..."
    stop_pid "${PORTAL_PID:-}" "$gupax_id"
    echo "[*] Stopping D-Bus session..."
    stop_pid "${DBUS_SESSION_BUS_PID:-}" "$gupax_id"
    echo "[*] Stopping websockify..."
    stop_pid "${WEBSOCKIFY_PID:-}" "$gupax_id"
    echo "[*] Stopping x11vnc..."
    stop_pid "${X11VNC_PID:-}" "$gupax_id"
    # Belt-and-suspenders: remove the password temp file on shutdown
    # in case it wasn't cleaned up during startup (e.g., container was killed
    # before the startup-time rm could execute).
    if [ -n "${X11VNC_PASSFILE:-}" ]; then
        rm -f "$X11VNC_PASSFILE"
    fi
    echo "[*] Stopping openbox..."
    stop_pid "${OPENBOX_PID:-}" "$gupax_id"
    echo "[*] Stopping Tor..."
    stop_pid "${TOR_PID:-}" "${TOR_RUN_USER:-}"
    echo "[*] Stopping Xvfb..."
    stop_pid "${XVFB_PID:-}" "$gupax_id"
    echo "[+] Shutdown complete"
}

# A requested stop is not a crash. Tear down once, then exit 0 so `docker stop`
# and `docker compose down` are not recorded as 143 — a code that is
# indistinguishable from a crash in `docker inspect` and in the logs (#review
# M1). Gupax's own exit code still propagates on the normal path at the end of
# this script.
#
# SC2329: only reachable through the trap handlers below, which ShellCheck
# cannot see through because the command is a quoted string.
# shellcheck disable=SC2329
on_stop_signal() {
    # A second signal while teardown is already running must not abort it: the
    # re-entrant call would return from the CLEANED guard and then `exit 0`,
    # cutting the outer teardown short and leaving services running.
    [ "$CLEANED" -eq 0 ] || return 0
    echo ""
    echo "[*] Received SIG$1 — stopping"
    cleanup
    exit 0
}
trap 'on_stop_signal TERM' SIGTERM
trap 'on_stop_signal INT' SIGINT
trap 'on_stop_signal QUIT' SIGQUIT

echo "============================================="
echo "  Gupax-docker — Starting noVNC + Gupax"
echo "============================================="
echo ""
echo "  noVNC:  http://localhost:6080"
echo "  VNC:    localhost:5900"
echo ""
if [ "${TOR_ENABLED:-false}" = "true" ]; then
    echo "  Tor:    daemon ENABLED (SOCKS5 127.0.0.1:9050)"
    # Starting Tor and routing monerod through it are independent. Saying
    # "tx-only mode" here made operators believe traffic was anonymised when
    # monerod had no --tx-proxy (#GUP-14).
    echo "  Note:   Tor does NOT route anything by itself. Start monerod with"
    echo "          --tx-proxy=tor,127.0.0.1:9050 to send transactions through"
    echo "          it. P2P sync stays on clearnet."
    if [ "${MONERO_RPC_RESTRICTED:-true}" = "true" ]; then
        echo "  RPC:    recommended args include --restricted-rpc"
    else
        echo "  RPC:    recommended args are UNRESTRICTED (MONERO_RPC_RESTRICTED=false)"
    fi
else
    echo "  Tor:    disabled (set TOR_ENABLED=true to enable)"
fi
echo "============================================="

# Fix volume permissions — container starts as root, no setpriv needed
echo "[*] Fixing data directory permissions..."

# Detect the user to run Gupax as, matching the data volume owner.
# Must happen early — chown below needs to target the correct UID/GID.
#
# A fresh Docker named volume mounts root:root 0755, because this image
# deliberately does not pre-create the data path (see Dockerfile comment).
# The `|| echo` fallback only fires when the path is MISSING, so with a fresh
# volume stat succeeds and returns 0 — which would run the entire mining
# stack as root via gosu 0:0. Treat a detected 0 as "unset" and fall back to
# the image's miner user (useradd -r default) instead.
# The image creates `miner` with `useradd -r`, so its UID is whatever the system
# range allocates — do not assume 999. Resolve it once; keep 999 only as a
# last-resort fallback for an image that has no `miner` account.
MINER_UID=$(id -u miner 2>/dev/null || echo 999)
MINER_GID=$(id -g miner 2>/dev/null || echo 999)

_det_uid=$(stat -c '%u' /home/miner/.local/share/gupax 2>/dev/null || echo "$MINER_UID")
_det_gid=$(stat -c '%g' /home/miner/.local/share/gupax 2>/dev/null || echo "$MINER_GID")
if [ "$_det_uid" = "0" ]; then
    echo "[!] Data volume is root-owned (fresh Docker volume) — defaulting PUID to $MINER_UID (miner)"
    _det_uid=$MINER_UID
fi
if [ "$_det_gid" = "0" ]; then
    _det_gid=$MINER_GID
fi
PUID=${PUID:-$_det_uid}
PGID=${PGID:-$_det_gid}

# Resolve/create the runtime principal before anything needs it. The gupax
# group is created here unconditionally — the previous inline block only ran
# when the UID was absent, so the default 999 path (miner) never created it
# (#GUP-01). The script also validates that both IDs are numeric and non-root.
if ! /usr/local/bin/setup-runtime-user.sh; then
    echo "[ERROR] Failed to prepare the runtime user — refusing to start."
    echo "        PUID/PGID must be numeric, non-root, and creatable in this image."
    exit 1
fi

# gosu must work. Failing closed before starting any service is the only way
# the non-root guarantee holds for the GUI stack and mining stack (#GUP-05).
if ! command -v gosu >/dev/null 2>&1; then
    echo "[ERROR] gosu is missing from the image — cannot drop privileges."
    exit 1
fi
RUN_ID="$PUID:$PGID"
if ! gosu "$RUN_ID" true 2>/dev/null; then
    echo "[ERROR] Cannot switch to UID:$PUID GID:$PGID via gosu."
    echo "        Check that PUID/PGID are numeric, exist (or were created), and"
    echo "        that this container is allowed to call setgroups/setuid."
    echo "        Refusing to run the GUI and mining stack as root."
    exit 1
fi

# Pre-create Gupax binary subdirectories on the persistent volume and symlink
# them into /usr/local/bin/gupax/ so Gupax downloads binaries to the volume,
# not to the root-owned, non-persistent image layer.
for dir in p2pool node xmrig xmrig-proxy; do
    mkdir -p /home/miner/.local/share/gupax/$dir
    ln -sfn /home/miner/.local/share/gupax/$dir /usr/local/bin/gupax/$dir
done

# Safety net: Unraid FUSE filesystems (fuse.shfs) silently ignore chown.
# Detect the filesystem type and apply relaxed permissions only when needed.
FS_TYPE=$(stat -f -c '%T' /home/miner/.local/share/gupax 2>/dev/null || echo "unknown")
# Make parent directories traversable (needed for any Docker volume).
chmod a+rx /home/miner /home/miner/.local /home/miner/.local/share 2>/dev/null || true

if [ "$FS_TYPE" = "fuse.shfs" ] || [ "$FS_TYPE" = "fuseblk" ]; then
    # Unraid FUSE: chown is silently ignored, so try group ownership first. The
    # shared probe below decides whether that actually worked.
    echo "[*] Detected FUSE filesystem ($FS_TYPE) — trying group-based permissions"
    chgrp -R gupax /home/miner/.local/share/gupax 2>/dev/null || true
    chmod -R g+rwX,o-rwx /home/miner/.local/share/gupax 2>/dev/null || true
    chmod a+rwX /home/miner/.bitmonero 2>/dev/null || true
else
    # Normal filesystem: chown actually works.
    # Target the gosu-dropped PUID/PGID (detected above), not the image-layer
    # 'miner' user, so Gupax can write as the correct UID.
    echo "[*] Non-FUSE filesystem ($FS_TYPE) — applying standard permissions for UID:$PUID GID:$PGID"
    chown -R "$PUID:$PGID" /home/miner/.local/share/gupax 2>/dev/null || true
    chmod -R u+rwX,go+rX /home/miner/.local/share/gupax 2>/dev/null || true
    chown "$PUID:$PGID" /home/miner/.bitmonero 2>/dev/null || true
    chmod u+rwX,go+rX /home/miner/.bitmonero 2>/dev/null || true
fi

# Verify whichever strategy ran above, on every directory Gupax actually writes.
#
# Two things made the old root-only probe dangerous:
#   * gosu sets only the primary GID and drops supplementary groups (verified
#     against the shipped gosu), so the Gupax process never carries the `gupax`
#     group. `chgrp gupax` therefore grants it nothing, and the `o-rwx` above
#     actively removes the access it would otherwise have had.
#   * this script creates p2pool/node/xmrig/xmrig-proxy as root at every start.
#     The volume root can already be PUID-owned from earlier runs, so a root-only
#     probe passes while a freshly created subdirectory is unreachable. Gupax
#     then aborts at startup with
#       "Gupax P2Pool Stats: Permission denied (os error 13)"
#     and skips init_auto().
_denied=""
for _d in "" /p2pool /node /xmrig /xmrig-proxy; do
    gosu "$PUID:$PGID" test -w "/home/miner/.local/share/gupax$_d" 2>/dev/null \
        || _denied="/home/miner/.local/share/gupax$_d"
done
if [ -n "$_denied" ]; then
    echo "[!] WARNING: UID:$PUID cannot write $_denied"
    echo "    gosu drops supplementary groups, so the gupax group cannot help here."
    echo "    Falling back to world-writable volume permissions. Binaries are"
    echo "    never executed as root, so this is data tampering, not privesc."
    chmod -R a+rwX /home/miner/.local/share/gupax 2>/dev/null || true
fi

# Runtime directories Gupax and the portal expect, which the image does not
# create. Both failures are visible in the log but harmless to correctness, so
# they are best-effort: if a directory cannot be made, startup continues exactly
# as it did before.
#
#   ~/.cache — wgpu writes its shader cache there. `useradd -m` creates
#   /home/miner as 0750 owned by miner, and the chmod above widens it to 0755:
#   traversable, not writable. When PUID is not the image's `miner` account (the
#   normal Unraid 99:100 case) Gupax cannot create it and logs
#     "Failed to create /home/miner/.cache for shader cache (Permission denied)".
#
#   XDG_RUNTIME_DIR — required by GTK/zbus/portal clients; the spec wants it mode
#   0700 owned by the user. Without it Gupax logs
#     "error: XDG_RUNTIME_DIR is not set in the environment".
#   Root still reaches a 0700 directory through DAC_OVERRIDE, which the shipped
#   capability profile includes.
GUPAX_CACHE_DIR=/home/miner/.cache
if mkdir -p "$GUPAX_CACHE_DIR" 2>/dev/null; then
    chown "$PUID:$PGID" "$GUPAX_CACHE_DIR" 2>/dev/null || true
    chmod u+rwX,go-rwx "$GUPAX_CACHE_DIR" 2>/dev/null || true
    export XDG_CACHE_HOME="$GUPAX_CACHE_DIR"
fi

XDG_RUNTIME_DIR="/tmp/runtime-${PUID}"
if mkdir -p "$XDG_RUNTIME_DIR" 2>/dev/null; then
    chown "$PUID:$PGID" "$XDG_RUNTIME_DIR" 2>/dev/null || true
    chmod 700 "$XDG_RUNTIME_DIR" 2>/dev/null || true
    export XDG_RUNTIME_DIR
fi

# Display number for Xvfb
DISPLAY_NUM=:1
SCREEN_RESOLUTION=${SCREEN_RESOLUTION:-1920x1080x24}
# Validate format: must be WxHxD with strictly positive integers.
# Each component is matched as [1-9][0-9]* so degenerate values (0x0x0,
# 0x1080x24) are rejected — Xvfb would fail obscurely on a zero dimension.
if ! grep -qE '^[1-9][0-9]*x[1-9][0-9]*x[1-9][0-9]*$' <<< "$SCREEN_RESOLUTION"; then
    echo "[!] Invalid SCREEN_RESOLUTION '$SCREEN_RESOLUTION' — using default 1920x1080x24"
    SCREEN_RESOLUTION="1920x1080x24"
fi

# ── Tor daemon (optional) ──────────────────────────────────────────────────
# Remove stale signal file from a previous run in case Tor is now disabled;
# the Tor block below re-creates it only if Tor actually starts successfully.
rm -f /home/miner/.tor/tor_enabled
if [ "${TOR_ENABLED:-false}" = "true" ]; then
    echo "[*] Tor is enabled — starting Tor daemon..."

    # Prepare Tor directories with restrictive permissions (required for HS)
    mkdir -p /home/miner/.tor
    chmod 700 /home/miner/.tor

    # Run Tor unprivileged when the volume permits (#GUP-13). The packaged
    # torrc's default `User debian-tor` does not apply to our generated file.
    TOR_RUN_USER=""
    if getent passwd debian-tor >/dev/null 2>&1; then
        chown -R debian-tor:debian-tor /home/miner/.tor 2>/dev/null || true
        if gosu debian-tor test -w /home/miner/.tor 2>/dev/null; then
            TOR_RUN_USER="debian-tor"
        fi
    fi
    if [ -n "$TOR_RUN_USER" ]; then
        TOR_USER_LINE="User $TOR_RUN_USER"
        echo "[+] Tor will run as $TOR_RUN_USER"
    else
        chown root:root /home/miner/.tor 2>/dev/null || true
        TOR_USER_LINE=""
        echo "[!] WARNING: .tor is not writable by debian-tor (FUSE?) — Tor will run as root"
    fi

    # Wallet RPC over the hidden service is opt-in (#GUP-04). monerod's RPC is
    # unauthenticated and unrestricted unless the operator pasted
    # --restricted-rpc, and the container cannot enforce that. Publishing the
    # port by default handed anyone with the .onion admin RPC.
    HS_RPC_LINE=""
    if [ "${TOR_EXPOSE_RPC:-false}" = "true" ]; then
        HS_RPC_LINE="HiddenServicePort 18081 127.0.0.1:18081"
        echo "[!] TOR_EXPOSE_RPC=true — wallet RPC will be reachable over the .onion."
        if [ "${MONERO_RPC_RESTRICTED:-true}" != "true" ]; then
            echo "[!] WARNING: MONERO_RPC_RESTRICTED is not true. That exposes"
            echo "    UNAUTHENTICATED admin RPC (stop daemon, ban peers) to anyone"
            echo "    who learns the .onion address."
        fi
    else
        echo "[*] Wallet RPC over Tor: disabled (set TOR_EXPOSE_RPC=true to publish 18081)"
    fi

    # Generate minimal torrc: SOCKS5 outbound proxy + hidden service for monerod.
    # ControlPort + cookie auth let the healthcheck assert real bootstrap
    # (PROGRESS=100), not just a listening socket (#GUP-06).
    cat > /home/miner/.tor/torrc <<TORRC
SocksPort 127.0.0.1:9050
ControlPort 127.0.0.1:9051
CookieAuthentication 1
CookieAuthFile /home/miner/.tor/control_auth_cookie
DataDirectory /home/miner/.tor
PidFile /home/miner/.tor/tor.pid
${TOR_USER_LINE}
HiddenServiceDir /home/miner/.tor/hs_monerod
HiddenServicePort 18084 127.0.0.1:18086
${HS_RPC_LINE}
TORRC
    chmod 600 /home/miner/.tor/torrc
    if [ -n "$TOR_RUN_USER" ]; then
        chown "$TOR_RUN_USER:$TOR_RUN_USER" /home/miner/.tor/torrc 2>/dev/null || true
    fi

    /usr/sbin/tor --torrc-file /home/miner/.tor/torrc &
    TOR_PID=$!

    echo "[*] Waiting for Tor SOCKS proxy (127.0.0.1:9050) to be ready..."
    for i in $(seq 1 30); do
        if ! pid_alive "$TOR_PID" "$TOR_RUN_USER"; then
            echo "[!] WARNING: Tor process exited unexpectedly"
            break
        fi
        if nc -z -w 1 127.0.0.1 9050 2>/dev/null; then
            echo "[+] Tor SOCKS proxy is ready (127.0.0.1:9050)"
            break
        fi
        if [ "$i" -eq 30 ]; then
            echo "[!] WARNING: Tor SOCKS proxy did not become ready within 30s — continuing anyway"
        else
            sleep 1
        fi
    done

    # ── Hidden Service .onion address ───────────────────────────────────────
    HS_HOSTNAME=""
    if pid_alive "$TOR_PID" "$TOR_RUN_USER"; then
        echo "[*] Waiting for hidden service .onion address..."
        for i in $(seq 1 30); do
            if ! pid_alive "$TOR_PID" "$TOR_RUN_USER"; then
                echo "[!] WARNING: Tor process exited before generating .onion address"
                break
            fi
            if [ -f /home/miner/.tor/hs_monerod/hostname ]; then
                HS_HOSTNAME=$(tr -d '[:space:]' < /home/miner/.tor/hs_monerod/hostname 2>/dev/null)
                if [ -n "$HS_HOSTNAME" ]; then
                    break
                fi
            fi
            if [ "$i" -eq 30 ]; then
                echo "[!] WARNING: Hidden service .onion address not generated in time"
            else
                sleep 1
            fi
        done
    fi

    if [ -n "$HS_HOSTNAME" ]; then
        echo "[+] Monero .onion: ${HS_HOSTNAME}"
        echo "    │ P2P inbound:  ${HS_HOSTNAME}:18084"
        if [ -n "$HS_RPC_LINE" ]; then
            echo "    │ Wallet RPC:   ${HS_HOSTNAME}:18081"
            echo "    │"
            echo "    │ Connect wallets over Tor:"
            echo "    │   monero-wallet-cli --proxy 127.0.0.1:9050 \\"
            echo "    │     --daemon-address ${HS_HOSTNAME}:18081 \\"
            echo "    │     --trusted-daemon"
            echo "    │"
            echo "    │ Mobile wallets (Cake, Monerujo): add .onion as remote node."
        else
            echo "    │ Wallet RPC:   not published (TOR_EXPOSE_RPC=false)"
        fi
        # This claim must be gated: it was previously printed unconditionally,
        # so setting MONERO_RPC_RESTRICTED=false still told the operator "RPC
        # is restricted" while the args block below omitted --restricted-rpc.
        # 18081 is not published by default, but if an operator maps it while
        # running an unrestricted daemon, that RPC is unauthenticated on the
        # network.
        if [ "${MONERO_RPC_RESTRICTED:-true}" = "true" ]; then
            echo "    │ RPC is restricted — read-only wallet operations, no admin access."
        else
            echo "    │ ⚠️  RPC is UNRESTRICTED — full admin commands are reachable."
            echo "    │ ⚠️  Port 18081 is unauthenticated. Do not port-forward it."
        fi
        echo ""
        HS_KEY="${HS_HOSTNAME}"
        echo "[+] Recommended monerod arguments (Gupax → Node → Arguments):"
        if [ "${MONERO_RPC_RESTRICTED:-true}" = "true" ]; then
            echo "    --restricted-rpc"
        fi
        # --rpc-login is not recommended here: Gupax's internal watchdog has
        # no RPC authentication support and will fail (HTTP 401), preventing
        # the Node tab from showing green and blocking P2Pool startup.
        # P2Pool v4.x also rejects --rpc-login=user:pass (= syntax).
        # Use --restricted-rpc for loopback-only RPC access (sufficient here).
        echo "    --tx-proxy=tor,127.0.0.1:9050"
        echo "    --anonymous-inbound=${HS_KEY}:18084,127.0.0.1:18086,40"
        # Persist for reference across container restarts
        echo "Monero .onion: ${HS_HOSTNAME}" > /home/miner/.tor/monerod_onion.txt
        {
            if [ -n "$HS_RPC_LINE" ]; then
                echo ""
                echo "Wallet RPC — connect wallets via Tor:"
                echo "  ${HS_HOSTNAME}:18081"
            else
                echo ""
                echo "Wallet RPC over Tor: disabled (TOR_EXPOSE_RPC=false)"
            fi
            echo ""
            echo "Monerod arguments (Gupax → Node → Arguments):"
        } >> /home/miner/.tor/monerod_onion.txt
        if [ "${MONERO_RPC_RESTRICTED:-true}" = "true" ]; then
            echo "  --restricted-rpc" >> /home/miner/.tor/monerod_onion.txt
        fi
        # --rpc-login omitted: Gupax watchdog has no auth support (HTTP 401).
        # --restricted-rpc is sufficient for loopback-only RPC access.
        echo "  --tx-proxy=tor,127.0.0.1:9050" >> /home/miner/.tor/monerod_onion.txt
        echo "  --anonymous-inbound=${HS_KEY}:18084,127.0.0.1:18086,40" >> /home/miner/.tor/monerod_onion.txt
    fi
    # Signal file so the Docker health check knows Tor was requested — even if
    # Tor failed to start above, leaving this marker ensures healthcheck.sh
    # marks the container unhealthy instead of silently passing.
    touch /home/miner/.tor/tor_enabled
else
    TOR_PID=""
fi

# Prepare X11 socket directory so non-root Xvfb can bind its display socket.
mkdir -p /tmp/.X11-unix
chown root:root /tmp/.X11-unix 2>/dev/null || true
chmod 1777 /tmp/.X11-unix

# Remove stale X lock file and socket from previous runs
rm -f "/tmp/.X${DISPLAY_NUM#*:}-lock" "/tmp/.X11-unix/X${DISPLAY_NUM#*:}" 2>/dev/null || true

# Kill any stale Xvfb process still holding the display
for pid in $(pgrep -x Xvfb 2>/dev/null || true); do
    if gosu "$RUN_ID" kill -9 "$pid" 2>/dev/null || kill -9 "$pid" 2>/dev/null; then
        echo "[*] Killed stale Xvfb (PID $pid)"
    fi
done

# Start Xvfb (virtual framebuffer) unprivileged
echo "[*] Starting Xvfb on $DISPLAY_NUM as UID:$PUID GID:$PGID..."
gosu "$RUN_ID" env HOME=/home/miner Xvfb "$DISPLAY_NUM" -screen 0 "$SCREEN_RESOLUTION" -nolisten tcp &
XVFB_PID=$!

# Wait for Xvfb to start
sleep 2

# Verify Xvfb is running
if ! pid_alive "$XVFB_PID" "$RUN_ID"; then
    echo "[ERROR] Xvfb failed to start"
    cleanup
    exit 1
fi
echo "[+] Xvfb started on $DISPLAY_NUM"

# Start openbox (window manager — required for XI2 keyboard focus routing)
# Uses a minimal locked-down config with no root menus or exec bindings.
echo "[*] Starting openbox..."
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
    openbox --config-file /usr/local/share/gupax-docker/openbox-rc.xml &>/dev/null &
OPENBOX_PID=$!
sleep 0.5
if ! pid_alive "$OPENBOX_PID" "$RUN_ID"; then
    echo "[!] openbox failed, retrying..."
    sleep 1
    gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
        openbox --config-file /usr/local/share/gupax-docker/openbox-rc.xml &>/dev/null &
    OPENBOX_PID=$!
fi
echo "[+] openbox started (PID $OPENBOX_PID)"
sleep 1

# Configure keyboard layout for winit (Gupax's windowing library)
echo "[*] Configuring keyboard layout..."
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
    setxkbmap us 2>/dev/null || echo "[!] setxkbmap failed (non-fatal)"

# Start x11vnc (VNC server sharing Xvfb)
echo "[*] Starting x11vnc on port 5900..."
# VNC authentication — use VNC_AUTH_TOKEN if set, otherwise disable auth.
# Uses -passwdfile instead of -passwd to avoid exposing the password in
# /proc/PID/cmdline and to handle passwords with spaces or special characters.
X11VNC_PASSFILE=""
if [ -n "$VNC_AUTH_TOKEN" ]; then
    # RFB VNC authentication uses a fixed 8-byte DES key: x11vnc silently
    # truncates longer values. Say so instead of implying the full token is
    # in effect (#GUP-20).
    if [ "${#VNC_AUTH_TOKEN}" -gt 8 ]; then
        echo "[!] WARNING: VNC_AUTH_TOKEN is ${#VNC_AUTH_TOKEN} characters, but VNC"
        echo "    authentication uses only the first 8. Choose a short passphrase or"
        echo "    put a real authenticating proxy in front of noVNC."
    fi
    X11VNC_PASSFILE=$(mktemp)
    printf '%s' "$VNC_AUTH_TOKEN" > "$X11VNC_PASSFILE"
    chown "$RUN_ID" "$X11VNC_PASSFILE"
    chmod 600 "$X11VNC_PASSFILE"
    echo "[*] VNC authentication: enabled (VNC_AUTH_TOKEN is set)"
    gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
        x11vnc -display "$DISPLAY_NUM" -forever -shared -rfbport 5900 \
        -passwdfile "$X11VNC_PASSFILE" -noxfixes -cursor arrow &
else
    # No password: bind x11vnc to loopback only. noVNC still works (websockify
    # proxies over localhost), but publishing 5900 can no longer expose an
    # unauthenticated desktop — Docker's DNAT targets the container IP, not
    # loopback (#GUP-03).
    echo "[*] VNC authentication: DISABLED — x11vnc bound to loopback only."
    echo "    Set VNC_AUTH_TOKEN before publishing port 5900."
    gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
        x11vnc -display "$DISPLAY_NUM" -forever -shared -rfbport 5900 \
        -nopw -localhost -noxfixes -cursor arrow &
fi
X11VNC_PID=$!
# Poll until x11vnc opens port 5900 (or exits) before deleting the passwdfile,
# rather than relying on a fixed sleep that can race under heavy I/O (L1).
for _ in $(seq 1 50); do
    if ! pid_alive "$X11VNC_PID" "$RUN_ID"; then
        break
    fi
    if nc -z -w 1 127.0.0.1 5900 2>/dev/null; then
        break
    fi
    sleep 0.1
done
if [ -n "$X11VNC_PASSFILE" ]; then
    rm -f "$X11VNC_PASSFILE"
fi

# Re-enable X autorepeat that x11vnc disables on client connect (run 3x as x11vnc recommends)
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" xset r on 2>/dev/null || true
sleep 0.5
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" xset r on 2>/dev/null || true
sleep 0.5
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" xset r on 2>/dev/null || true
sleep 1

# Verify x11vnc is running
if ! pid_alive "$X11VNC_PID" "$RUN_ID"; then
    echo "[ERROR] x11vnc failed to start"
    cleanup
    exit 1
fi
echo "[+] x11vnc started on port 5900"

# Start noVNC
echo "[*] Starting noVNC on port 6080..."
gosu "$RUN_ID" env HOME=/home/miner websockify --web /usr/share/novnc 6080 127.0.0.1:5900 &
WEBSOCKIFY_PID=$!

# Re-enable X autorepeat after noVNC connects (x11vnc disables it on client connect)
sleep 2
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" xset r on 2>/dev/null || true

# Optional diagnostics for input problems (keyboard ignored, wrong focus).
# Off by default so the normal startup log stays short; enable with
# GUPAX_DEBUG=true when troubleshooting.
if [ "${GUPAX_DEBUG:-false}" = "true" ]; then
    echo "[D] Keyboard repeat setting:"
    gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
        xset q 2>/dev/null | grep -A2 "Keyboard" || echo "[D] xset q failed"
    echo "[D] X input devices:"
    gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
        xinput list 2>/dev/null || echo "[D] xinput failed"
fi

# Verify websockify is running
if ! pid_alive "$WEBSOCKIFY_PID" "$RUN_ID"; then
    echo "[ERROR] websockify failed to start"
    cleanup
    exit 1
fi
echo "[+] noVNC started on port 6080"
echo ""
echo "[*] noVNC web interface ready at http://localhost:6080"
echo "[*] Gupax GUI should appear automatically"
echo ""

# Start D-Bus session for file dialog support (zenity, xdg-desktop-portal, etc.)
# Must run as the runtime user so Gupax passes D-Bus EXTERNAL UID auth.
echo "[*] Starting D-Bus session..."
eval "$(gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" dbus-launch --sh-syntax)"
export DBUS_SESSION_BUS_ADDRESS
echo "[+] D-Bus session started"

# Start xdg-desktop-portal (file picker backend for GTK/zenity)
echo "[*] Starting xdg-desktop-portal..."
gosu "$RUN_ID" env HOME=/home/miner DISPLAY="$DISPLAY_NUM" \
    DBUS_SESSION_BUS_ADDRESS="$DBUS_SESSION_BUS_ADDRESS" \
    XDG_RUNTIME_DIR="${XDG_RUNTIME_DIR:-}" \
    /usr/libexec/xdg-desktop-portal &
PORTAL_PID=$!
echo "[+] xdg-desktop-portal started (PID $PORTAL_PID)"

# Start Gupax — runs as child of this script so cleanup() can manage it.
# The runtime user and gosu privilege drop were already verified at the top.
echo "[*] Starting Gupax..."
echo "[*] Running Gupax as UID:$PUID GID:$PGID"
gosu "$RUN_ID" env HOME=/home/miner /usr/local/bin/gupax/gupax &
GUPAX_PID=$!
echo "[+] Gupax started (PID $GUPAX_PID)"

# Wait specifically for Gupax — other services dying should NOT kill the container.
echo "[*] All services running. Press Ctrl+C to stop."
echo ""
# Guard the wait: under `set -e`, a non-zero Gupax exit (a crash — exactly when
# cleanup is needed) would abort the script here, skipping cleanup() and losing
# the exit code. Temporarily disable -e so we always reach teardown below.
set +e
wait $GUPAX_PID
EXIT_CODE=$?
set -e

# Reached only when Gupax exited on its own (crash, or Quit from the GUI). A
# requested stop exits from the signal handler above and never gets here, so
# this path is the one that reports a real exit code.
echo ""
echo "[*] Gupax exited (code: $EXIT_CODE)"
cleanup
exit $EXIT_CODE
