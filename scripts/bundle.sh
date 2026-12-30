#!/usr/bin/env bash
set -euo pipefail

cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
root="$PWD"
export CLANG_MODULE_CACHE_PATH="$root/.build/cache"
mkdir -p "$CLANG_MODULE_CACHE_PATH" "$root/dist"

git_tag="${LUTHIER_GIT_TAG:-$(git describe --tags --exact-match 2>/dev/null || true)}"
version="${LUTHIER_VERSION:-}"
if [[ -z "$version" ]]; then
    version="${git_tag:-$(git describe --tags --always 2>/dev/null || echo 0.0.0-dev)}"
    if [[ "$version" =~ ^v[0-9] ]]; then version="${version#v}"; fi
fi
build="${LUTHIER_BUILD:-$(git rev-list --count HEAD 2>/dev/null || echo 1)}"
git_sha="${LUTHIER_GIT_SHA:-$(git rev-parse --short HEAD 2>/dev/null || echo unknown)}"
github_repo="${LUTHIER_GITHUB_REPO:-penwyp/Luthier}"

swiftpm_options=(
    --arch arm64
    --cache-path "$root/.build/spm-cache"
    --config-path "$root/.build/spm-config"
    --security-path "$root/.build/spm-security"
    --manifest-cache local
)
swift build -c release --disable-sandbox "${swiftpm_options[@]}" -debug-info-format none -Xswiftc -warnings-as-errors
release="$(swift build -c release --disable-sandbox "${swiftpm_options[@]}" --show-bin-path)"

stage="$(mktemp -d "$root/dist/.bundle.XXXXXX")"
trap 'rm -rf -- "$stage"' EXIT
app="$stage/Luthier.app"
contents="$app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
install -m 755 "$release/LuthierApp" "$contents/MacOS/Luthier"
install -m 755 "$release/kbctl" "$contents/MacOS/kbctl"

shopt -s nullglob
bundles=("$release"/*.bundle)
if (( ${#bundles[@]} == 0 )); then
    echo "No SwiftPM resource bundles found in $release" >&2
    exit 1
fi
for bundle in "${bundles[@]}"; do
    name="${bundle##*/}"
    ditto "$bundle" "$contents/Resources/$name"
done

cat > "$contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleIdentifier</key>
    <string>com.penwyp.luthier</string>
    <key>CFBundleName</key>
    <string>Luthier</string>
    <key>CFBundleExecutable</key>
    <string>Luthier</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>LuthierPermissionProbe</key>
    <true/>
    <key>NSHighResolutionCapable</key>
    <true/>
</dict>
</plist>
PLIST

# Let plutil encode arbitrary tag names as XML strings.
plist="$contents/Info.plist"
plutil -insert CFBundleShortVersionString -string "$version" "$plist"
plutil -insert CFBundleVersion -string "$build" "$plist"
plutil -insert LuthierGitTag -string "$git_tag" "$plist"
plutil -insert LuthierGitSHA -string "$git_sha" "$plist"
plutil -insert LuthierGitHubRepo -string "$github_repo" "$plist"

if [[ ! -f "$root/Assets/AppIcon.icns" ]]; then
    swift "$root/scripts/generate-icon.swift" "$root"
fi
install -m 644 "$root/Assets/AppIcon.icns" "$contents/Resources/AppIcon.icns"
install -m 644 "$root/LICENSE" "$contents/Resources/LICENSE"
plutil -lint "$contents/Info.plist"
# Sign each executable so even SwiftPM's unsigned auxiliary executable is sealed.
identity="${LUTHIER_SIGN_IDENTITY:-}"
if [[ -z "$identity" ]]; then
    if [[ "${LUTHIER_ADHOC_SIGN:-}" == 1 || "${CI:-}" == true ]]; then
        identity="-"
    elif security find-identity -v -p codesigning | grep -F '"Luthier Local Dev"' >/dev/null; then
        identity="Luthier Local Dev"
    else
        identity="-"
    fi
fi
printf 'Signing identity: %s\n' "$identity"
codesign --force -s "$identity" "$contents/MacOS/kbctl"
codesign --force --deep -s "$identity" "$app"
codesign --verify --deep --strict "$app"

destination="$root/dist/Luthier.app"
rm -rf -- "$destination"
mv -- "$app" "$destination"
printf 'Packaged %s\n' "$destination"
if [[ -n "${LUTHIER_APP:-}" ]]; then exit 0; fi
if running_pids="$(pgrep -x Luthier 2>/dev/null)"; then
    printf '提示：Luthier 仍在运行（PID %s）。请先用 ⌘Q 退出旧进程，再执行 open dist/Luthier.app，否则可能继续使用旧版本。\n' \
        "${running_pids//$'\n'/, }" >&2
elif (( $? != 1 )); then
    printf '提示：无法检查正在运行的进程。如已启动 Luthier，请先用 ⌘Q 退出，再打开新包。\n' >&2
fi
