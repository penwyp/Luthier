#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
export CLANG_MODULE_CACHE_PATH="$PWD/.build/cache"
mkdir -p dist "$CLANG_MODULE_CACHE_PATH"
app="${LUTHIER_APP:-dist/Luthier.app}"
tag="${LUTHIER_RELEASE_TAG:-}"
assets="${LUTHIER_RELEASE_ASSETS:-0}"
while (( $# )); do
    case "$1" in
        --with-release-assets) assets=1 ;;
        --app|--tag)
            (( $# >= 2 )) || { echo "Missing value for $1" >&2; exit 2; }
            if [[ "$1" == --app ]]; then app="$2"; else tag="$2"; fi
            shift ;;
        *) echo "Usage: $0 [--app path] [--tag label] [--with-release-assets]" >&2; exit 2 ;;
    esac
    shift
done
plist="$app/Contents/Info.plist"
[[ -f "$plist" ]] || { echo "Missing $plist" >&2; exit 1; }
if [[ -z "$tag" ]]; then tag="$(plutil -extract LuthierGitTag raw "$plist" 2>/dev/null || true)"; fi
if [[ -z "$tag" ]]; then tag="$(plutil -extract CFBundleShortVersionString raw "$plist")"; fi
safe_tag="$(printf '%s' "$tag" | LC_ALL=C tr -c 'A-Za-z0-9._-' '-' | sed 's/^-*//;s/-*$//')"
[[ -n "$safe_tag" ]] || safe_tag="release"
base="Luthier-$safe_tag-macos-arm64"
work="$(mktemp -d "$PWD/dist/.dmg.XXXXXX")"
mount_dir=''
device=''
detach_image() {
    local attempt target="${device:-$mount_dir}"
    for attempt in 1 2 3; do
        if hdiutil detach "$target"; then return 0; fi
        sleep 1
    done
    hdiutil detach -force "$target"
}
cleanup_image() {
    if [[ -n "$device" || -n "$mount_dir" ]]; then detach_image || return 1; fi
    rm -rf -- "$work"
}
trap cleanup_image EXIT
stage="$work/stage"
mkdir -p "$stage/.background"
swift scripts/generate-dmg-bg.swift "$stage/.background/background.png" "$tag"
ditto "$app" "$stage/Luthier.app"
ln -s /Applications "$stage/Applications"
ditto Assets/AppIcon.icns "$stage/.VolumeIcon.icns"
write_finder_layout() {
    "${LUTHIER_DMG_PYTHON:-python3}" - "$mount_dir" <<'PY'
from pathlib import Path
import sys
from ds_store import DSStore
from mac_alias import Alias

root = Path(sys.argv[1])
background = Alias.for_file(str(root / '.background' / 'background.png'))
with DSStore.open(str(root / '.DS_Store'), 'w+') as store:
    store['.']['vSrn'] = ('long', 1)
    store['.']['icvl'] = ('type', b'icnv')
    store['.']['bwsp'] = dict(WindowBounds='{{120, 120}, {660, 420}}',
                              ShowToolbar=False, ShowSidebar=False, ShowStatusBar=False,
                              ShowPathbar=False, ShowTabView=False, ContainerShowSidebar=False)
    store['.']['icvp'] = dict(viewOptionsVersion=1, backgroundType=2,
                              backgroundImageAlias=background.to_bytes(), iconSize=112.0,
                              arrangeBy='none', labelOnBottom=True, textSize=12.0,
                              showIconPreview=True, showItemInfo=False, scrollPositionX=0.0,
                              scrollPositionY=0.0, gridOffsetX=0.0, gridOffsetY=0.0, gridSpacing=100.0)
    store['Luthier.app']['Iloc'] = (175, 205)
    store['Applications']['Iloc'] = (485, 205)
PY
}
configure_finder() {
    # The explicit mount point remains usable by the EXIT trap even if the plist is malformed.
    device="$(plutil -extract system-entities.0.dev-entry raw "$work/mount.plist" 2>/dev/null || true)"
    local discovered
    if ! discovered="$(python3 - "$work/mount.plist" <<'PY'
import plistlib, sys
with open(sys.argv[1], 'rb') as f:
    print(next(e['mount-point'] for e in plistlib.load(f)['system-entities'] if 'mount-point' in e))
PY
)"; then
        echo 'Cannot read mounted volume from hdiutil output' >&2
        return 1
    fi
    mount_dir="$discovered"
    if command -v SetFile >/dev/null; then SetFile -a C "$mount_dir" || echo 'Warning: volume icon unavailable' >&2; fi
    cat > "$work/layout.applescript" <<'APPLESCRIPT'
on run argv
    set volumeFolder to POSIX file (item 1 of argv) as alias
    tell application "/System/Library/CoreServices/Finder.app"
        set rootFolder to disk of (volumeFolder as item)
        open rootFolder
        set win to container window of rootFolder
        set current view of win to icon view
        set toolbar visible of win to false
        set statusbar visible of win to false
        try
            set sidebar width of win to 0
        end try
        set bounds of win to {120, 120, 780, 568}
        set opts to icon view options of win
        set arrangement of opts to not arranged
        set icon size of opts to 112
        set background picture of opts to file ".background:background.png" of rootFolder
        set position of item "Luthier.app" of rootFolder to {175, 205}
        set position of item "Applications" of rootFolder to {485, 205}
        update rootFolder without registering applications
        delay 1
        close win
        delay 1
    end tell
end run
APPLESCRIPT
    # A Finder permission prompt can outlive AppleScript's own event timeout.
    if ! python3 - "$work/layout.applescript" "$mount_dir" <<'PY'
import subprocess, sys
try:
    sys.exit(subprocess.run(['osascript', *sys.argv[1:]], timeout=20).returncode)
except subprocess.TimeoutExpired:
    sys.exit(124)
PY
    then
        echo 'Warning: Finder automation unavailable. Writing .DS_Store directly.' >&2
        write_finder_layout || echo 'Warning: Finder layout unavailable. Continuing with a drag-and-drop DMG.' >&2
    fi
    detach_image
    device=''
    mount_dir=''
}
if ! hdiutil create -srcfolder "$stage" -volname Luthier -fs HFS+ -format UDRW "$work/rw.dmg"; then
    # Some sandboxed builders cannot start hdiejectd even for image creation.
    echo 'Warning: creating HFS+ without mounting. Finder layout unavailable.' >&2
    hdiutil makehybrid -hfs -hfs-volume-name Luthier -ov -o "$work/rw.dmg" "$stage"
elif hdiutil attach -readwrite -noverify -noautoopen -mountpoint "$work/mounted" -plist "$work/rw.dmg" > "$work/mount.plist"; then
    mount_dir="$work/mounted"
    configure_finder
else
    echo 'Warning: cannot attach image. Finder layout unavailable.' >&2
fi
hdiutil convert "$work/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$work/$base.dmg"
rm -f -- "$work/rw.dmg"
hdiutil verify "$work/$base.dmg"
mv -f "$work/$base.dmg" dist/
if [[ "$assets" == 1 ]]; then
    ditto -c -k --keepParent "$stage/Luthier.app" "$work/$base.zip"
    mv -f "$work/$base.zip" dist/
    (cd dist && shasum -a 256 "$base.dmg" "$base.zip" > SHA256SUMS.txt && shasum -a 256 -c SHA256SUMS.txt)
fi
