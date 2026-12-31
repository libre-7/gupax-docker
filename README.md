<img src="https://raw.githubusercontent.com/gupax-io/gupax/main/assets/images/banner.png" width="600">

[![Build Status](https://img.shields.io/github/actions/workflow/status/libre-7/gupax-docker/docker-publish.yml?branch=main&style=flat-square&logo=github&label=build)](https://github.com/libre-7/gupax-docker/actions)
[![License](https://img.shields.io/github/license/libre-7/gupax-docker?style=flat-square&color=blue)](https://github.com/libre-7/gupax-docker/blob/main/LICENSE)
[![Docker Hub](https://img.shields.io/docker/pulls/libre7/gupax-docker?style=flat-square&color=blue&logo=docker)](https://hub.docker.com/r/libre7/gupax-docker)
[![Image Size](https://img.shields.io/docker/image-size/libre7/gupax-docker/latest?style=flat-square&logo=docker&color=blueviolet)](https://hub.docker.com/r/libre7/gupax-docker)

> Docker packaging for [Gupax](https://github.com/gupax-io/gupax) — the GUI that unites [P2Pool](https://github.com/SChernykh/p2pool) and [XMRig](https://github.com/xmrig/xmrig) for easy, decentralized Monero mining. Optional built-in **🧅 Tor hidden service** for private transaction relay.

**Self-contained with noVNC** — access the Gupax GUI directly from your web browser. No X11 server or additional setup needed.

---

## ✨ Features

| Feature | Description |
|---|---|
| 🌐 **Browser Access** | noVNC web interface — just open `http://localhost:6080` |
| 🖥️ Gupax GUI | Full graphical interface for P2Pool + XMRig mining |
| 🔗 Decentralized mining | P2Pool provides trustless, decentralized Monero mining |
| 💾 Persistent config | Gupax settings persist across container restarts |
| 🔄 Restart on exit | `restart: unless-stopped` restarts the container when Gupax **exits**. A hung GUI (container `Up`, health `unhealthy`) is reported by the health check, not auto-restarted |
| 📊 Mining dashboard | Real-time hashrate, shares, payouts, and node status |
| 🔧 XMRig proxy | Built-in proxy for connecting external miners |
| 🧅 Tor hidden service | Optional — expose your node as a `.onion` for private transactions |

---

## 📋 Prerequisites

- [Docker](https://docs.docker.com/get-docker/) (v20.10+)
- [Docker Compose](https://docs.docker.com/compose/install/) (v2.0+)
- A Monero wallet address (for mining payouts)
- A web browser (any modern browser)

---

## 🚀 Quick Start

### Option 1: Docker Compose (recommended)

```bash
# 1. Clone the repository
git clone https://github.com/libre-7/gupax-docker.git
cd gupax-docker

# 2. Copy and edit environment file
cp .env.example .env

# 3. Start the container
docker compose up -d

# 4. Open your browser
open http://localhost:6080
```

```bash
# Pull and run — mirrors docker-compose.yml: capability drop, init/reaper,
# 30s stop grace period, and the gupax-tor volume for a persistent .onion.
docker run -d \
  --name gupax \
  --init \
  --restart unless-stopped \
  --stop-timeout 30 \
  --cap-drop=ALL \
  --cap-add=SETUID --cap-add=SETGID --cap-add=DAC_OVERRIDE \
  --cap-add=FOWNER --cap-add=CHOWN \
  -p 6080:6080 \
  -p 3333:3333 \
  -p 37889:37889 \
  -p 18080:18080 \
  -v gupax-data:/home/miner/.local/share/gupax \
  -v gupax-monero:/home/miner/.bitmonero \
  -v gupax-tor:/home/miner/.tor \
  -e TOR_ENABLED=false \
  -e PUID=999 \
  -e PGID=999 \
  libre7/gupax-docker:latest

# Open browser
open http://localhost:6080
```

> **Warning:** the `docker run` form does not read `.env`. Pass configuration
> with `-e` (for example `-e VNC_AUTH_TOKEN=...`), or use Compose, which
> interpolates every variable from `.env`.

Click **Connect** on the noVNC page — no password required by default.

---


## 🧅 Tor (Optional)

When `TOR_ENABLED=true`, the container starts a Tor daemon with a **SOCKS5 proxy** on `127.0.0.1:9050` and a **hidden service** that exposes your Monero node as a `.onion` address:

See the [Ports table](#ports) in Configuration for all Tor-related ports (`18081`, `18084`, `18086`). In short:

| Port | Service |
|------|---------|
| `<onion>:18081` | Wallet RPC — **disabled by default**; opt in with `TOR_EXPOSE_RPC=true` (use `--restricted-rpc`) |
| `<onion>:18084` | P2P inbound — other Tor peers relay transactions here |

> **Note on `--tx-proxy` syntax:** the argument has two separate fields —
> `<zone>,[scheme://]host:port`. The zone must be `tor` (or `i2p`/`public`);
> monerod rejects anything else and exits with `Invalid network for --tx-proxy`.
> So `--tx-proxy=tor,127.0.0.1:9050` is correct, and `socks5,127.0.0.1:9050`
> will **not** start. An optional `socks5://` scheme belongs on the address
> (`tor,socks5://127.0.0.1:9050`); it is unnecessary here, since Tor's SocksPort
> accepts the SOCKS4a CONNECT that the plain form produces.

The container runs in **tx-only** mode **when monerod is started with the recommended `--tx-proxy` argument below**: P2P blockchain sync stays on clearnet, and only wallet-originated transactions are routed through Tor. This keeps bandwidth through Tor negligible (~2 KB per transaction) while still protecting transaction privacy.

> **`TOR_ENABLED=true` starts the daemon; it does not route anything by itself.**
> Transaction privacy depends on monerod's `--tx-proxy=tor,127.0.0.1:9050`
> argument. Without it, monerod broadcasts on clearnet even though Tor is
> running.

### Why not sync blocks over Tor?

**Bandwidth — the ethical concern.** A synced Monero node pushes hundreds of GB to multiple TB per month through its P2P connections. The Tor network consists of ~7,000 volunteer-run relays provisioned for web browsing and messaging — low-bandwidth, bursty traffic. Monero P2P is the opposite: sustained, high-throughput, always-on. Pushing full node sync through Tor degrades the network for everyone else, analogous to torrenting over Tor.

**Monero's own design acknowledges this.** From official docs:
> *Monerod does not support synchronizing the blockchain over onion or I2P hidden services.*
> *anonymous-inbound is not for blockchain sync!*

**What `--tx-proxy` gives you instead.** Only wallet-originated transactions (~2 KB) route through Tor. Your ISP sees you running a Monero node on clearnet, but individual transaction origins are hidden behind Tor circuits. Combined with `--anonymous-inbound`, transactions enter and leave your node through Tor while bulk sync stays efficient on clearnet.

> **Note:** If you need full-P2P-over-Tor (e.g., ISP blocks Monero traffic entirely), you can add `--proxy 127.0.0.1:9050` manually in Gupax's Node → Arguments. This works but will consume significant Tor network bandwidth — please reduce rate limits with `--limit-rate-up` and `--limit-rate-down` if you do this.

### Step-by-Step: Configuring monerod to Use Tor

**1. Find your `.onion` address in the container logs**

```bash
docker logs gupax 2>&1 | grep -A5 "Monero .onion"
```

You'll see output like:

```
[+] Monero .onion: dqwj5fyc4xfjnlswv2b4xjayxo2enr5sjgwjlimlvgeejkudo6msmqqd.onion
    │ P2P inbound:  dqwj5fyc...onion:18084
    │ Wallet RPC:   not published (TOR_EXPOSE_RPC=false)
    │ RPC is restricted — read-only wallet operations, no admin access.

[+] Recommended monerod arguments (Gupax → Node → Arguments):
    --restricted-rpc
    --tx-proxy=tor,127.0.0.1:9050
    --anonymous-inbound=dqwj5fyc...onion:18084,127.0.0.1:18086,40
```

> With `TOR_EXPOSE_RPC=true`, the banner prints `Wallet RPC: <onion>:18081` and the `monero-wallet-cli` connection example instead of `not published`.

**2. Open the Gupax web UI** at `http://your-server:6080`

**3. Go to the Node tab** and switch from **Simple** to **Advanced** mode to reveal the **"Start options:"** text box

> **Note:** If you don't see the **Node** tab, open **Settings** → **Tabs**, check **Node**, and click **Save**.

**4. ⚠️ Fix the `--data-dir` path first.** Gupax's default is the relative path `.bitmonero`, which does not resolve correctly in this Docker setup. In the Start options box, locate `--data-dir` and change it to the absolute path:

```
--data-dir /home/miner/.bitmonero
```

> **Why this matters:** Every time you click "Reset to Advanced options" or switch between Simple/Advanced modes, Gupax resets `--data-dir` back to `.bitmonero`. If left as the relative path, monerod will fail to find the blockchain and exit immediately. You must manually correct this each time the options are reset.

**5. Paste the three Tor arguments** from the log output (after the `--data-dir` fix):

```
--restricted-rpc --tx-proxy=tor,127.0.0.1:9050 --anonymous-inbound=dqwj5fyc...onion:18084,127.0.0.1:18086,40
```

The complete Start options line should look like this. **Do not add `--enable-dns-blocklist` when Tor is enabled** — it makes monerod fetch TXT records from `blocklist.moneropulse.*` through the system resolver (`libunbound` reading `/etc/resolv.conf`), not through the Tor SOCKS proxy, which leaks exactly the kind of metadata this setup exists to hide (see [#14](https://github.com/libre-7/gupax-docker/issues/14)):

```
--data-dir /home/miner/.bitmonero --zmq-pub tcp://127.0.0.1:18083 --rpc-bind-ip 127.0.0.1 --rpc-bind-port 18081 --out-peers 8 --in-peers 16 --log-level 0 --sync-pruned-blocks --prune-blockchain --restricted-rpc --tx-proxy=tor,127.0.0.1:9050 --anonymous-inbound=dqwj5fyc...onion:18084,127.0.0.1:18086,40
```

> **The DNS blocklist is also a toggle.** Gupax exposes the same flag as a
> **DNS blocklist** switch on the Node tab. Leave it **off** while Tor is
> enabled — the container cannot switch it off for you, and its TXT lookups go
> over clearnet DNS (see [#14](https://github.com/libre-7/gupax-docker/issues/14)).
>
> **Turning it off does not make monerod's DNS private.** `--tx-proxy` only
> proxies transactions; monerod still resolves its DNS **seed nodes** over
> clearnet. Only a full `--proxy 127.0.0.1:9050` makes monerod disable both the
> seed lookups and the blocklist (`--proxy-allow-dns-leaks` overrides that), and
> that routes all P2P through Tor, which this project argues against for
> bandwidth reasons. Treat "DNS is private" and "transactions are private" as
> separate properties.

**6. Click Save** (Gupax does not auto-save — if you skip this, the arguments are lost on restart)

**7. Click Start** to launch monerod with Tor

**8. ⚠️ Fix P2Pool's ZMQ port.** Gupax has a known bug where it copies the RPC port (`18081`) into P2Pool's `--zmq-port` argument. ZMQ is a different protocol on a different port (`18083`, set by `--zmq-pub tcp://127.0.0.1:18083` on monerod). If `--zmq-port 18081` is left as-is, P2Pool won't receive real-time block notifications from monerod.

Open the **P2Pool tab** → **Advanced** mode → **Arguments**, and change:
```
--zmq-port 18081
```
to:
```
--zmq-port 18083
```
Then click **Save**.

### Keeping the Same .onion Across Restarts

Mount the `gupax-tor` volume (enabled by default in `docker-compose.yml`) to persist the hidden service private key at `/home/miner/.tor/hs_monerod/hs_ed25519_secret_key`. As long as that file survives, your `.onion` address stays the same across container recreations.

### Connecting a Wallet via Tor

> **Prerequisite:** wallet RPC is **not** published on the hidden service by
> default (`TOR_EXPOSE_RPC=false`). The P2P inbound port `18084` is always
> published, but `18081` is not — because monerod's RPC is unauthenticated
> unless you paste `--restricted-rpc`, and the container cannot enforce it.
> To opt in, set `TOR_EXPOSE_RPC=true`, restart the container, and make sure
> monerod runs with `--restricted-rpc`. When `MONERO_RPC_RESTRICTED=false`,
> startup prints an explicit warning that admin RPC would be public.

Once monerod is running and `TOR_EXPOSE_RPC=true`, you can connect any Monero wallet through the same `.onion` address over the wallet RPC port (`18081`).

**With a Monero wallet:**
1. Go to wallet settings / nodes
2. Add a remote node: `<onion>:18081` (e.g. `dqwj5fyc...onion:18081`)
3. The wallet syncs and submits transactions entirely through Tor

**With `monero-wallet-cli`:**
```bash
monero-wallet-cli --daemon-address <onion>:18081 --proxy 127.0.0.1:9050
```

> **How it works:** The hidden service maps `:18081` directly to monerod's JSON-RPC at `127.0.0.1:18081`. Wallet sync (`get_blocks.bin`) and transaction submission (`send_raw_transaction`) both flow through this port. Transaction broadcast from monerod to the network uses `--tx-proxy=tor,127.0.0.1:9050` — the `tor` is the network zone, and the no-scheme address makes monerod use a SOCKS4a CONNECT to Tor's SocksPort, which supports it.

---
## 🖥️ Unraid Setup

This section covers installing and running Gupax-docker on Unraid.

### Prerequisites

- A running Unraid server (v6.12+)
- The [Community Applications](https://forums.unraid.net/topic/38582-plug-in-community-applications/) plugin installed

### Installing via Community Applications (Recommended)

1. Open the **Apps** tab in your Unraid web UI
2. Search for **"gupax"** or **"monero mining"**
3. Click **Install**
4. Set **SCREEN_RESOLUTION** if needed (default: `1920x1080x24`)
5. Click **Apply** and wait for the container to start

### Manual Install (if not yet in Community Applications)

If Gupax-docker is not yet in the Community Applications store, you can install it manually by dropping the template XML onto your Unraid USB flash drive.

1. Download the template and place it on the flash drive:
   ```bash
   # From Unraid terminal, or mount the flash drive on another machine and copy it:
   wget -O /boot/config/plugins/dockerMan/templates-user/my-gupax-docker.xml \
     https://raw.githubusercontent.com/libre-7/gupax-docker/main/templates/gupax-docker.xml
   ```
2. Go to the **Docker** tab in your Unraid web UI
3. Click **Add Container**
4. Select **"my-gupax-docker"** from the **Template** dropdown
5. Review the settings — adjust **SCREEN_RESOLUTION** if needed (default: `1920x1080x24`)
6. Click **Apply**

### Accessing the GUI

Once the container is running:

1. Open your browser and go to:
   ```
   http://your-unraid-ip:6080
   ```
2. Click **Connect** on the noVNC page — no password required
3. The Gupax GUI will appear

### Setting Your Wallet Address

Inside the Gupax GUI:

1. Go to the **P2Pool** tab
2. Enter your Monero wallet address in the **Monero Address** field (shows `[00/95]` until a full 95-character address is entered)
3. Save the settings

> **Note:** The wallet address is a **P2Pool** field — it tells P2Pool where to send your mining payouts. The **Node** tab (hidden by default in Gupax v2.0.0+; enable via **Settings** → **Tabs** → **Node**) configures the Monero daemon and has no wallet field. The address is set inside the Gupax GUI itself — it is **not** a Docker environment variable or template field.

### Ports on Unraid

See the [Ports table](#ports) in Configuration for a complete list. The Unraid template maps `6080`, `3333`, `37889`, and `18080` by default. Port `18081` (RPC) is **not published by default** — monerod binds loopback, so it would be inert unless you rebind RPC. Port `5900` (VNC) is **not published by default** — leave the field empty unless you have set `VNC_AUTH_TOKEN`. Without a token, x11vnc binds to loopback only, so publishing the port would not expose an unauthenticated desktop anyway.

### Using Your Own Blockchain on Unraid

If you have an existing Monero blockchain on your Unraid server:

1. In the template, map your blockchain directory to `/home/miner/.bitmonero` as a volume
2. Start the container once to ensure the path is created
3. In the Gupax GUI, go to the **Node tab** and set the database path to:
   ```
   /home/miner/.bitmonero
   ```

---

## 🔧 Configuration

### Environment Variables

| Variable | Required | Default | Description |
|---|---|---|---|
| `TOR_ENABLED` | No | `false` | Start the Tor daemon (SOCKS5 + hidden service). Nothing is routed until monerod uses `--tx-proxy=tor,127.0.0.1:9050` |
| `TOR_EXPOSE_RPC` | No | `false` | Publish wallet RPC (`18081`) on the `.onion`. Off by default; enable only with `--restricted-rpc` |
| `VNC_AUTH_TOKEN` | No | *(none)* | Password for VNC/noVNC. **Only the first 8 characters are effective** (VNC protocol limit); leave empty to bind x11vnc to loopback |
| `PUID` | No | `999` | UID to run Gupax as. `docker-compose.yml` defaults it to `999`; when unset entirely, it is auto-detected from the `gupax-data` volume owner (fresh root-owned volume → `999`) |
| `PGID` | No | `999` | GID to run Gupax as — same resolution as `PUID` |
| `MONERO_RPC_RESTRICTED` | No | `true` | Adds `--restricted-rpc` to the **recommended** monerod arguments printed at startup — you still paste them into Gupax → Node → Arguments and Save |
| `MONERO_DATA_PATH` | No | `gupax-monero` | Path (volume name or host path) for Monero blockchain data |
| `SCREEN_RESOLUTION` | No | `1920x1080x24` | Resolution for the virtual X display (WxHxD format) |
| `GUPAX_DEBUG` | No | `false` | Print extra startup diagnostics (X keyboard repeat setting and input devices) to the container log — troubleshooting only |

> **Note:** `GUPAX_VERSION` is managed automatically by the CI workflow — no manual configuration needed. The image is built with the newest **semver-tagged** (`v*.*.*`, non-prerelease) upstream Gupax release that ships a Linux x64 tarball. If upstream publishes a newer release under a non-semver tag, the build keeps the semver release but CI emits a `Upstream release skipped` warning naming the skipped tag. The resolved tag and asset, and whether its SHA256 is pinned in `gupax-checksums.txt`, are printed in the workflow log.

> **Note:** A daily scheduled workflow (`Track upstream Gupax release`) checks whether upstream has a newer release and opens a pull request that adds its pinned SHA256 to `gupax-checksums.txt`; merging that PR is what makes the next build from `main` verify and use the new release.

### Ports

| Port | Service | Category | Map | Description |
|---|---|---|---|---|
| `6080` | noVNC | Access | ✅ **Yes** | Web UI — open in your browser |
| `5900` | VNC | Access | ⚠️ **Optional** | Direct VNC — **empty by default** (not published). Only set it if `VNC_AUTH_TOKEN` is set; without a token x11vnc listens on loopback only |
| `3333` | P2Pool | Mining | ✅ **Yes** | Stratum — external miners connect here |
| `37889` | P2Pool | Mining | ✅ **Yes** | P2P — p2pool peer connections |
| `18080` | monerod | Node | ✅ **Yes** | P2P network — connects to other Monero nodes |
| `18081` | monerod | Node | ⚠️ **Optional** | RPC — not published by default. Gupax and P2Pool reach it over loopback inside the container; monerod binds `127.0.0.1`, so mapping the port does nothing unless you also pass `--rpc-bind-ip 0.0.0.0 --confirm-external-bind --restricted-rpc` |
| `18083` | monerod | Node | — | ZMQ pub — block notifications for P2Pool (loopback only, `--zmq-pub` flag) |
| `18084` | Tor HS | Tor | — | Hidden service virtual port (Tor routes this internally) |
| `18086` | monerod | Tor | — | `--anonymous-inbound` bind target (Tor routes this internally) |


### Volumes

| Volume | Path | Description |
|---|---|---|
| `gupax-data` | `/home/miner/.local/share/gupax` | Gupax configuration, wallet and settings, plus the downloaded binaries (P2Pool, XMRig, monerod) it fetches at runtime |
| `gupax-monero` (or host path) | `/home/miner/.bitmonero` | Monero blockchain data |
| `gupax-tor` | `/home/miner/.tor` | Persistent `.onion` address and Tor data |

### Using an Existing Blockchain

If you have an existing Monero blockchain directory, you can mount it directly.

First start the container to create the volume:

```bash
docker compose up -d
```

Then in the Gupax GUI, go to the **Node tab** and set the database path to:
```
/home/miner/.bitmonero
```

Alternatively, pre-populate the volume before starting:

```bash
# Copy your blockchain to the volume
docker run --rm -v gupax-monero:/data -v /path/to/your/blockchain:/source alpine cp -r /source /data/

# Or use a host directory directly in docker-compose.yml:
# volumes:
#   - /path/to/your/blockchain:/home/miner/.bitmonero
```

#### Ownership Requirements for Existing Blockchain Files

If you mount an existing blockchain from a host directory (not a fresh Docker volume), the container must have **read and write** permission to those files. The container runs Gupax as a non-root user — the `PUID`/`PGID` you set, or (by default) the image's `miner` user at UID 999, auto-detected from the `gupax-data` volume owner at startup.

> **Note:** with a *fresh* Docker named volume the mount point is `root:root 0755`, so `start.sh` falls back to UID 999 rather than running Gupax as root. If you mount host paths, set `PUID`/`PGID` explicitly to the host user that owns them.

If the container UID does not match the blockchain file owner, monerod will fail immediately:

```
Node | Stopped ... Uptime was: [1s], Exit status: [Failed]
```

**To check and fix ownership:**

```bash
# 1. Find the container's expected UID/GID
#    Check PUID/PGID env vars in docker-compose.yml or Unraid template.
#    Default on Unraid: 99:100 (nobody:users)

# 2. Check current ownership of your blockchain files
ls -ln /path/to/your/blockchain/lmdb/data.mdb

# 3. Change ownership to match the container (example for Unraid: 99:100)
chown -R 99:100 /path/to/your/blockchain
```

> **⚠️ Unraid FUSE caveat:** If your blockchain is on a **user share** path like `/mnt/user/appdata/...`, `chown` will appear to succeed but have **no effect** — Unraid's FUSE overlay filesystem (shfs) silently ignores ownership changes. Use the **direct disk or cache path** instead:
>
> ```bash
> # Correct — bypasses FUSE:
> chown -R 99:100 /mnt/cache/appdata/gupax/monero
> # or
> chown -R 99:100 /mnt/disk1/appdata/gupax/monero
> ```
>
> Verify from inside the container after changing ownership:
> ```bash
> docker exec gupax stat /home/miner/.bitmonero/lmdb/data.mdb | grep Uid
> # Should show: Uid: (99/gupax) — not 999/miner (UID 99 is nobody on Unraid host, gupax in-container)
> ```

> **Tip:** If you're unsure which UID the container uses, check the startup logs:
> ```
> [*] Running Gupax as UID:99 GID:100
> ```
> Then run `chown -R <UID>:<GID> /path/to/your/blockchain` to match.

---

## 🔐 Security Notes

- The noVNC interface has **no password by default** — set `VNC_AUTH_TOKEN` to enable authentication. Without a token, x11vnc binds to loopback only, so port 5900 cannot be used to reach the desktop even if published; noVNC on 6080 still works.
- Only expose port 6080 to trusted networks
- For production use, consider adding authentication at the network level
- **XMRig runs unprivileged.** The image no longer grants passwordless root execution of the runtime-downloaded XMRig binary. That binary lives on a writable volume, so root execution would let anything able to write the volume run code as container root. The trade-off is that XMRig's MSR optimisation is unavailable; hugepages and normal mining still work. See `SECURITY.md`.
- **The miner binaries Gupax downloads at runtime are not verified by this image.** TLS protects them in transit, but no hash or signature is checked before they execute. They run as the unprivileged runtime user, so this is an integrity risk rather than a privilege boundary. See [SECURITY.md → Runtime-downloaded miner binaries](SECURITY.md#runtime-downloaded-miner-binaries-not-verified-by-this-image) for the trust model and a verification recipe.
- **Verify the image before running it.** Every build records a SLSA build-provenance attestation (`gh attestation verify oci://ghcr.io/libre-7/gupax-docker:<tag> --repo libre-7/gupax-docker`) and ships a BuildKit SPDX SBOM. See [SECURITY.md → Verifying the image](SECURITY.md#verifying-the-image) for the commands and digest pinning.

### Unraid FUSE Filesystems (Important)

Unraid uses FUSE (fuse.shfs) for its `appdata` shares, which silently ignores
`chown`. The container detects this at startup and first tries **group-based**
permissions (`chgrp gupax`, `chmod g+rwX,o-rwx`). Only if the mount ignores
group ownership too does it fall back to **world-writable** permissions
(`chmod a+rwX`) on the Gupax data volume — the only remaining way to let the
runtime UID write there.

**What this means:** Any process on your Unraid host — or any other
container — can read and write files in `/mnt/user/appdata/gupax/`.
This includes:

- **Mining binaries** (P2Pool, XMRig, monerod) — can be replaced with a
  trojaned version by a compromised container. They now run as the runtime
  UID, never as root, so this is data/wallet tampering rather than container
  root escalation.
- **Gupax config** (wallet, node settings) — could be read or modified
- **Tor hidden service keys** — the keys are owned by `debian-tor` in the
  container when the volume allows it, but on a FUSE share the same
  world-writable concerns apply to the parent directory

**Mitigations:**
- Keep your Unraid host secure — don't run untrusted containers
- Consider mounting `appdata` from a non-FUSE location (e.g., an SSD cache
  pool with `btrfs` or `xfs`) if security is a concern
- This is a fundamental Unraid limitation, not specific to Gupax-docker —
  any Docker container on Unraid with persistent volumes faces the same
  trade-off

---

## 🐛 Troubleshooting

### Gupax appears blank or black in the browser

First, check whether the container is actually unhealthy. The health check
probes noVNC, the VNC port, the `x11vnc` process, the Gupax process and (when
enabled) the Tor SOCKS proxy, so it distinguishes "web server up, GUI dead"
from a full outage:

```bash
docker inspect gupax --format '{{.State.Health.Status}}'          # healthy / unhealthy
docker inspect gupax --format '{{json .State.Health.Log}}' | jq  # which probe failed
```

Note that the health check's `FAIL: …` lines are written to the **health log**,
so they appear in `docker inspect`, not in `docker logs`. `docker logs` shows
`start.sh` output instead — resolution warnings, which stage failed, the
detected upstream version.

A black screen with a `healthy` container is usually just startup latency —
Gupax takes 10–20s to draw its first window after the VNC stack is up. Wait,
then reload the page. If it persists:

```bash
docker compose restart
```

If a restart doesn't help, the X stack is usually the culprit. Common causes:

- **Wrong resolution.** `SCREEN_RESOLUTION` must be `WxHxD` with positive
  components (e.g. `1920x1080x24`). Invalid values fall back to the default
  and print a warning at startup — check for `[!] Invalid SCREEN_RESOLUTION`.
- **A stale X lock file.** The container clears `/tmp/.X1-lock` on startup, but
  if the filesystem persists `/tmp` across restarts the display can come up
  stale. Confirm Xvfb actually started with `[+] Xvfb started on :1`.
- **The keyboard doesn't work but the mouse does.** X autorepeat and XI2 focus
  routing need a window manager, which is why `openbox` is started. Confirm
  `[+] openbox started` in the logs — without it, input focus is unreliable.
- **Resolution too large for the host.** A `3840x2160x24` framebuffer over VNC
  is heavy and can stall the browser's canvas. Drop to `1920x1080x24` and
  retry.

### Warnings in the log that are safe to ignore

Not every line in `docker logs` is a fault. These are expected:

| Line | Why |
|---|---|
| `JSONRPCRequest uv_poll_start returned error EBADF` / `P2Pool get_info RPC … Error (empty response)` | P2Pool starts before monerod has opened its RPC port; they stop within seconds of monerod answering. **If they persist, monerod is not running** — check the Node tab |
| `RandomX_Hasher couldn't allocate RandomX … using large pages` | No hugepages in the container. Slower hashing, not an error |
| `Util uPnPDiscover: no UPnP IGD devices found` | Docker has no UPnP gateway; ports are published by Docker instead |
| `P2PServer peer <ip> banned for N seconds` | P2Pool banning a misbehaving peer |
| `webSocketsHandshake: unknown connection error` | The noVNC client reconnecting; one every ~30 s is normal |
| `Failed to create /home/miner/.cache for shader cache` / `error: XDG_RUNTIME_DIR is not set` | This build creates both directories; images older than it recompile shaders on each start |

P2Pool logs **UTC** while websockify logs local time, so a six-hour offset between
their timestamps is not a clock fault.

### Connection refused on port 6080

Make sure the container is running:

```bash
docker compose logs
docker compose ps
```

If the container exited during startup, the log names the stage that failed —
this script exits non-zero rather than hanging if `Xvfb`, `x11vnc` or
`websockify` cannot start.

### Container keeps restarting

Check the logs:

```bash
docker compose logs
```

A repeated crash-and-restart loop is usually Gupax itself exiting. The exit
code is propagated, so a crash ends the log with `[*] Gupax exited (code: N)`
followed by the teardown lines and `[+] Shutdown complete` — `N` is Gupax's own
return code (for example `137` for an OOM kill). A stop you asked for is not a
crash: `docker stop` / `docker compose down` prints `[*] Received SIGTERM —
stopping`, tears down once, and exits `0`. If Gupax exits immediately after
start, the usual cause is a volume ownership problem — see
[Ownership Requirements](#ownership-requirements-for-existing-blockchain-files).

### P2Pool spamming `empty response` / `EBADF` errors

**Symptoms:** Log fills with:
```
JSONRPCRequest uv_poll_start returned error EBADF
P2Pool get_info RPC request to host 127.0.0.1:RPC 18081:ZMQ 18083 failed: Error (empty response)
```

**Root cause:** Gupax v2.0.0+ hides the **Node** tab by default. If the Node was never enabled, **monerod is not running** — but P2Pool (and possibly XMRig/xmrig-proxy) still tries to connect to `127.0.0.1:18081`, producing endless RPC failures.

**Fix:**

1. In the Gupax GUI → **Settings** → **Tabs** → check **Node** → **Save**
2. Go to the **Node** tab → ensure **Node Type** is `Local` and **Port** is `18081`
3. In **Arguments**, add:
   ```bash
   --zmq-pub tcp://127.0.0.1:18083
   ```
   (If you use Tor, also append the Tor args from the container startup banner.)
4. Click **Save**, then **Start**
5. Wait for the Node status to go green (30–120s), then verify P2Pool stops erroring

**Note for auto-start users:** If you previously had Node set to auto-start but the tab was hidden after a config reset or Gupax upgrade, the auto-start setting may also be reset. You must re-enable both the tab visibility AND the auto-start toggle on the Node tab.

---

## 🔗 Official Resources

- [Gupax](https://github.com/gupax-io/gupax) — The GUI unifying P2Pool & XMRig
- [P2Pool](https://github.com/SChernykh/p2pool) — Decentralized Monero mining pool
- [XMRig](https://github.com/xmrig/xmrig) — High-performance Monero miner
- [Monero](https://www.getmonero.org/) — Private, decentralized cryptocurrency
- [noVNC](https://github.com/novnc/noVNC) — HTML5 VNC client

---

## ⚠️ Disclaimer

**Mining cryptocurrency consumes significant electricity and may not be profitable depending on your hardware, electricity costs, and market conditions.** This project is provided as-is for educational and convenience purposes. Always do your own research before investing in mining hardware or cryptocurrency. The maintainers of this repository are not responsible for any financial losses.

---

## 📄 License

This project is licensed under the [GNU General Public License v3.0](LICENSE).

Gupax, P2Pool, and XMRig are each licensed under their respective licenses — see the official repositories linked above.