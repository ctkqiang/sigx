# frozen_string_literal: true

require "json"

module Sigx
  # 加载 JSON fixture 包，让所有采集器无需 Termux 也能运行。
  #
  # fixture 可以是包含以下任一字段的哈希：
  #   wifi / wifi_scan   - termux-wifi-scaninfo 负载
  #   cells / cell_info  - termux-telephony-cellinfo 负载
  #   connection         - termux-wifi-connectioninfo 负载
  #   location           - termux-location 负载
  #   lan                - { "hosts": [...] } 预置探测结果
  #   egress             - 预置的强制门户 / 出口检测结果
  #
  # 也可以是裸 JSON 数组，由调用的采集器自行解释。
  class Fixture
    def self.load(path)
      raise FixtureError, "fixture 不存在：#{path}" unless File.file?(path)

      data = JSON.parse(File.read(path))
      new(data, path)
    rescue JSON::ParserError => e
      raise FixtureError, "fixture JSON 无效（#{path}）：#{e.message}"
    end

    attr_reader :path

    def initialize(data, path = nil)
      @data = data
      @path = path
    end

    def wifi_scan
      section("wifi") || section("wifi_scan") || (@data if @data.is_a?(Array))
    end

    def cell_info
      section("cells") || section("cell_info") || section("cellular") || (@data if @data.is_a?(Array))
    end

    def connection
      section("connection") || section("wifi_connection")
    end

    def location
      section("location")
    end

    def egress
      section("egress")
    end

    def lan_hosts
      lan = section("lan")
      return lan["hosts"] if lan.is_a?(Hash)
      return lan if lan.is_a?(Array)

      section("lan_hosts")
    end

    private

    def section(key)
      @data.is_a?(Hash) ? @data[key] : nil
    end
  end
end
