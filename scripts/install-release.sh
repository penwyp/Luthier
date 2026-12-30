#!/bin/bash
set -euo pipefail

usage() {
    printf '%s\n' \
        '用法：bash install-release.sh [选项]' \
        '从 GitHub Releases 安装 Luthier（Apple Silicon，macOS 14 及以上）。' \
        '默认安装最新正式版，没有正式版时自动选择测试版。' \
        '  --tag <版本>       安装指定标签，如 v0.1.0-rc.1，优先于 --prerelease' \
        '  --prerelease       选择最新版本，包括测试版' \
        '  --dir <目录>       安装到指定目录（默认 /Applications，无写权限时用 ~/Applications）' \
        '  --repo <所有者/仓库>  指定可信仓库（默认 LUTHIER_GITHUB_REPO 或 penwyp/Luthier）' \
        '  --no-open          安装后不启动' \
        '  --no-quit          不退出正在运行的 Luthier' \
        '  -h, --help         显示帮助'
}

fail() { printf '错误：%s\n' "$1" >&2; exit 1; }
usage_error() { printf '错误：%s。请使用 --help 查看用法。\n' "$1" >&2; exit 2; }

# 若替换中断，先恢复旧版。恢复失败时保留备份供手动恢复。
cleanup() {
    trap - EXIT
    trap '' HUP INT TERM
    if [[ -n "$stage_dir" ]]; then
        local previous="$stage_dir/previous.app"
        if [[ -d "$previous" && "$installed" == 0 ]]; then
            if [[ -e "$target" || -L "$target" ]] || ! mv "$previous" "$target"; then
                printf '未能自动恢复，旧版保留在 %s\n' "$previous" >&2
                stage_dir=''
            fi
        fi
        if [[ -n "$stage_dir" ]]; then rm -rf -- "$stage_dir"; fi
    fi
    rm -rf -- "$work"
}

# /latest 只读跳转目标，订阅和附件则跟随 HTTPS 跳转并检查最终地址。
fetch() {
    local url="$1" output="$2" result status=0 format='%{http_code} %{url_effective}'
    local trusted='^https://(github[.]com|([a-zA-Z0-9-]+[.])+githubusercontent[.]com)(:443)?/'
    local options=(-sS)
    [[ "$url" == https://github.com/* ]] || fail '下载地址不受信任。'
    if [[ "$url" == "$releases/latest" ]]; then
        format='%{http_code} %{redirect_url}'
    else
        options+=(-L)
        if [[ "$output" == "$work/update.zip" && -t 2 ]]; then options=(-L --progress-bar); fi
    fi
    result="$(curl -q "${options[@]}" --globoff --proto '=https' --proto-redir '=https' --tlsv1.2 \
        --connect-timeout 15 --speed-limit 1 --speed-time 60 \
        -H 'User-Agent: Luthier-Installer' -o "$output" -w "$format" "$url")" || status=$?
    http_code="${result%% *}"
    case "$http_code" in
        403|429) fail "GitHub 请求受限，可能已达到速率限制（HTTP ${http_code}），请稍后重试。" ;;
    esac
    (( status == 0 )) || fail '下载失败，请检查网络连接后重试。'
    if [[ "$url" == "$releases/latest" ]]; then
        redirect_url="${result#* }"
    elif [[ ! "${result#* }" =~ $trusted ]]; then
        fail '下载重定向地址不受信任。'
    fi
}

# 每行输出标签原文和重新编码的单个 URL 路径段。
release_candidates() {
    osascript -l JavaScript - "$releases" "$1" "$2" <<'JXA'
ObjC.import('Foundation');
function run(argv) {
    const [base, mode, value] = argv;
    const prefix = base + '/tag/';
    function candidate(tag) {
        if (!tag || tag === '.' || tag === '..' || /[\x00-\x1f\x7f]/.test(tag)) return '';
        return tag + '\t' + encodeURIComponent(tag);
    }
    function fromLink(url) {
        if (!url.startsWith(prefix)) return '';
        const path = url.slice(prefix.length);
        if (/[?#]/.test(path)) return '';
        try { return candidate(decodeURIComponent(path)); } catch (_) { return ''; }
    }
    if (mode === 'tag') return candidate(value);
    if (mode === 'latest') return fromLink(value);

    const data = $.NSData.dataWithContentsOfFile(value);
    const doc = $.NSXMLDocument.alloc.initWithDataOptionsError(data, $.NSXMLNodeLoadExternalEntitiesNever, null);
    const links = doc.nodesForXPathError('/*[local-name()="feed"]/*[local-name()="entry"]/*[local-name()="link"]/@href', null);
    const tags = [];
    for (let i = 0; i < links.count && tags.length < 20; i++) {
        const pair = fromLink(ObjC.unwrap(links.objectAtIndex(i).stringValue));
        if (pair) tags.push(pair);
    }
    return tags.join('\n');
}
JXA
}

select_release() {
    local mode="$1" encoded_tag entry
    release_candidates "$mode" "$2" > "$work/candidates" || fail '无法读取版本标签。'
    while IFS=$'\t' read -r release_tag encoded_tag; do
        [[ -n "$encoded_tag" && "$encoded_tag" != "$skipped_tag" ]] || continue
        if [[ "$mode" == latest ]]; then skipped_tag="$encoded_tag"; fi
        download_base="$releases/download/$encoded_tag"
        fetch "$download_base/SHA256SUMS.txt" "$work/SHA256SUMS.txt"
        if [[ "$http_code" != 200 ]]; then
            if [[ "$mode" == atom || ( "$mode" == latest && "$http_code" == 404 ) ]]; then continue; fi
            fail "无法获取 $release_tag 的 SHA256SUMS.txt（HTTP ${http_code}）。"
        fi
        entry="$(LC_ALL=C awk '
            { sub(/\r$/, ""); file=$2; sub(/^\*/, "", file); sub(/^\.\//, "", file) }
            file ~ /^Luthier-[A-Za-z0-9._-]+-macos-arm64\.zip$/ {
                count[file]++
                if (!name && NF == 2 && length($1) == 64 && $1 !~ /[^[:xdigit:]]/) {
                    name=file; hash=tolower($1)
                }
            }
            END {
                if (name) {
                    if (count[name] != 1) exit 1
                    print name, hash
                }
            }
        ' "$work/SHA256SUMS.txt")" || fail 'SHA256SUMS.txt 中安装包的校验值重复或文件读取失败。'
        [[ -n "$entry" ]] || continue
        read -r zip_name expected <<< "$entry"
        return 0
    done < "$work/candidates"
    return 1
}

resolve_release() {
    local skipped_tag=''
    releases="https://github.com/$repo/releases"
    if [[ -n "$tag" ]]; then
        select_release tag "$tag" || fail '指定版本的 SHA256SUMS.txt 中没有有效的 Apple Silicon 安装包。'
        return
    fi
    if (( ! prerelease )); then
        fetch "$releases/latest" /dev/null
        case "$http_code" in
            301|302|303|307|308)
                case "$redirect_url" in
                    "$releases/tag/"*)
                        select_release latest "$redirect_url" && return 0 ;;
                    "$releases"|"$releases/") ;;
                    *) fail '正式版重定向地址不受信任。' ;;
                esac ;;
            404) ;;
            *) fail "无法查询正式版（HTTP ${http_code}）。" ;;
        esac
        printf '暂未发布正式版，自动切换为最新测试版…\n' >&2
    fi
    fetch "$releases.atom" "$work/releases.atom"
    [[ "$http_code" == 200 ]] || fail "无法获取版本列表（HTTP ${http_code}）。"
    select_release atom "$work/releases.atom" || fail '最近 20 个版本中未找到含有效 Apple Silicon 安装包的 SHA256SUMS.txt。'
}

verify_checksum() {
    local actual
    actual="$(shasum -a 256 < "$work/update.zip" | awk '{print tolower($1)}')"
    [[ "$actual" == "$expected" ]] || fail 'SHA-256 校验失败，安装包可能已损坏，已停止安装。'
}

is_luthier() {
    [[ -d "$1" && ! -L "$1" ]] &&
        [[ "$(plutil -extract CFBundleIdentifier raw "$1/Contents/Info.plist" 2>/dev/null)" == com.penwyp.luthier ]]
}

quit_luthier() {
    local pid deadline=$((SECONDS + 15))
    pgrep -x Luthier >/dev/null 2>&1 || return 0
    if ! osascript -e 'with timeout of 2 seconds' -e 'tell application id "com.penwyp.luthier" to quit' -e 'end timeout' 2>/dev/null; then
        while read -r pid; do kill -TERM "$pid" 2>/dev/null || true; done < <(pgrep -x Luthier)
    fi
    while pgrep -x Luthier >/dev/null 2>&1; do
        (( SECONDS < deadline )) || fail 'Luthier 仍在运行，请按 ⌘Q 退出后重试。'
        sleep 1
    done
}

repo="${LUTHIER_GITHUB_REPO:-penwyp/Luthier}"
tag='' dest_dir='' stage_dir='' installed=0 prerelease=0 no_open=0 no_quit=0
main() {
    while (( $# )); do
        case "$1" in
            -h|--help) usage; return 0 ;;
            --tag|--dir|--repo)
                [[ -n "${2:-}" && "$2" != -* ]] || usage_error "$1 缺少参数"
                case "$1" in
                    --tag) tag="$2" ;;
                    --dir) dest_dir="$2" ;;
                    --repo) repo="$2" ;;
                esac
                shift ;;
            --prerelease) prerelease=1 ;;
            --no-open) no_open=1 ;;
            --no-quit) no_quit=1 ;;
            *) usage_error "未知选项 $1" ;;
        esac
        shift
    done
    [[ "$repo" =~ ^[A-Za-z0-9-]+/[A-Za-z0-9._-]+$ && "$repo" != */. && "$repo" != */.. ]] || usage_error '仓库格式应为 owner/name'
    [[ "$tag" != . && "$tag" != .. ]] || usage_error '版本标签无效'
    [[ "$(uname -s)" == Darwin ]] || fail '仅支持 macOS。'
    [[ "$(uname -m)" == arm64 ]] || fail '仅支持 Apple Silicon（M 系列芯片）Mac。'
    local version
    version="$(sw_vers -productVersion)"
    [[ "${version%%.*}" =~ ^[0-9]+$ && "${version%%.*}" -ge 14 ]] || fail '需要 macOS 14 或更高版本。'

    work="$(mktemp -d "${TMPDIR:-/tmp}/luthier-install.XXXXXX")"
    trap cleanup EXIT
    trap 'exit 1' HUP INT TERM
    chmod 700 "$work"
    printf '正在查询 Luthier 版本…\n'
    resolve_release
    printf '正在下载 Luthier %s…\n' "$release_tag"
    fetch "$download_base/$zip_name" "$work/update.zip"
    [[ "$http_code" == 200 ]] || fail "无法下载安装包（HTTP ${http_code}）。"
    verify_checksum

    local staged="$work/extracted/Luthier.app"
    ditto -x -k "$work/update.zip" "$work/extracted" || fail '无法解压安装包。'
    is_luthier "$staged" || fail '安装包中没有有效的 Luthier.app。'
    codesign --verify --deep --strict "$staged" || fail '应用签名校验失败。'
    xattr -dr com.apple.quarantine "$staged" 2>/dev/null || true

    if [[ -z "$dest_dir" ]]; then
        if [[ -w /Applications ]]; then dest_dir=/Applications; else dest_dir="$HOME/Applications"; fi
    fi
    mkdir -p "$dest_dir" || fail "无法创建安装目录 $dest_dir"
    dest_dir="$(CDPATH='' cd -P -- "$dest_dir" && pwd -P)"
    target="$dest_dir/Luthier.app"
    if [[ -e "$target" || -L "$target" ]]; then
        is_luthier "$target" || fail "拒绝覆盖符号链接或其他应用：$target"
    fi

    stage_dir="$(mktemp -d "$dest_dir/.luthier-install.XXXXXX")"
    ditto "$staged" "$stage_dir/Luthier.app" || fail '无法将应用复制到安装目录。'
    codesign --verify --deep --strict "$stage_dir/Luthier.app" || fail '复制后签名校验失败。'

    if (( ! no_quit )); then quit_luthier; fi
    if [[ -e "$target" || -L "$target" ]]; then
        is_luthier "$target" || fail "安装目标已变化，拒绝覆盖：$target"
        mv "$target" "$stage_dir/previous.app" || fail '无法备份旧版 Luthier。'
    fi
    mv "$stage_dir/Luthier.app" "$target" || fail '安装失败，正在回退。'
    installed=1
    xattr -dr com.apple.quarantine "$target" 2>/dev/null || true
    printf '已安装 Luthier %s 到 %s\n' "$release_tag" "$target"
    if (( ! no_open )); then open "$target" || fail '已完成安装，请手动打开 Luthier。'; fi
}

main "$@" </dev/null
