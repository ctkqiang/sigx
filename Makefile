BUNDLE  ?= bundle
RUBY    ?= ruby
SIGX     = $(BUNDLE) exec bin/sigx
FIXTURE ?= spec/fixtures/scan_bundle.json
TARGET  ?= 192.168.1.0/24
FORMAT  ?= geojson
OUTPUT  ?= sigx-export
INTERVAL ?= 10
VERSION := $(shell $(RUBY) -Ilib -r sigx/version -e 'print Sigx::VERSION')

.PHONY: all check install syntax test run tui tui-live scan live watch probe alerts export gem-build gem-install gem-release build clean help

all: check

check: syntax test

install:
	$(BUNDLE) install

syntax:
	@for f in $$(find lib -name '*.rb') bin/sigx sigx.gemspec Gemfile Rakefile; do \
		$(RUBY) -c $$f >/dev/null || exit 1; \
	done
	@echo "syntax OK"

test:
	$(BUNDLE) exec rake test

run: tui

tui:
	$(SIGX) tui --fixture $(FIXTURE) --location --lan --interval $(INTERVAL)

tui-live:
	$(SIGX) tui --location --lan --interval $(INTERVAL)

scan:
	$(SIGX) scan --fixture $(FIXTURE) --location --lan

live:
	$(SIGX) scan --location --lan

watch:
	$(SIGX) watch --interval $(INTERVAL) --fixture $(FIXTURE)

probe:
	$(SIGX) probe $(TARGET)

alerts:
	$(SIGX) alerts

export:
	$(SIGX) export --format $(FORMAT) -o $(OUTPUT)

gem-build:
	$(BUNDLE) exec rake build

gem-install: gem-build
	gem install pkg/sigx-$(VERSION).gem --no-document

gem-release: gem-build
	gem push pkg/sigx-$(VERSION).gem

build:
	gem build sigx.gemspec

clean:
	rm -rf sigx-export pkg tmp *.gem

help:
	@echo "make install   安装依赖（bundle install）"
	@echo "make check     语法检查 + 测试"
	@echo "make test      只跑测试"
	@echo "make run       用 fixture 启动全屏 TUI（FIXTURE=$(FIXTURE)）"
	@echo "make tui       等同 make run"
	@echo "make tui-live  用真实 Termux 采集启动 TUI"
	@echo "make scan      离线单轮扫描（FIXTURE=$(FIXTURE)）"
	@echo "make live      真实 Termux 单轮扫描（含定位与内网探测）"
	@echo "make watch     对 fixture 持续轮询（INTERVAL=$(INTERVAL)）"
	@echo "make probe     TCP 扫描（TARGET=$(TARGET)）"
	@echo "make alerts    打印已记录的异常"
	@echo "make export    导出数据（FORMAT=$(FORMAT)，OUTPUT=$(OUTPUT)）"
	@echo "make gem-build 构建 gem 到 pkg/"
	@echo "make gem-install 构建并安装到本机 RubyGems"
	@echo "make gem-release 构建并推送到 RubyGems（需要凭据）"
	@echo "make build     构建 gem 到当前目录"
	@echo "make clean     清理生成文件"
