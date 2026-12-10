#!/usr/bin/env python3
"""Add or refresh a "Downloads" table, with a live download counter per file, at the end of
GitHub release notes. The counters are shields.io badges that read GitHub's own download
counts, so the table is written once and stays current by itself.

Usage: release_downloads.py <owner/repo> [tag ...]   (no tags: every release)
Needs the gh CLI, authenticated with permission to edit releases.
"""
import json
import subprocess
import sys
import urllib.parse

START = "<!-- downloads:start -->"
END = "<!-- downloads:end -->"

PLATFORMS = [
    (".dmg", "macOS"),
    ("setup.exe", "Windows"),
    (".msi", "Windows"),
    (".AppImage", "Linux"),
    (".deb", "Linux (Debian/Ubuntu)"),
    (".rpm", "Linux (Fedora)"),
]


def gh(*args, data=None):
    out = subprocess.run(["gh", *args], input=data, capture_output=True, text=True, check=True)
    return out.stdout


def platform(name):
    for suffix, label in PLATFORMS:
        if name.endswith(suffix):
            return label
    return ""


def order(name):
    for i, (suffix, _) in enumerate(PLATFORMS):
        if name.endswith(suffix):
            return i
    return len(PLATFORMS)


def badge(repo, tag, asset=None):
    owner, name = repo.split("/")
    path = f"{owner}/{name}/{urllib.parse.quote(tag)}/" + (urllib.parse.quote(asset) if asset else "total")
    return f"https://img.shields.io/github/downloads/{path}?label=downloads&color=0a84ff"


def section(repo, release):
    tag = release["tag_name"]
    assets = sorted(release["assets"], key=lambda a: (order(a["name"]), a["name"]))
    if not assets:
        return None
    rows = [
        f"| {platform(a['name'])} | [{a['name']}]({a['browser_download_url']}) | "
        f"![downloads]({badge(repo, tag, a['name'])}) |"
        for a in assets
    ]
    return "\n".join([
        START,
        "### Downloads",
        "",
        "| Platform | File | Downloads |",
        "|---|---|---|",
        *rows,
        "",
        f"All files in this release: ![total]({badge(repo, tag)})",
        END,
    ])


def update(repo, release):
    new = section(repo, release)
    if new is None:
        print(f"{release['tag_name']}: no files yet, skipped")
        return
    body = release.get("body") or ""
    if START in body and END in body:
        before = body[: body.index(START)].rstrip()
        after = body[body.index(END) + len(END):].strip()
        body = before + "\n\n" + new + ("\n\n" + after if after else "")
    else:
        body = body.rstrip() + "\n\n" + new
    if body == (release.get("body") or ""):
        print(f"{release['tag_name']}: already up to date")
        return
    gh("api", "-X", "PATCH", f"repos/{repo}/releases/{release['id']}", "--input", "-",
       data=json.dumps({"body": body}))
    print(f"{release['tag_name']}: downloads table updated ({len(release['assets'])} files)")


def main():
    repo, tags = sys.argv[1], sys.argv[2:]
    releases = json.loads(gh("api", "--paginate", f"repos/{repo}/releases?per_page=100"))
    for r in releases:
        if r.get("draft"):
            continue
        if tags and r["tag_name"] not in tags:
            continue
        update(repo, r)


if __name__ == "__main__":
    main()
