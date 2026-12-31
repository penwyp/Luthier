#!/usr/bin/env bash
set -euo pipefail
cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.."
app="${LUTHIER_APP:-dist/Luthier.app}"
if [[ -z "${LUTHIER_APP:-}" && ! -e "$app" && -d /Applications/Luthier.app ]]; then
    app=/Applications/Luthier.app
fi
bundle_id=com.penwyp.luthier
case "${1:-}" in
    reset)
        if pgrep -x Luthier >/dev/null; then
            echo '请用 ⌘Q 退出 Luthier 后再执行 make reset-permission。' >&2
            exit 1
        fi
        for service in Accessibility ListenEvent; do
            tccutil reset "$service" "$bundle_id"
        done
        echo "已重置 Luthier 的辅助功能与输入监控。用 make permission 打开设置，重新添加 $app 后重启。"
        exit 0 ;;
    settings)
        swift scripts/open-permissions.swift
        echo "请在「输入监控」和「辅助功能」（部分系统显示为「设备控制和数据访问」）中检查 ${app}，授权后重新打开应用。"
        exit 0 ;;
    check) ;;
    *) echo '用法：permission.sh check|reset|settings' >&2; exit 2 ;;
esac

if [[ ! -d "$app" ]] || ! codesign --verify --deep --strict "$app" ||
   [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" != "$bundle_id" ]]; then
    echo '应用缺失、签名损坏或标识不匹配，请运行 make bundle。' >&2
    exit 1
fi
tmp=$(mktemp -d)
trap 'rm -rf -- "$tmp"' EXIT
status=0
identity=${LUTHIER_SIGN_IDENTITY:-Luthier Local Dev}
if codesign -dv "$app" 2>&1 | grep -F 'Signature=adhoc' >/dev/null; then
    echo '当前为临时签名，重新打包后旧授权可能失效。请运行 make cert，再用 make bundle 重新打包。'
    status=1
else
    codesign -d --extract-certificates "$tmp/cert" "$app"
    fingerprint=$(shasum -a 1 "$tmp/cert0" | awk '{print toupper($1)}')
    if security find-identity -v -p codesigning | awk -v hash="$fingerprint" -v name="$identity" '
        $2 == hash && (toupper(name) == hash || index($0, "\"" name "\"")) { found=1 }
        END { exit !found }'; then
        echo "签名证书与钥匙串身份一致：$identity"
    else
        echo "签名证书与预期身份 $identity 不匹配或身份已失效。请检查 LUTHIER_SIGN_IDENTITY，运行 make cert 和 make bundle。"
        status=1
    fi
fi
if [[ $(plutil -extract LuthierPermissionProbe raw "$app/Contents/Info.plist" 2>/dev/null || true) != true ]]; then
    echo '此版本不支持应用内自检，请运行 make bundle。'
    exit 1
fi
# Use Launch Services so the packaged app checks its own permissions.
# The probe can exit before open -W has registered its process watcher.
touch "$tmp/result"
open -n -g --stdout "$tmp/result" "$app" --args --check-permissions
for ((attempt = 0; attempt < 100; attempt++)); do
    if IFS= read -r result < "$tmp/result"; then break; fi
    sleep 0.1
done
if [[ -z "$result" ]]; then
    echo '未收到 Luthier 的权限检查结果，请重试 make check-permission。' >&2
    exit 1
fi
echo "当前包权限（辅助功能、输入监控、发送事件）：$result"
if [[ "$result" != 'Accessibility=true ListenEvent=true PostEvent=true' ]]; then
    echo '如需 Mac 键位增强，请用 make permission 检查授权。若系统已勾选但检查仍失败，退出应用后执行 make reset-permission，重新授权并重启。'
    status=1
fi
exit "$status"
