export CLANG_MODULE_CACHE_PATH := $(CURDIR)/.build/cache
SWIFTPM := --disable-sandbox --cache-path .build/spm-cache \
           --config-path .build/spm-config --security-path .build/spm-security
KBCTL := swift run $(SWIFTPM) kbctl

.PHONY: build test check templates verify demo bundle clean help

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
	  'make clean              清理 SwiftPM 构建产物'
