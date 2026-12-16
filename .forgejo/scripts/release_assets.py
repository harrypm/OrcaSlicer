#!/usr/bin/env python3
"""Release and release-asset helper for this fork's Forgejo workflows.

Standard library + curl only, so it runs on the Linux, macOS and Windows runners alike.
Environment: RELEASE_API (e.g. http://host:3030/api/v1), RELEASE_TOKEN, REPO (owner/name).
The token goes to curl on stdin, never on its command line.

  release_assets.py has    TAG NAME                 exit 0 if release TAG has asset NAME, else 1
  release_assets.py fetch  TAG NAME OUT             download asset NAME of release TAG to OUT
  release_assets.py ensure TAG TITLE [--prerelease] [--target SHA] [--body-file F]
  release_assets.py upload TAG FILE...              upload files, replacing assets of the same name
"""
import json
import os
import subprocess
import sys
import urllib.error
import urllib.parse
import urllib.request

API = os.environ["RELEASE_API"].rstrip("/")
TOKEN = os.environ["RELEASE_TOKEN"]
REPO = os.environ["REPO"]
SERVER = API[: -len("/api/v1")] if API.endswith("/api/v1") else API


def api(method, path, data=None):
    body = json.dumps(data).encode() if data is not None else None
    req = urllib.request.Request(API + path, data=body, method=method)
    req.add_header("Authorization", "token " + TOKEN)
    if body is not None:
        req.add_header("Content-Type", "application/json")
    try:
        with urllib.request.urlopen(req, timeout=120) as r:
            raw = r.read()
            return json.loads(raw) if raw else None
    except urllib.error.HTTPError as e:
        if e.code == 404:
            return None
        sys.exit(f"{method} {path}: HTTP {e.code} {e.read()[:300]!r}")


def release(tag):
    return api("GET", f"/repos/{REPO}/releases/tags/{urllib.parse.quote(tag, safe='')}")


def curl(args):
    cmd = ["curl", "-fsS", "--retry", "3", "-H", "@-"] + args
    subprocess.run(cmd, input=f"Authorization: token {TOKEN}\n", text=True, check=True)


def main(argv):
    if len(argv) < 2:
        sys.exit(__doc__)
    cmd, tag = argv[0], argv[1]
    if cmd == "has":
        rel = release(tag)
        found = bool(rel) and any(a["name"] == argv[2] for a in rel.get("assets", []))
        print(f"{tag}/{argv[2]}: {'present' if found else 'missing'}")
        return 0 if found else 1
    if cmd == "fetch":
        name, out = argv[2], argv[3]
        rel = release(tag)
        if not rel or not any(a["name"] == name for a in rel.get("assets", [])):
            sys.exit(f"{tag}/{name} is missing: run the 'Dependency bundles' workflow for this platform first.")
        url = f"{SERVER}/{REPO}/releases/download/{urllib.parse.quote(tag)}/{urllib.parse.quote(name)}"
        curl(["-L", "-o", out, url])
        print(f"fetched {name} ({os.path.getsize(out)} bytes)")
        return 0
    if cmd == "ensure":
        title = argv[2]
        opts = argv[3:]
        rel = release(tag)
        if rel:
            print(f"release {tag} exists (id {rel['id']})")
            return 0
        body = ""
        if "--body-file" in opts:
            with open(opts[opts.index("--body-file") + 1], encoding="utf-8") as f:
                body = f.read()
        data = {"tag_name": tag, "name": title, "body": body, "prerelease": "--prerelease" in opts}
        if "--target" in opts:
            data["target_commitish"] = opts[opts.index("--target") + 1]
        rel = api("POST", f"/repos/{REPO}/releases", data)
        print(f"created release {tag} (id {rel['id']})")
        return 0
    if cmd == "upload":
        rel = release(tag)
        if not rel:
            sys.exit(f"release {tag} does not exist")
        for path in argv[2:]:
            name = os.path.basename(path)
            for a in rel.get("assets", []):
                if a["name"] == name:
                    api("DELETE", f"/repos/{REPO}/releases/{rel['id']}/assets/{a['id']}")
            url = f"{API}/repos/{REPO}/releases/{rel['id']}/assets?name={urllib.parse.quote(name)}"
            curl(["-o", os.devnull, "-X", "POST", "-F", f"attachment=@{path}", url])
            print(f"uploaded {name} ({os.path.getsize(path)} bytes)")
        return 0
    sys.exit(__doc__)


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
