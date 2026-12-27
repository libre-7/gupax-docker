#!/usr/bin/env python3
"""Fixtures for fit_description() in sync-docker-hub-description.py (review M1).

Docker Hub rejects a PATCH whose full_description is over 25,000 bytes
(HTTP 400: "Exceeded max number of bytes 25000 - actual N"). These fixtures
pin the truncation so a growing README cannot silently break the sync again.
"""

import importlib.util
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
SPEC = importlib.util.spec_from_file_location(
    "sync_dh", ROOT / ".github/scripts/sync-docker-hub-description.py"
)
mod = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(mod)

fail = 0


def check(ok, name):
    global fail
    print(("PASS: " if ok else "FAIL: ") + name)
    if not ok:
        fail += 1


# A short description is passed through untouched.
short = "# Title\n\nHello.\n"
check(mod.fit_description(short) == short, "short description is unchanged")

# The repository README is currently over the limit; the fitted copy must fit,
# end with the GitHub pointer, and be cut at a section boundary.
readme = (ROOT / "README.md").read_text(encoding="utf-8")
fitted = mod.fit_description(readme)
fitted_bytes = len(fitted.encode("utf-8"))
check(fitted != readme, "the repository README is truncated to fit")
check(
    fitted_bytes <= mod.MAX_DESCRIPTION_BYTES,
    f"fitted description is {fitted_bytes} bytes (<= {mod.MAX_DESCRIPTION_BYTES})",
)
check(fitted.endswith(mod.TRUNCATED_SUFFIX), "fitted description ends with the GitHub pointer")
check("\n## " in fitted, "truncation keeps whole sections")

# A multi-byte character at the cut point must not raise.
big = "# T\n\n" + ("é" * 20000)
f2 = mod.fit_description(big)
check(
    len(f2.encode("utf-8")) <= mod.MAX_DESCRIPTION_BYTES,
    "multibyte input never exceeds the limit",
)
check(f2.endswith(mod.TRUNCATED_SUFFIX), "multibyte input carries the pointer")

print(f"\nRESULT: {fail} failed")
raise SystemExit(1 if fail else 0)
