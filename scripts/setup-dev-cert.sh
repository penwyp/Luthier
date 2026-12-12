#!/usr/bin/env bash
set -euo pipefail

if [[ $# -gt 1 || ( $# -eq 1 && $1 != --open ) ]]; then
    printf '用法：%s [--open]\n' "$0" >&2
    exit 2
fi

if security find-identity -v -p codesigning | grep -F '"Luthier Local Dev"' >/dev/null; then
    printf '已找到 Luthier Local Dev，运行 ./scripts/bundle.sh 即可使用。\n'
else
    cat <<'GUIDE'
未找到有效的 Luthier Local Dev 代码签名身份。
1. 用聚焦搜索打开「钥匙串访问」，也可运行 ./scripts/setup-dev-cert.sh --open。
2. 激活「钥匙串访问」窗口。看屏幕最上方、苹果标志右侧的系统菜单栏，点
   「钥匙串访问」→「证书助理」→「创建证书…」。这个入口不在窗口内的标签页中。
3. 名称填 Luthier Local Dev，身份类型选「自签名根证书」，证书类型选「代码签名」。
   点击「创建」，将证书保存在「登录」钥匙串。
4. 在左侧栏选「登录」，再选「我的证书」。展开 Luthier Local Dev，确认下方有私钥。
5. 重新运行 ./scripts/setup-dev-cert.sh 检查，确认有效后再运行 ./scripts/bundle.sh。
也可以设置 LUTHIER_SIGN_IDENTITY 指向已有的有效签名身份。
GUIDE
    if [[ ${1:-} == --open ]]; then
        open -b com.apple.keychainaccess
    fi
fi
