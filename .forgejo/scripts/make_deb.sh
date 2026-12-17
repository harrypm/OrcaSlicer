#!/usr/bin/env bash
# Wraps the OrcaSlicer-ff5m AppImage into a Debian package, so the .deb runs exactly the binaries of the AppImage:
#   /opt/orcaslicer-ff5m/          the AppImage's files, with the libraries it bundles
#   /usr/bin/orcaslicer-ff5m       symlink to /opt/orcaslicer-ff5m/AppRun (AppRun finds its folder through the link)
#   /usr/share/applications/orcaslicer-ff5m.desktop and the 192 px icon
# Depends: the libraries the AppImage takes from the system (scripts/appimage_lib_policy.sh: GTK 3, WebKitGTK 4.1,
# GStreamer, GL, ...), as dpkg-shlibdeps maps them to packages; a fixed list if that fails.
#
# Usage: make_deb.sh APPIMAGE TAG OUT.deb
#   TAG: v2.6.0-dev-ff5m.2 or similar; the package version is 2.6.0~dev-ff5m.2 (sorts before 2.6.0).
# Needs: Debian or Ubuntu with dpkg-dev, and the system libraries installed (as on the machine that built the AppImage).
set -euo pipefail

appimage=$(realpath "$1")
tag=$2
out=$(realpath -m "$3")
pkg=orcaslicer-ff5m

# v2.6.0-dev-ff5m.2 -> 2.6.0~dev-ff5m.2: Debian versions must start with a digit, and ~ sorts before the release.
version=${tag#v}
version=${version/-/\~}
[[ $version =~ ^[0-9][A-Za-z0-9.+~-]*$ ]] || { echo "make_deb.sh: cannot make a Debian version of '$tag'" >&2; exit 2; }

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
cd "$work"

chmod +x "$appimage"
# Type-2 AppImages extract themselves without FUSE.
"$appimage" --appimage-extract >/dev/null
appdir=$work/root/opt/$pkg
mkdir -p "$work/root/opt" "$work/root/usr/bin" "$work/root/usr/share/applications" \
         "$work/root/usr/share/icons/hicolor/192x192/apps" "$work/root/DEBIAN"
mv squashfs-root "$appdir"
chmod -R u+rwX,go+rX,go-w "$appdir"
[ -x "$appdir/AppRun" ] || { echo "make_deb.sh: no AppRun in $appimage" >&2; exit 3; }

ln -s "/opt/$pkg/AppRun" "$work/root/usr/bin/$pkg"

icon=$(find "$appdir/usr/share/icons/hicolor/192x192/apps" -maxdepth 1 -name '*.png' 2>/dev/null | head -n1 || true)
[ -n "$icon" ] || icon=$(find "$appdir" -maxdepth 1 -name '*.png' | head -n1)
[ -n "$icon" ] || { echo "make_deb.sh: no icon in the AppImage" >&2; exit 4; }
cp "$icon" "$work/root/usr/share/icons/hicolor/192x192/apps/$pkg.png"

cat > "$work/root/usr/share/applications/$pkg.desktop" <<EOF
[Desktop Entry]
Name=OrcaSlicer ff5m
GenericName=3D printing slicer
Comment=OrcaSlicer with a Device tab for the Flashforge Adventurer 5M Pro
Exec=$pkg %F
Icon=$pkg
Terminal=false
Type=Application
Categories=Graphics;3DGraphics;Engineering;
MimeType=model/stl;application/vnd.ms-3mfdocument;application/prs.wavefront-obj;application/x-amf;
EOF

# The libraries every ELF file of the package needs from the system. Bundled libraries are found through -l and
# left out (they belong to no package); --ignore-missing-info keeps them from failing the run.
depends=""
if command -v dpkg-shlibdeps >/dev/null 2>&1; then
    mkdir -p debian
    printf 'Source: %s\n\nPackage: %s\nArchitecture: amd64\n' "$pkg" "$pkg" > debian/control
    elfs=()
    declare -A libdirs=()
    while IFS= read -r -d '' f; do
        IFS= read -r -n 4 -d '' magic < "$f" 2>/dev/null || true
        [[ $magic == $'\177ELF' ]] || continue
        elfs+=(-e "$f")
        [[ $f == *.so || $f == *.so.* ]] && libdirs["$(dirname "$f")"]=1
    done < <(find "$appdir" -type f -print0)
    lflags=()
    for d in "${!libdirs[@]}"; do lflags+=("-l$d"); done
    if shl=$(dpkg-shlibdeps -O --ignore-missing-info "${lflags[@]}" "${elfs[@]}" 2>"$work/shlibdeps.log"); then
        depends=$(sed -n 's/^shlibs:Depends=//p' <<<"$shl")
    else
        echo "make_deb.sh: dpkg-shlibdeps failed, using the fixed list:" >&2
        tail -n 5 "$work/shlibdeps.log" >&2
    fi
fi
if [ -z "$depends" ]; then
    # What dpkg-shlibdeps found for v2.6.0-dev-ff5m.2 on Ubuntu 24.04, less the libraries the AppImage bundles.
    depends="libc6 (>= 2.38), libstdc++6 (>= 13.1), libgcc-s1, libgtk-3-0t64 (>= 3.24.22), libwebkit2gtk-4.1-0, \
libjavascriptcoregtk-4.1-0, libsoup-3.0-0, libsecret-1-0, libgstreamer1.0-0, libgstreamer-plugins-base1.0-0, libgl1, \
libglx0, libopengl0, libegl1, libx11-6, libxext6, libsm6, libice6, libxkbcommon0, libwayland-client0, libwayland-egl1, \
libfontconfig1, libdbus-1-3"
fi

cat > "$work/root/DEBIAN/control" <<EOF
Package: $pkg
Version: $version
Architecture: amd64
Maintainer: harrypm <noreply@mediamadness.org>
Installed-Size: $(du -sk "$work/root" | cut -f1)
Depends: $depends
Section: graphics
Priority: optional
Homepage: https://git.mediamadness.org/harrypm/OrcaSlicer
Description: OrcaSlicer with a Device tab for the Flashforge Adventurer 5M Pro
 OrcaSlicer 2.6.0-dev with the Flashforge 5M Pro changes of this fork: camera,
 temperatures, filtration, print log, alerts and file control on the Device tab,
 and Print Cloud for your own server. The files are those of the AppImage of the
 same release, installed under /opt/orcaslicer-ff5m; start it as orcaslicer-ff5m.
EOF

dpkg-deb --root-owner-group -Zxz --build "$work/root" "$out" >/dev/null
echo "built $out ($version)"
echo "Depends: $depends"
