# frozen_string_literal: true

require "json"

module Sigx
  module Collectors
    # 解析 `termux-wifi-connectioninfo`，并从 /proc/net/route 读取默认网关，
    # 让出口检测知道该探测哪里。
    class ConnectionCollector
      ROUTE_FILE = "/proc/net/route"

      def initialize(fixture: nil, timeout: 15)
        @fixture = fixture
        @timeout = timeout
      end

      # 设备未连接 Wi-Fi 时返回 nil。
      def collect
        raw = if @fixture
                @fixture.connection
              else
                run_connection_info
              end
        return nil if raw.nil?

        parse(raw)
      end

      private

      def run_connection_info
        result = Command.run("termux-wifi-connectioninfo", timeout: @timeout)

        if result.missing
          raise TermuxError,
                "未找到 termux-wifi-connectioninfo（请 pkg install termux-api，" \
                "并安装 Termux:API 应用）"
        end
        if result.timed_out
          raise TermuxError, "termux-wifi-connectioninfo 超时（#{@timeout}s）"
        end
        unless result.success?
          detail = result.stderr.to_s.strip
          detail = "退出码 #{result.status.exitstatus}" if detail.empty?
          raise TermuxError, "连接信息获取失败：#{detail}"
        end

        JSON.parse(result.stdout)
      rescue JSON::ParserError => e
        raise TermuxError, "连接信息返回的 JSON 无效：#{e.message}"
      end

      def parse(raw)
        return nil unless raw.is_a?(Hash)

        ip = raw["ip"].to_s
        {
          ssid: (raw["ssid"] || raw["SSID"]).to_s,
          bssid: (raw["bssid"] || raw["BSSID"]).to_s.downcase,
          ip: ip.empty? ? nil : ip,
          gateway: raw["gateway"] || raw["router_ip"] || gateway_from_route,
          frequency: int(raw["frequency"]),
          link_speed: int(raw["link_speed"] || raw["linkSpeed"]),
          signal: int(raw["signal"] || raw["rssi"]),
          supplicant_state: raw["supplicant_state"].to_s,
          observed_at: Time.now.utc.iso8601
        }
      end

      # /proc/net/route 里的默认网关是小端十六进制。
      def gateway_from_route
        return nil unless File.readable?(ROUTE_FILE)

        File.readlines(ROUTE_FILE).each do |line|
          columns = line.split
          next if columns.size < 3 || columns[0] == "Iface"
          next unless columns[1] == "00000000"

          octets = columns[2].scan(/../).map { |pair| pair.to_i(16) }
          next unless octets.size == 4

          return octets.reverse.join(".")
        end
        nil
      rescue SystemCallError, IOError
        nil
      end

      def int(value)
        case value
        when Integer then value
        when Float then value.to_i
        when String then value.match?(/\A-?\d+\z/) ? value.to_i : nil
        end
      end
    end
  end
end
