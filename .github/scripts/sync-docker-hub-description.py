#!/usr/bin/env python3
"""
Sync the repository README to Docker Hub's `full_description` (#73 / M5).

Why this exists
---------------
Docker Hub's repository page and the GitHub README are two separate
artifacts. Nothing propagates between them: the README casing fix from
#68 / L1 landed in the repository but the published page kept serving
pre-fix text for over a month, and #68 / L5 (Docker Hub description
drift) was listed in the review and never actioned. A one-time manual
PATCH would fix today's drift and guarantee the next one, so the sync
runs in CI on every push to main instead.

Docker Hub API notes (see the project skill's docker-hub-api reference):
  * The v2 API requires a JWT, not the PAT itself. Log in at
    /v2/users/login/ to exchange the token for a short-lived JWT.
  * `full_description` stores raw Markdown. Docker Hub renders tables,
    code blocks and headings, so the README is sent verbatim — no
    stripping.
  * The repository model has NO `license` key for community accounts, so
    PATCHing one is silently ignored. The license is conveyed by the
    README's badge and License section; the authoritative copy is the
    Dockerfile's OCI label. Do not add it here.

Usage:
    DOCKERHUB_USERNAME=… DOCKERHUB_TOKEN=… python3 sync-docker-hub-description.py

Exit codes:
    0  synced, or already identical (no-op)
    1  failure — the caller decides whether that is fatal
"""
import json
import os
import re
import sys
import urllib.error
import urllib.request

NAMESPACE = "libre7"
REPO = "gupax-docker"
GITHUB_REPO = "libre-7/gupax-docker"
DH_URL = f"https://hub.docker.com/v2/repositories/{NAMESPACE}/{REPO}/"
LOGIN_URL = "https://hub.docker.com/v2/users/login/"
GH_README_URL = f"https://api.github.com/repos/{GITHUB_REPO}/readme"

# Docker Hub rejects a PATCH whose full_description exceeds 25,000 bytes
# (HTTP 400: "Exceeded max number of bytes 25000 - actual N"). Once the README
# grew past that size the sync failed on every main push, while
# continue-on-error kept the step green and the published description frozen
# (review M1). fit_description() now cuts at a section boundary and links to
# GitHub for the rest.
MAX_DESCRIPTION_BYTES = 25000
FULL_README_URL = f"https://github.com/{GITHUB_REPO}#readme"
BLOB_BASE_URL = f"https://github.com/{GITHUB_REPO}/blob/main/"
TRUNCATED_SUFFIX = (
    "\n\n---\n\n"
    "*The README is longer than Docker Hub's 25,000-byte description limit. "
    f"Read the full README on GitHub: {FULL_README_URL}*"
)

_MD_LINK_RE = re.compile(r"\[([^\]]+)\]\(([^)\s]+)\)")
_FENCE_RE = re.compile(r"^\s*```")


def rewrite_relative_links(markdown: str) -> str:
    """Rewrite relative Markdown links to absolute GitHub URLs outside code blocks."""
    out: list[str] = []
    in_fence = False

    def _replace(match: re.Match[str]) -> str:
        label, target = match.group(1), match.group(2)
        if target.startswith(("http://", "https://", "#", "mailto:")):
            return match.group(0)
        return f"[{label}]({BLOB_BASE_URL}{target.lstrip('./')})"

    for line in markdown.splitlines(keepends=True):
        if _FENCE_RE.match(line):
            in_fence = not in_fence
            out.append(line)
        elif in_fence:
            out.append(line)
        else:
            out.append(_MD_LINK_RE.sub(_replace, line))
    return "".join(out)


def fit_description(markdown: str) -> str:
    """Return markdown with absolute links that fits Docker Hub's byte limit."""
    markdown = rewrite_relative_links(markdown)
    raw = markdown.encode("utf-8")
    if len(raw) <= MAX_DESCRIPTION_BYTES:
        return markdown

    budget = MAX_DESCRIPTION_BYTES - len(TRUNCATED_SUFFIX.encode("utf-8"))
    # decode with errors="ignore" so a cut through a multi-byte character
    # never raises
    head = raw[:budget].decode("utf-8", "ignore")
    cut = head.rfind("\n## ")
    if cut <= 0:
        cut = head.rfind("\n\n")
    if cut <= 0:
        cut = len(head)
    body = head[:cut].rstrip()
    while body.endswith("---"):
        body = body[:-3].rstrip()
    return body + TRUNCATED_SUFFIX


def die(msg, detail=None):
    print(f"ERROR: {msg}", file=sys.stderr)
    if detail:
        print(detail, file=sys.stderr)
    sys.exit(1)


def fetch_readme(github_token=None):
    """Return the README markdown, preferring the checked-out file."""
    # In CI the repo is already checked out; use it so the sync publishes
    # exactly what was just committed (no extra API call, no base64 dance).
    if os.path.isfile("README.md"):
        with open("README.md", encoding="utf-8") as fh:
            return fh.read()

    # Fallback for running outside a checkout.
    req = urllib.request.Request(
        GH_README_URL, headers={"Accept": "application/vnd.github.v3.raw"}
    )
    if github_token:
        req.add_header("Authorization", f"Bearer {github_token}")
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            raw = resp.read()
    except urllib.error.URLError as exc:
        die("could not fetch README", str(exc))
    # `application/vnd.github.v3.raw` returns plain text, not the base64 JSON
    # envelope. Decode it directly; the previous base64 attempt only "worked"
    # because it raised and fell through to this same path.
    return raw.decode("utf-8")


def login(username, token):
    body = json.dumps({"username": username, "password": token}).encode()
    req = urllib.request.Request(
        LOGIN_URL, data=body, headers={"Content-Type": "application/json"}, method="POST"
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read())["token"]
    except urllib.error.HTTPError as exc:
        die(
            f"Docker Hub login failed (HTTP {exc.code})",
            exc.read().decode("utf-8", "replace")[:300],
        )
    except urllib.error.URLError as exc:
        die("Docker Hub login request failed", str(exc))


def get_current(jwt):
    req = urllib.request.Request(DH_URL, headers={"Authorization": f"Bearer {jwt}"})
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return json.loads(resp.read())
    except urllib.error.URLError as exc:
        die("could not read current Docker Hub description", str(exc))


def patch_description(jwt, markdown):
    body = json.dumps({"full_description": markdown}).encode()
    req = urllib.request.Request(
        DH_URL,
        data=body,
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {jwt}"},
        method="PATCH",
    )
    try:
        with urllib.request.urlopen(req, timeout=30) as resp:
            return resp.status
    except urllib.error.HTTPError as exc:
        die(
            f"Docker Hub PATCH failed (HTTP {exc.code})",
            exc.read().decode("utf-8", "replace")[:300],
        )
    except urllib.error.URLError as exc:
        die("Docker Hub PATCH request failed", str(exc))


def verify_description(jwt, expected):
    """Read the description back and assert the write actually landed."""
    stored = get_current(jwt).get("full_description") or ""
    if stored.strip() != expected.strip():
        die(
            "read-back mismatch: Docker Hub did not store the description",
            f"stored {len(stored)} chars, expected {len(expected)}",
        )
    print(f"Verified: Docker Hub now serves {len(stored)} chars of README")


def main():
    username = os.environ.get("DOCKERHUB_USERNAME")
    token = os.environ.get("DOCKERHUB_TOKEN")
    if not username or not token:
        die("DOCKERHUB_USERNAME and DOCKERHUB_TOKEN must be set")

    raw_readme = fetch_readme(os.environ.get("GITHUB_TOKEN"))
    markdown = fit_description(raw_readme)
    if markdown != raw_readme:
        print(
            f"README is {len(raw_readme.encode('utf-8'))} bytes; Docker Hub caps "
            f"full_description at {MAX_DESCRIPTION_BYTES} bytes — publishing a "
            f"{len(markdown.encode('utf-8'))}-byte excerpt that links to GitHub"
        )
    jwt = login(username, token)
    current = get_current(jwt).get("full_description") or ""

    if current.strip() == markdown.strip():
        print("Docker Hub description already in sync — no change needed")
        return 0

    print(
        f"Description drift detected: Docker Hub has {len(current)} chars, "
        f"README has {len(markdown)} chars — syncing"
    )
    status = patch_description(jwt, markdown)
    print(f"Docker Hub description synced (HTTP {status}, {len(markdown)} chars)")

    # A 2xx means Docker Hub accepted the request, not that it stored the value —
    # this API silently ignores fields it does not model. Read it back and fail
    # if the description did not take (#review M5).
    verify_description(jwt, markdown)
    return 0


if __name__ == "__main__":
    sys.exit(main())
