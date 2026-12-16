#!/usr/bin/env python3
"""Make an unpacked dependency bundle usable at its new location.

The dependency trees carry the absolute path they were built at in text files (CMake package
files, pkg-config .pc files, wx-config, libtool .la). Each bundle records that path in
<root>/.bundle-root; this rewrites it to the folder the bundle now sits in.

  relocate_deps.py ROOT          ROOT = the unpacked OrcaSlicer_dep (or destdir) folder
  relocate_deps.py --mark ROOT   record ROOT's current path in ROOT/.bundle-root (when packing)
"""
import os
import re
import sys

MAX_SIZE = 8 * 1024 * 1024


def norm(path):
    return os.path.abspath(path).replace("\\", "/")


def main(argv):
    if len(argv) == 2 and argv[0] == "--mark":
        root = argv[1]
        with open(os.path.join(root, ".bundle-root"), "w", encoding="utf-8") as f:
            f.write(norm(root) + "\n")
        print(f"marked {norm(root)}")
        return 0
    if len(argv) != 1:
        sys.exit(__doc__)
    root = argv[0]
    with open(os.path.join(root, ".bundle-root"), encoding="utf-8") as f:
        old = f.read().strip()
    new = norm(root)
    if old == new:
        print(f"bundle already at {new}")
        return 0
    # The old path in forward- and backslash form; drive letters case-insensitively on Windows.
    forms = {old, old.replace("/", "\\")}
    pattern = re.compile(b"|".join(re.escape(f.encode()) for f in sorted(forms, key=len, reverse=True)),
                         re.IGNORECASE if re.match(r"^[A-Za-z]:", old) else 0)
    changed = 0
    for dirpath, _dirs, files in os.walk(root):
        for name in files:
            path = os.path.join(dirpath, name)
            if os.path.islink(path) or os.path.getsize(path) > MAX_SIZE:
                continue
            with open(path, "rb") as f:
                data = f.read()
            if b"\0" in data[:8192] or not pattern.search(data):
                continue

            def repl(m):
                return new.replace("/", "\\").encode() if b"\\" in m.group(0) else new.encode()

            with open(path, "wb") as f:
                f.write(pattern.sub(repl, data))
            changed += 1
    with open(os.path.join(root, ".bundle-root"), "w", encoding="utf-8") as f:
        f.write(new + "\n")
    print(f"relocated {old} -> {new} in {changed} file(s)")
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
