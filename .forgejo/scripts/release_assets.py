#!/usr/bin/env python3
"""Release and release-asset helper for this fork's Forgejo workflows.

Standard library + curl only, so it runs on the Linux, macOS and Windows runners alike.
Environment: RELEASE_API (e.g. http://host:3030/api/v1), RELEASE_TOKEN, REPO (owner/name).
The token goes to curl on stdin, never on its command line.

  release_assets.py has    TAG NAME                 exit 0 if release TAG has asset NAME, else 1
  release_assets.py fetch  TAG NAME OUT             download asset NAME of release TAG to OUT
  release_assets.py ensure TAG TITLE [--prerelease] [--target SHA] [--body-file F]
  release_assets.py upload TAG FILE...              upload files, replacing assets of the same name
  release_assets.py pkg-fetch PKG VERSION NAME OUT  download a file of the generic package PKG and check
                                                    it against NAME.sha256 from the same package
  release_assets.py pkg-upload PKG VERSION FILE...  add files to the generic package PKG (never replaces)

Forgejo serves release files only on a web route, which refuses a job's own token on a private
repository, so jobs download bundles from the generic package registry (linked to this repository).
"""
import hashlib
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
    if cmd == "pkg-fetch":
        pkg, ver, name, out = argv[1], argv[2], argv[3], argv[4]
        base = f"{API[: -len('/v1')]}/packages/{REPO.split('/')[0]}/generic/{pkg}/{ver}"
        curl(["-L", "-o", out, f"{base}/{urllib.parse.quote(name)}"])
        curl(["-L", "-o", out + ".sha256", f"{base}/{urllib.parse.quote(name)}.sha256"])
        with open(out + ".sha256", encoding="utf-8") as f:
            want = f.read().split()[0].lower()
        h = hashlib.sha256()
        with open(out, "rb") as f:
            for chunk in iter(lambda: f.read(1 << 20), b""):
                h.update(chunk)
        if h.hexdigest() != want:
            sys.exit(f"{name}: SHA-256 {h.hexdigest()} does not match {want}")
        os.remove(out + ".sha256")
        print(f"fetched {name} ({os.path.getsize(out)} bytes, SHA-256 OK)")
        return 0
    if cmd == "pkg-upload":
        pkg, ver = argv[1], argv[2]
        base = f"{API[: -len('/v1')]}/packages/{REPO.split('/')[0]}/generic/{pkg}/{ver}"
        for path in argv[3:]:
            name = os.path.basename(path)
            r = subprocess.run(["curl", "-sS", "-o", os.devnull, "-w", "%{http_code}", "-H", "@-",
                                "--upload-file", path, f"{base}/{urllib.parse.quote(name)}"],
                               input=f"Authorization: token {TOKEN}\n", text=True, capture_output=True)
            code = r.stdout.strip()
            if code == "409":
                print(f"{name}: already in {pkg}/{ver}, kept")
            elif code != "201":
                sys.exit(f"{name}: upload to {pkg}/{ver} failed (HTTP {code}) {r.stderr.strip()}")
            else:
                print(f"uploaded {name} to {pkg}/{ver}")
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
