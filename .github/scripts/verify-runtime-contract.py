#!/usr/bin/env python3
"""Cross-surface runtime contract checks for gupax-docker.

The project ships the same runtime contract in four places: Dockerfile,
docker-compose.yml, templates/gupax-docker.xml, and the CI smoke test. Each
file reads as correct on its own, so drift is only visible when they are
compared. This script is the comparison (#GUP-02/03/07/09/10/17/19/21).

Run locally:  python3 .github/scripts/verify-runtime-contract.py
Exit:         0 = all checks pass, 1 = at least one failure
"""

from __future__ import annotations

import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

failures: list[str] = []
passes: list[str] = []


def check(name: str, ok: bool, detail: str = "") -> None:
    if ok:
        passes.append(name)
        print(f"PASS: {name}")
    else:
        failures.append(f"{name}: {detail}" if detail else name)
        print(f"FAIL: {name}" + (f" — {detail}" if detail else ""))


def text(path: str) -> str:
    return (ROOT / path).read_text(encoding="utf-8")


compose = text("docker-compose.yml")
template = text("templates/gupax-docker.xml")
dockerfile = text("Dockerfile")
start = text("start.sh")
healthcheck = text("healthcheck.sh")
readme = text("README.md")
templates_readme = text("templates/README.md")
tor_check = text("tor-bootstrap-check.sh")
pr_tests = text(".github/workflows/pr-tests.yml")

# --------------------------------------------------------------------------
# GUP-02 — every user-facing variable is interpolated from .env
# --------------------------------------------------------------------------
for var, default in [
    ("TOR_ENABLED", "false"),
    ("TOR_EXPOSE_RPC", "false"),
    ("PUID", "999"),
    ("PGID", "999"),
    ("VNC_AUTH_TOKEN", ""),
    ("MONERO_RPC_RESTRICTED", "true"),
    ("SCREEN_RESOLUTION", "1920x1080x24"),
]:
    needle = f'${{{var}:-{default}}}'
    check(
        f"compose interpolates {var}",
        needle in compose,
        f"expected {needle} in the environment mapping",
    )

# A hard-coded list item would re-introduce the inert-.env bug.
check(
    "compose has no hard-coded TOR_ENABLED/PUID list entries",
    not re.search(r"^\s*-\s*(TOR_ENABLED|PUID|PGID|VNC_AUTH_TOKEN)=", compose, re.M),
    "literal environment list entries win over .env",
)

# --------------------------------------------------------------------------
# GUP-03 — no unauthenticated VNC published by default
# --------------------------------------------------------------------------
vnc = re.search(
    r'<Config Name="VNC" Target="5900" Type="Port" Default="([^"]*)"', template
)
check("template VNC port defaults to unpublished", bool(vnc) and vnc.group(1) == "",
      "Default must be empty so Unraid does not publish 5900")

check(
    "x11vnc binds loopback when no token is set",
    re.search(r"-nopw[^\n]*-localhost", start) is not None,
    "the no-auth branch must use -nopw -localhost",
)

# --------------------------------------------------------------------------
# Review L2 — port 18081 is not published by default
# --------------------------------------------------------------------------
rpc = re.search(
    r'<Config Name="Monero RPC" Target="18081" Type="Port" Default="([^"]*)"', template
)
check(
    "template RPC port defaults to unpublished",
    bool(rpc) and rpc.group(1) == "",
    "Default must be empty so Unraid does not publish 18081 by default",
)
check(
    "compose does not publish 18081 by default",
    not re.search(r'^\s*-\s*"18081:18081"', compose, re.M),
    "monerod binds 127.0.0.1; publishing 18081 by default is inert",
)

# --------------------------------------------------------------------------
# GUP-07 / GUP-17 — init + stop timeout in both runtime surfaces
# --------------------------------------------------------------------------
check("compose sets init: true", re.search(r"^\s*init:\s*true\s*$", compose, re.M) is not None)
check("template passes --init", "--init" in template)
check("compose stop_grace_period is 30s", "stop_grace_period: 30s" in compose)
check("template passes --stop-timeout=30", "--stop-timeout=30" in template)

# --------------------------------------------------------------------------
# GUP-09 — capability profile identical in compose, template and CI
# --------------------------------------------------------------------------
compose_caps = set(
    re.findall(r"^\s*-\s*(SETUID|SETGID|DAC_OVERRIDE|FOWNER|CHOWN)\s*$", compose, re.M)
)
template_caps = set(re.findall(r"--cap-add=([A-Z_]+)", template))
ci_caps = set(re.findall(r"--cap-add=([A-Z_]+)", pr_tests))

check("compose cap set is the documented five", compose_caps == {
    "SETUID", "SETGID", "DAC_OVERRIDE", "FOWNER", "CHOWN"}, str(sorted(compose_caps)))
check("template cap set matches compose", template_caps == compose_caps,
      f"template={sorted(template_caps)} compose={sorted(compose_caps)}")
check("CI smoke test cap set matches compose", ci_caps == compose_caps,
      f"ci={sorted(ci_caps)} compose={sorted(compose_caps)}")
check("compose drops ALL capabilities", bool(re.search(r"cap_drop:\s*\n\s*-\s*ALL", compose)))
check("CI smoke test drops ALL capabilities", "--cap-drop=ALL" in pr_tests)

# --------------------------------------------------------------------------
# Review M2 — restart policy and resource limits must live in Extra Parameters
# --------------------------------------------------------------------------
# Unraid's dockerMan reads neither a Deploy/Resources block nor a
# RestartPolicy tag (verified against unraid/webgui Helpers.php: it builds
# --memory= only from a top-level <Memory>, added in 7.4, and its docker
# create command carries no --restart). Those tags silently did nothing.
check(
    "template sets the restart policy in Extra Parameters",
    "--restart=unless-stopped" in template,
    "dockerMan ignores a RestartPolicy tag and adds no --restart of its own",
)
check(
    "template sets the memory limit in Extra Parameters",
    "--memory=6g" in template,
    "dockerMan ignores a Deploy/Resources block",
)
check(
    "template sets the CPU limit in Extra Parameters",
    "--cpus=2" in template,
    "dockerMan ignores a Deploy/Resources block",
)
check(
    "template carries no ignored Deploy/RestartPolicy elements",
    "<Deploy>" not in template and "<RestartPolicy>" not in template,
    "those template elements are silently ignored by Unraid dockerMan",
)
check(
    "compose and template agree on the memory limit",
    "memory: 6G" in compose and "--memory=6g" in template,
)
check(
    "compose and template agree on the CPU limit",
    "cpus: '2.0'" in compose and "--cpus=2" in template,
)

# --------------------------------------------------------------------------
# GUP-10 — one builder only; a second push workflow reintroduces digest drift
# --------------------------------------------------------------------------
builders = sorted(
    p.name for p in (ROOT / ".github/workflows").glob("*.yml")
    if "docker/build-push-action" in p.read_text(encoding="utf-8")
    and re.search(r"^\s*push:\s*true\s*$", p.read_text(encoding="utf-8"), re.M)
)
check("exactly one workflow publishes images", len(builders) == 1, f"found {builders}")

# --------------------------------------------------------------------------
# GUP-19 — OCI provenance labels
# --------------------------------------------------------------------------
check("Dockerfile licence is SPDX GPL-3.0-or-later",
      'org.opencontainers.image.licenses="GPL-3.0-or-later"' in dockerfile)
check("Dockerfile has revision label", "org.opencontainers.image.revision=" in dockerfile)
check("Dockerfile has created label", "org.opencontainers.image.created=" in dockerfile)

# --------------------------------------------------------------------------
# GUP-21 — internal probe timeout below Docker's probe timeout
# --------------------------------------------------------------------------
internal = re.search(r"urlopen\([^\n]*timeout=(\d+)", healthcheck)
docker_timeout = re.search(r"--timeout=(\d+)s", dockerfile)
check("healthcheck internal timeout is parseable", internal is not None)
check("Docker HEALTHCHECK timeout is parseable", docker_timeout is not None)
if internal and docker_timeout:
    check("healthcheck internal timeout < Docker probe timeout",
          int(internal.group(1)) < int(docker_timeout.group(1)),
          f"internal={internal.group(1)}s docker={docker_timeout.group(1)}s")

# --------------------------------------------------------------------------
# Template variable coverage — every env var start.sh reads must be settable
# --------------------------------------------------------------------------
for var in ["TOR_ENABLED", "TOR_EXPOSE_RPC", "VNC_AUTH_TOKEN", "PUID", "PGID",
            "MONERO_RPC_RESTRICTED", "SCREEN_RESOLUTION", "GUPAX_DEBUG"]:
    check(f"template exposes {var}", f'Target="{var}"' in template)

# --------------------------------------------------------------------------
# Port table parity (review L14) — the master table is documented as canonical
# in two files, so drift is only visible when they are compared
# --------------------------------------------------------------------------
def port_rows(doc: str) -> list[str]:
    return [ln.strip() for ln in doc.splitlines()
            if re.match(r"^\|\s*`\d+`", ln.strip())]


check(
    "README and templates/README port tables are identical",
    port_rows(readme) == port_rows(templates_readme),
    "the two copies of the master port table have drifted",
)

# --------------------------------------------------------------------------
# Tor version single-source (review M3) — a literal in CI drifts from the pin
# --------------------------------------------------------------------------
tor_pin = re.search(r"^ARG TOR_VERSION=([0-9][0-9.]*)", dockerfile, re.M)
check("Dockerfile TOR_VERSION is parseable", tor_pin is not None)
check(
    "pr-tests derives the Tor version from the Dockerfile",
    "ARG TOR_VERSION" in pr_tests,
    "the CI assertion must parse the pin, not hardcode it",
)
check(
    "Dockerfile derives the Tor apt suite from /etc/os-release",
    "VERSION_CODENAME" in dockerfile and "resolute main" not in dockerfile,
    "the Tor apt source line must read the base image codename, not hardcode it",
)
check(
    "track-tor workflow and fixtures exist",
    (ROOT / ".github/workflows/track-tor.yml").is_file()
    and (ROOT / ".github/scripts/update-tor-pin.sh").is_file()
    and (ROOT / ".github/scripts/test-tor-pin.sh").is_file(),
    "the Tor pin tracker is missing",
)

# --------------------------------------------------------------------------
# Probe timeout budget (review L18) — every internal timeout must stay below
# Docker's HEALTHCHECK timeout, not just the noVNC probe
# --------------------------------------------------------------------------
if docker_timeout:
    probe_timeouts = {
        "healthcheck.sh": [int(t) for t in re.findall(r"timeout=(\d+)", healthcheck)],
        "tor-bootstrap-check.sh": [int(t) for t in re.findall(r"timeout=(\d+)", tor_check)],
    }
    for name, values in probe_timeouts.items():
        check(f"{name} declares an internal timeout", bool(values))
        if values:
            check(
                f"{name} timeouts are below Docker's probe timeout",
                all(v < int(docker_timeout.group(1)) for v in values),
                f"found {values}s vs Docker {docker_timeout.group(1)}s",
            )

# --------------------------------------------------------------------------
print()
print(f"RESULT: {len(passes)} passed, {len(failures)} failed")
if failures:
    for failure in failures:
        print(f"  - {failure}")
    sys.exit(1)
sys.exit(0)
