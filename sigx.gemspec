# frozen_string_literal: true

require_relative "lib/sigx/version"

Gem::Specification.new do |spec|
  spec.name          = "sigx"
  spec.version       = Sigx::VERSION
  spec.authors       = ["sigx 贡献者"]
  spec.email         = ["sigx@users.noreply.github.com"]

  spec.summary       = "面向 Termux 的无线与网络侦察工具"
  spec.description   = "为 Android 上的 Termux 打造的模块化 Wi-Fi、蜂窝与局域网侦察 CLI。" \
                       "通过 termux-api 采集、用户态 TCP 扫描、SQLite 持久化，并用异常引擎" \
                       "标记邪恶双胞胎、制式降级与强制门户。所有采集器都支持 --fixture JSON " \
                       "模拟数据，可完全离线运行。"
  spec.homepage      = "https://rubygems.org/gems/sigx"
  spec.license       = "MIT"
  spec.required_ruby_version = ">= 3.0"

  spec.files = Dir["lib/**/*.rb", "bin/sigx", "spec/fixtures/*.json", "README.md",
                   "LICENSE.txt", "Gemfile", "sigx.gemspec"]
  spec.bindir        = "bin"
  spec.executables   = ["sigx"]
  spec.require_paths = ["lib"]
  spec.metadata["rubygems_mfa_required"] = "true"

  spec.add_dependency "csv", "~> 3.1"
  spec.add_dependency "pastel",   "~> 0.8"
  spec.add_dependency "sqlite3",  ">= 1.6"
  spec.add_dependency "thor",     "~> 1.3"
  spec.add_dependency "tty-table", "~> 0.12"
end
