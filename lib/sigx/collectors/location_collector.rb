# frozen_string_literal: true

require "json"

module Sigx
  module Collectors
    # 封装 `termux-location`。室内 GPS 经常锁不上，因此拿不到定位时
    # 返回 nil 而不是抛异常。
    class LocationCollector
      PROVIDERS = %w[gps network].freeze

      def initialize(fixture: nil, timeout: 12)
        @fixture = fixture
        @timeout = timeout
      end

      # 返回 { lat:, lon:, accuracy:, provider:, observed_at: } 或 nil。
      def collect
        raw = if @fixture
                @fixture.location
              else
                run_location
              end
        return nil if raw.nil?

        parse(raw)
      end

      private

      def run_location
        errors = []

        PROVIDERS.each do |provider|
          result = Command.run("termux-location", "-p", provider, "-r", "once",
                               timeout: @timeout)
          if result.missing
            raise TermuxError,
                  "未找到 termux-location（请 pkg install termux-api，" \
                  "并安装 Termux:API 应用）"
          end
          if result.timed_out
            errors << "#{provider}：超时"
            next
          end
          unless result.success?
            detail = result.stderr.to_s.strip
            detail = "退出码 #{result.status.exitstatus}" if detail.empty?
            errors << "#{provider}：#{detail}"
            next
          end

          begin
            data = JSON.parse(result.stdout)
            return data if data.is_a?(Hash)
          rescue JSON::ParserError => e
            errors << "#{provider}：JSON 无效（#{e.message}）"
          end
        end

        raise TermuxError,
              "未取得定位（#{errors.join('；')}）— 请检查 Termux:API 的定位权限，" \
              "或到室外等待 GPS 锁定"
      end

      def parse(raw)
        return nil unless raw.is_a?(Hash)

        lat = float(raw["latitude"] || raw["lat"])
        lon = float(raw["longitude"] || raw["lon"] || raw["lng"])
        return nil if lat.nil? || lon.nil?

        {
          lat: lat,
          lon: lon,
          accuracy: float(raw["accuracy"]),
          provider: raw["provider"].to_s,
          observed_at: raw["time"] ? Time.at(raw["time"].to_i).utc.iso8601 : Time.now.utc.iso8601
        }
      end

      def float(value)
        case value
        when Numeric then value.to_f
        when String then value.match?(/\A-?\d+(\.\d+)?\z/) ? value.to_f : nil
        end
      end
    end
  end
end
