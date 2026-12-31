# SwiftUI @Entry requires the macro plugins shipped with full Xcode.
ifeq ($(shell xcode-select -p),/Library/Developer/CommandLineTools)
ifneq ($(wildcard /Applications/Xcode.app/Contents/Developer),)
export DEVELOPER_DIR ?= /Applications/Xcode.app/Contents/Developer
endif
endif

export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/cache
SWIFTPM := --disable-sandbox --cache-path .build/spm-cache \
           --config-path .build/spm-config --security-path .build/spm-security
KBCTL := swift run $(SWIFTPM) kbctl

.PHONY: build test check templates verify demo bundle dmg dist-release release clean help check-permission reset-permission permission permissions cert probe-bt

build:
	swift build $(SWIFTPM)

test:
	swift test $(SWIFTPM) -Xswiftc -warnings-as-errors $(if $(FILTER),--filter "$(FILTER)")

check: test templates verify

templates:
	$(KBCTL) templates

verify:
	$(KBCTL) verify-policy --all

demo:
	swift run $(SWIFTPM) LuthierApp --demo

bundle:
	./scripts/bundle.sh

dmg: bundle
	./scripts/create-dmg.sh

dist-release: bundle
	./scripts/create-dmg.sh --with-release-assets

release: export LUTHIER_APP := /Applications/Luthier.app
release: bundle
	@swift scripts/install.swift "$(LUTHIER_APP)"
	@codesign --verify --deep --strict "$(LUTHIER_APP)"
	@$(MAKE) reset-permission
	@$(MAKE) permission
	@rm -rf -- dist/Luthier.app

check-permission:
	@./scripts/permission.sh check

reset-permission:
	@./scripts/permission.sh reset

permission:
	@./scripts/permission.sh settings

permissions: permission

cert:
	@./scripts/setup-dev-cert.sh --open

probe-bt:
	@reports="$$($(KBCTL) probe)" && printf '%s\n' "$$reports" | awk '/^0B05:1CF2 / {print; found=1} END {if (!found) print "未检测到 Azoth Extreme SE 蓝牙接口，请确认连接后再试。"}'

clean:
	swift package clean

help:
	@printf '%s\n' \
	  'make / make build       编译 Debug 版 LuthierApp 和 kbctl' \
	  'make test               运行测试，将编译警告视为错误' \
	  'make test FILTER=名称   按测试名筛选' \
	  'make check              依次执行 test、templates、verify' \
	  'make templates          列出并校验键盘模板' \
	  'make verify             执行驱动策略自检' \
	  'make demo               启动演示模式' \
	  'make bundle             打包签名并替换 dist/Luthier.app' \
	  'make dmg                打包并生成 Apple Silicon 安装镜像' \
	  'make dist-release       生成 DMG、更新 ZIP 和 SHA256SUMS.txt' \
	  'make release            打包、退出旧版、安装到 /Applications，重置权限并打开设置，成功后清理 dist/Luthier.app' \
	  'make check-permission   核对签名身份和当前包的系统权限' \
	  'make reset-permission   仅重置 Luthier 辅助功能和输入监控授权' \
	  'make permission         打开输入监控和辅助功能两个窗口（也可用 make permissions）' \
	  'make cert               检查本地签名身份，缺失时打开钥匙串并显示指引' \
	  'make probe-bt           只读列出 Azoth Extreme SE 蓝牙 HID 接口' \
	  'make clean              清理 SwiftPM 构建产物'
