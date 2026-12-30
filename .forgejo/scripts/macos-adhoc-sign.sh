#!/usr/bin/env bash
# Signs a macOS app bundle completely with an ad-hoc identity ("-"): every Mach-O inside it, then the
# bundle itself, which seals its resources. Without this the binaries carry only the linker's ad-hoc
# signature (Identifier = executable name, no sealed resources), and macOS Local Network privacy
# (macOS 15+) cannot track the app: connections to printers on the local network then fail with
# "No route to host" and the permission prompt may never appear (Apple TN3179). Also adds the text
# macOS shows in that prompt. Same approach as upstream's build_orca.yml, without a Developer ID.
# Usage: macos-adhoc-sign.sh path/to/OrcaSlicer.app
set -euo pipefail

app="$1"
plist="$app/Contents/Info.plist"
text="OrcaSlicer connects to 3D printers on your local network to send prints and show their status."
/usr/libexec/PlistBuddy -c "Set :NSLocalNetworkUsageDescription $text" "$plist" 2>/dev/null ||
    /usr/libexec/PlistBuddy -c "Add :NSLocalNetworkUsageDescription string $text" "$plist"

# file(1) is batched through xargs; universal binaries also print per-architecture lines, dropped here.
machos=()
while IFS= read -r f; do machos+=("$f"); done < <(
    find "$app" -type f -print0 | xargs -0 file --no-pad --mime-type -- |
        grep -v ' (for architecture ' | grep ': application/x-mach-binary$' |
        sed 's|: application/x-mach-binary$||')
if [ "${#machos[@]}" -eq 0 ]; then
    echo "no Mach-O files found in $app" >&2
    exit 1
fi
echo "signing ${#machos[@]} Mach-O files in $app"
codesign --force --sign - "${machos[@]}"
codesign --force --sign - "$app"
codesign --verify --deep --strict --verbose=2 "$app"
codesign -dv "$app" 2>&1 | grep -E '^(Identifier|Signature|Sealed)'
