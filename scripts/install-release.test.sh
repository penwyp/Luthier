#!/bin/bash
# 在 Apple Silicon Mac 上离线运行。只模拟下载和一次文件移动失败。
set -euo pipefail
cd "$(dirname "$0")"
export fixture
fixture="$(mktemp -d "${TMPDIR:-/tmp}/luthier-test.XXXXXX")"
trap 'rm -rf -- "$fixture"' EXIT
export TMPDIR="$fixture" PATH="$fixture/bin:/usr/bin:/bin:/usr/sbin:/sbin"
unset LUTHIER_GITHUB_REPO
mkdir "$fixture/bin"
dest="$fixture/Applications 测试"
target="$dest/Luthier.app"
app="$fixture/Luthier.app"
mkdir -p "$app/Contents/MacOS"
cp /usr/bin/true "$app/Contents/MacOS/Luthier"
plist="$app/Contents/Info.plist"
plutil -create xml1 "$plist"
plutil -insert CFBundleIdentifier -string com.penwyp.luthier "$plist"
plutil -insert CFBundleExecutable -string Luthier "$plist"
plutil -insert CFBundlePackageType -string APPL "$plist"
codesign --force -s - "$app"
ditto -c -k --keepParent "$app" "$fixture/update.zip"
name=Luthier-v0.1.0-rc.1-macos-arm64.zip
hash="$(shasum -a 256 "$fixture/update.zip" | awk '{print toupper($1)}')"
printf '%s  %s.dmg\n%s *./%s\n' "$hash" "$name" "$hash" "$name" > "$fixture/sums"
export releases=https://github.com/penwyp/Luthier/releases name
cat > "$fixture/releases.atom" <<EOF
<feed xmlns="http://www.w3.org/2005/Atom">
  <link href="$releases.atom" rel="self"/>
  <entry><link rel="alternate" href="$releases/tag/v0.0.9"/></entry>
  <entry><link href="$releases/tag/invalid"/></entry>
  <entry><link href="$releases/tag/rc%2f1%2B2"/></entry>
  <entry><link href="$releases/tag/older"/></entry>
</feed>
EOF

cat > "$fixture/bin/curl" <<'MOCK'
#!/bin/bash
set -eu
follow=0 proto=0 redir=0 tls=0 agent=0
while (( $# > 1 )); do
    case "$1" in
        -o) out="$2"; shift ;;
        -w) format="$2"; shift ;;
        -H) [[ "$2" == 'User-Agent: Luthier-Installer' ]]; agent=1; shift ;;
        --proto) [[ "$2" == '=https' ]]; proto=1; shift ;;
        --proto-redir) [[ "$2" == '=https' ]]; redir=1; shift ;;
        --tlsv1.2) tls=1 ;;
        -L) follow=1 ;;
        -q|-sS|--globoff|--progress-bar) ;;
        --connect-timeout|--speed-limit|--speed-time) shift ;;
        *) echo "Unexpected curl option: $1" >&2; exit 1 ;;
    esac
    shift
done
(( proto && redir && tls && agent ))
printf '%s\n' "$1" >> "$fixture/urls"
if [[ "$1" == "$releases/latest" ]]; then
    [[ "$follow" == 0 && "$format" == '%{http_code} %{redirect_url}' ]]
    printf '%s %s' "${latest_code:-302}" "${latest_url:-$releases}"
    exit 0
fi
[[ "$follow" == 1 && "$format" == '%{http_code} %{url_effective}' ]]
code=200 effective="$1"
case "$1" in
    "$releases.atom") cp "$fixture/releases.atom" "$out" ;;
    "$releases/download/v0.0.9/SHA256SUMS.txt"|"$releases/download/missing"*/SHA256SUMS.txt)
        code=404; printf 'Not Found' > "$out" ;;
    "$releases/download/invalid/SHA256SUMS.txt")
        printf '%064d  ../%s\nbad-hash  %s\n' 0 "$name" "$name" > "$out" ;;
    "$releases/download/"*/SHA256SUMS.txt)
        effective="${sums_url:-https://objects.githubusercontent.com/sums}"
        cp "$fixture/sums" "$out" ;;
    "$releases/download/"*/"$name")
        effective="${zip_url:-https://release-assets.githubusercontent.com/asset?signature=abc}"
        cp "$fixture/update.zip" "$out" ;;
    *) echo "Unexpected URL: $1" >&2; exit 1 ;;
esac
printf '%s %s' "$code" "$effective"
MOCK
cat > "$fixture/bin/mv" <<'MOCK'
#!/bin/bash
if [[ -f "$fixture/fail-swap" && "$1" == */.luthier-install.*/Luthier.app ]]; then exit 1; fi
exec /bin/mv "$@"
MOCK
chmod +x "$fixture/bin/"*

check() {
    local want="$1" message="$2" result=0
    shift 2
    : > "$fixture/urls"
    /bin/bash -s -- --dir "$dest" --no-open --no-quit "$@" < install-release.sh > "$fixture/log" 2>&1 || result=$?
    if [[ "$result" != "$want" ]] || ! grep -Fq "$message" "$fixture/log"; then
        cat "$fixture/log" >&2
        printf '预期退出码 %s 和提示「%s」，实际退出码 %s\n' "$want" "$message" "$result" >&2
        exit 1
    fi
}

check_urls() {
    local url expected_urls
    expected_urls="$(for url in "$@"; do printf '%s%s\n' "$releases" "$url"; done)"
    if [[ "$(cat "$fixture/urls")" != "$expected_urls" ]]; then
        printf '预期请求\n%s\n实际请求\n' "$expected_urls" >&2
        cat "$fixture/urls" >&2
        exit 1
    fi
}

check 0 '用法' --help
check 2 '未知选项' --unknown
for flag in --tag --dir --repo; do check 2 '缺少参数' "$flag"; done
check 2 '缺少参数' --tag --no-open
for code in 403 429; do latest_code="$code" check 1 '速率限制'; done

latest_url="$releases/tag/v0.1.0" check 0 '已安装 Luthier v0.1.0 到'
check_urls /latest /download/v0.1.0/SHA256SUMS.txt "/download/v0.1.0/$name"
: > "$target/old"
check 0 '已安装 Luthier rc/1+2 到' --prerelease --tag 'rc/1+2'
rc=/download/rc%2F1%2B2
check_urls "$rc/SHA256SUMS.txt" "$rc/$name"
[[ ! -e "$target/old" ]]
codesign --verify --deep --strict "$target"
check 1 'HTTP 404' --tag missing
check_urls /download/missing/SHA256SUMS.txt

missing=/download/v0.0.9/SHA256SUMS.txt
candidates=(/download/invalid/SHA256SUMS.txt "$rc/SHA256SUMS.txt" "$rc/$name")
check 0 '暂未发布正式版，自动切换为最新测试版…'
grep -Fq '已安装 Luthier rc/1+2 到' "$fixture/log"
check_urls /latest .atom "$missing" "${candidates[@]}"
latest_url="$releases/tag/v0.0.9" check 0 '暂未发布正式版'
check_urls /latest "$missing" .atom "${candidates[@]}"
check 0 '已安装 Luthier rc/1+2 到' --prerelease
check_urls .atom "$missing" "${candidates[@]}"

: > "$target/old"
: > "$fixture/fail-swap"
check 1 '回退' --tag 'rc/1+2'
[[ -f "$target/old" ]]
rm "$fixture/fail-swap"
plutil -replace CFBundleIdentifier -string other.app "$target/Contents/Info.plist"
check 1 '拒绝覆盖' --prerelease
[[ "$(plutil -extract CFBundleIdentifier raw "$target/Contents/Info.plist")" == other.app ]]
rm -rf "$target"
ln -s "$app" "$target"
check 1 '拒绝覆盖' --tag v0.1.0
[[ -L "$target" ]]

latest_url=https://github.com.other.example/releases/tag/v1 check 1 '不受信任'
check_urls /latest
sums_url=https://objects.githubusercontent.com.other.example/sums check 1 '不受信任' --tag v1
check_urls /download/v1/SHA256SUMS.txt
for url in http://github.com https://github.com@other.example https://github.com:444 https://github.com.other.example https://evilgithubusercontent.com; do
    zip_url="$url/asset" check 1 '不受信任' --tag v1
done
printf '%s  %s\n' "$hash" "$name" >> "$fixture/sums"
check 1 '重复' --tag v1
printf '%064d  %s\n' 0 "$name" > "$fixture/sums"
check 1 'SHA-256 校验失败' --tag v1

{
    printf '<feed>\n'
    for ((i=1; i<=20; i++)); do printf '<entry><link href="%s/tag/missing%d"/></entry>\n' "$releases" "$i"; done
    printf '<entry><link href="%s/tag/older"/></entry></feed>\n' "$releases"
} > "$fixture/releases.atom"
check 1 '最近 20 个版本' --prerelease
[[ "$(wc -l < "$fixture/urls")" -eq 21 ]]
if compgen -G "$dest/.luthier-install.*" || compgen -G "$fixture/luthier-install.*"; then exit 1; fi
printf '安装脚本离线测试通过。\n'
