# frozen_string_literal: true

require "json"

module Sigx
  module Collectors
    # 把 `termux-wifi-scaninfo` 的输出解析为归一化的观测记录。
    class WifiCollector
      WIDTH_LABELS = { 0 => "20", 1 => "40", 2 => "80", 3 => "160", 4 => "80+80" }.freeze

      def initialize(fixture: nil, timeout: 20)
        @fixture = fixture
        @timeout = timeout
      end

      # 返回哈希数组：
      #   字段：bssid ssid frequency channel channel_width security capabilities
      #   其余：rssi vendor observed_at raw
      def collect
        raw = if @fixture
                @fixture.wifi_scan
              else
                run_scan
              end
        raise TermuxError, "fixture 中没有 'wifi' 段" if raw.nil?

        parse(raw)
      end

      private

      def run_scan
        result = Command.run("termux-wifi-scaninfo", timeout: @timeout)

        if result.missing
          raise TermuxError,
                "未找到 termux-wifi-scaninfo（请 pkg install termux-api，" \
                "并安装 Termux:API 应用）"
        end
        if result.timed_out
          raise TermuxError, "termux-wifi-scaninfo 超时（#{@timeout}s）"
        end
        unless result.success?
          detail = result.stderr.to_s.strip
          detail = "退出码 #{result.status.exitstatus}" if detail.empty?
          raise TermuxError, "Wi-Fi 扫描失败：#{detail}"
        end

        JSON.parse(result.stdout)
      rescue JSON::ParserError => e
        raise TermuxError, "Wi-Fi 扫描返回的 JSON 无效：#{e.message}"
      end

      def parse(raw)
        raise TermuxError, "Wi-Fi 扫描没有返回数据" if raw.nil?
        raise TermuxError, "Wi-Fi 扫描数据不是 JSON 数组" unless raw.is_a?(Array)

        now = Time.now.utc.iso8601
        raw.filter_map do |entry|
          next unless entry.is_a?(Hash)

          bssid = entry["BSSID"] || entry["bssid"]
          next if bssid.nil? || bssid.to_s.strip.empty?

          frequency = int(entry["frequency"] || entry["freq"])
          capabilities = capabilities_text(entry["capabilities"] || entry["capability"])

          {
            bssid: bssid.to_s.downcase,
            ssid: (entry["SSID"] || entry["ssid"]).to_s,
            frequency: frequency,
            channel: frequency ? frequency_to_channel(frequency) : nil,
            channel_width: width_label(entry),
            security: security_from_capabilities(capabilities),
            capabilities: capabilities,
            rssi: int(entry["level"] || entry["rssi"] || entry["RSSI"]),
            vendor: OUI.vendor(bssid),
            observed_at: now,
            raw: entry
          }
        end
      end

      def capabilities_text(value)
        case value
        when Array then value.join
        when nil then ""
        else value.to_s
        end
      end

      def width_label(entry)
        raw_width = entry["channelWidth"] || entry["channel_width"] || entry["width"]
        case raw_width
        when Integer
          WIDTH_LABELS.fetch(raw_width, raw_width.to_s)
        when nil
          nil
        else
          raw_width.to_s.gsub(/mhz/i, "").strip
        end
      end

      def security_from_capabilities(capabilities)
        text = capabilities.to_s.upcase
        return "open" if text.strip.empty? || text.strip == "[]"
        return "wpa3" if text.include?("SAE") || text.include?("WPA3")
        return "owe" if text.include?("OWE")
        return "wpa2" if text.include?("WPA2") || text.include?("RSN")
        return "wpa" if text.include?("[WPA]") || text.include?("WPA-")
        return "wep" if text.include?("WEP")
        return "open" if text.include?("[ESS]")

        "unknown"
      end

      def frequency_to_channel(frequency)
        case frequency
        when 2_412..2_484
          frequency == 2_484 ? 14 : (frequency - 2_407) / 5
        when 4_910..4_990
          (frequency - 4_000) / 5
        when 5_000..5_900
          (frequency - 5_000) / 5
        when 5_955..7_115
          (frequency - 5_950) / 5
        else
          nil
        end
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
