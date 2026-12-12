#!/usr/bin/env bash
set -euo pipefail

if security find-identity -v -p codesigning | grep -F '"Luthier Local Dev"' >/dev/null; then
    printf '已找到 Luthier Local Dev，运行 ./scripts/bundle.sh 即可使用。\n'
else
    cat <<'GUIDE'
在「钥匙串访问」的「证书助理」中选择「创建证书」。
名称填 Luthier Local Dev，身份类型选「自签名根证书」，证书类型选「代码签名」。
保存在登录钥匙串，确认该证书可用于代码签名，再运行此脚本检查。
也可以设置 LUTHIER_SIGN_IDENTITY 指向已有的有效签名身份。
GUIDE
fi
