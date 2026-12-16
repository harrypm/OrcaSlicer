#!/bin/bash
# One-time setup of OrcaSlicer's macOS build tools on a self-hosted runner, without Homebrew and
# without sudo. Installs into the runner tool cache, where .forgejo/workflows/{deps,build}.yml
# look for them:
#   - cmake 4.3.0 (the version upstream's Linux build container pins) and ninja 1.13.0 from
#     PyPI wheels pinned by the SHA-256 PyPI publishes;
#   - GNU m4, autoconf, automake, libtool (as glibtool/glibtoolize, so Apple's libtool stays
#     first), texinfo, plus pkgconf, yasm and nasm, from source tarballs pinned by the SHA-256
#     that MacPorts' Portfiles list for the same versions (macports-ports master, 2026-12-16).
#     These are what upstream's macOS CI installs with Homebrew.
# Usage: bash macos-buildtools.sh   (re-running skips what is already installed)
set -euo pipefail

PREFIX=${PREFIX:-/Users/runner/hostedtoolcache/orca-buildtools/1/x64}
JOBS=${JOBS:-4}
WORK=$(mktemp -d "${TMPDIR:-/tmp}/orca-buildtools.XXXXXX")
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$PREFIX/bin"
export PATH="$PREFIX/bin:/usr/bin:/bin:/usr/sbin:/sbin"

fetch() { # url sha256 file
    curl -fsSL --retry 3 -o "$WORK/$3" "$1"
    if ! echo "$2  $WORK/$3" | shasum -a 256 -c - >/dev/null 2>&1; then
        echo "SHA-256 mismatch for $3 (from $1)"
        exit 1
    fi
}

build() { # name version url sha256 file [configure args...]
    local name=$1 ver=$2 url=$3 sum=$4 file=$5
    shift 5
    if [ -f "$PREFIX/.done-$name-$ver" ]; then
        echo "$name $ver: present"
        return
    fi
    echo "$name $ver: building"
    fetch "$url" "$sum" "$file"
    tar -C "$WORK" -xf "$WORK/$file"
    if ! (cd "$WORK/$name-$ver" &&
        ./configure --prefix="$PREFIX" "$@" >"$WORK/$name-configure.log" 2>&1 &&
        make -j"$JOBS" >"$WORK/$name-make.log" 2>&1 &&
        make install >"$WORK/$name-install.log" 2>&1); then
        echo "$name $ver failed:"
        tail -40 "$WORK/$name"-*.log
        exit 1
    fi
    touch "$PREFIX/.done-$name-$ver"
}

GNU=https://ftp.gnu.org/gnu

# GNU m4 first: macOS ships m4 1.4.6, older than autoconf needs.
build m4 1.4.21 $GNU/m4/m4-1.4.21.tar.bz2 \
    dc487e11d2f0c9e01555bb1af26be4eae983ec8f0726746505b4327186eb21fc m4-1.4.21.tar.bz2
build autoconf 2.73 $GNU/autoconf/autoconf-2.73.tar.xz \
    9fd672b1c8425fac2fa67fa0477b990987268b90ff36d5f016dae57be0d6b52e autoconf-2.73.tar.xz
build automake 1.20 $GNU/automake/automake-1.20.tar.xz \
    f6f34dad4cbe395715762b0710f7c511e39bd5cf777e6b95818ccbecf7714248 automake-1.20.tar.xz
build libtool 2.6.2 $GNU/libtool/libtool-2.6.2.tar.xz \
    2ef1067c16c97db930fd740cc9bc3d3ba9a583804ae5ac42cc3e8719e49e191e libtool-2.6.2.tar.xz \
    --program-prefix=g
# autoreconf runs plain `libtoolize`; only `libtool` clashes with Apple's tool.
ln -sf glibtoolize "$PREFIX/bin/libtoolize"
build texinfo 7.3 $GNU/texinfo/texinfo-7.3.tar.xz \
    51f74eb0f51cfa9873b85264dfdd5d46e8957ec95b88f0fb762f63d9e164c72e texinfo-7.3.tar.xz
build pkgconf 3.0.11 https://distfiles.ariadne.space/pkgconf/pkgconf-3.0.11.tar.gz \
    a3d4173954eeab43ccc9f48f2fff1dd73ea0303972587ca6d9201f0b4fa6f4ee pkgconf-3.0.11.tar.gz
ln -sf pkgconf "$PREFIX/bin/pkg-config"
build yasm 1.3.0 https://www.tortall.net/projects/yasm/releases/yasm-1.3.0.tar.gz \
    3dce6601b495f5b3d45b59f7d2492a340ee7e84b5beca17e48f862502bd5603f yasm-1.3.0.tar.gz
build nasm 3.02 https://www.nasm.us/pub/nasm/releasebuilds/3.02/nasm-3.02.tar.bz2 \
    ce7ed93281615379e4a9d4e76503c64a79c1d5ca696dbe148f16cf0b93e239af nasm-3.02.tar.bz2

# cmake + ninja: pinned wheels into a venv of the system Python, linked into bin/.
if [ ! -f "$PREFIX/.done-cmake-4.3.0-ninja-1.13.0" ]; then
    echo "cmake 4.3.0 + ninja 1.13.0: installing"
    PYPI=https://files.pythonhosted.org/packages/py3
    fetch $PYPI/c/cmake/cmake-4.3.0-py3-none-macosx_10_10_universal2.whl \
        e3d83af988c4ad687201a531440dafb6bd145a696433a4e202ac6e2b3524059d \
        cmake-4.3.0-py3-none-macosx_10_10_universal2.whl
    fetch $PYPI/n/ninja/ninja-1.13.0-py3-none-macosx_10_9_universal2.whl \
        fa2a8bfc62e31b08f83127d1613d10821775a0eb334197154c4d6067b7068ff1 \
        ninja-1.13.0-py3-none-macosx_10_9_universal2.whl
    rm -rf "$PREFIX/venv"
    /usr/bin/python3 -m venv "$PREFIX/venv"
    "$PREFIX/venv/bin/pip" install --quiet --no-index --no-deps "$WORK"/*.whl
    for t in cmake ctest cpack ninja; do ln -sf "../venv/bin/$t" "$PREFIX/bin/$t"; done
    touch "$PREFIX/.done-cmake-4.3.0-ninja-1.13.0"
fi

echo "--- $PREFIX/bin"
for t in cmake ninja m4 autoconf automake glibtoolize pkg-config makeinfo yasm nasm; do
    # No `| head -1`: with pipefail the cut-off pipe would end the script.
    v=$("$PREFIX/bin/$t" --version 2>&1 || true)
    printf '%-12s %s\n' "$t" "${v%%$'\n'*}"
done
du -sh "$PREFIX"
