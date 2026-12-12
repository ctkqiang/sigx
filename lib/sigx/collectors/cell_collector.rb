# frozen_string_literal: true

require "json"

module Sigx
  module Collectors
    # 把 `termux-telephony-cellinfo` 的输出解析为归一化记录。
    class CellCollector
      RADIO_ALIASES = {
        "NR" => "NR", "NR5G" => "NR", "5G" => "NR", "NR_NSA" => "NR", "NR_SA" => "NR",
        "LTE" => "LTE", "4G" => "LTE", "EUTRA" => "LTE", "LTE_CA" => "LTE",
        "WCDMA" => "WCDMA", "UMTS" => "WCDMA", "3G" => "WCDMA",
        "TD_SCDMA" => "WCDMA", "TDSCDMA" => "WCDMA",
        "GSM" => "GSM", "GPRS" => "GSM", "EDGE" => "GSM", "2G" => "GSM",
        "CDMA" => "CDMA", "CDMA2000" => "CDMA", "1XRTT" => "CDMA", "1xRTT" => "CDMA"
      }.freeze

      GENERATIONS = { "NR" => 5, "LTE" => 4, "WCDMA" => 3, "GSM" => 2, "CDMA" => 2 }.freeze

      def initialize(fixture: nil, timeout: 20)
        @fixture = fixture
        @timeout = timeout
      end

      def collect
        raw = if @fixture
                @fixture.cell_info
              else
                run_cell_info
              end
        raise TermuxError, "fixture 中没有 'cells' 段" if raw.nil?

        parse(raw)
      end

      private

      def run_cell_info
        result = Command.run("termux-telephony-cellinfo", timeout: @timeout)

        if result.missing
          raise TermuxError,
                "未找到 termux-telephony-cellinfo（请 pkg install termux-api，" \
                "并安装 Termux:API 应用）"
        end
        if result.timed_out
          raise TermuxError, "termux-telephony-cellinfo 超时（#{@timeout}s）"
        end
        unless result.success?
          detail = result.stderr.to_s.strip
          detail = "退出码 #{result.status.exitstatus}" if detail.empty?
          raise TermuxError, "基站信息获取失败：#{detail}"
        end

        JSON.parse(result.stdout)
      rescue JSON::ParserError => e
        raise TermuxError, "基站信息返回的 JSON 无效：#{e.message}"
      end

      def parse(raw)
        raise TermuxError, "基站信息没有返回数据" if raw.nil?

        entries = raw.is_a?(Hash) ? [raw] : raw
        raise TermuxError, "基站信息数据不是 JSON 数组" unless entries.is_a?(Array)

        now = Time.now.utc.iso8601
        entries.filter_map do |entry|
          next unless entry.is_a?(Hash)

          radio = normalize_radio(entry)
          next if radio.nil?

          {
            radio: radio,
            generation: GENERATIONS[radio],
            mcc: text(entry["mcc"] || entry["MCC"]),
            mnc: text(entry["mnc"] || entry["MNC"]),
            cid: text(entry["cid"] || entry["ci"] || entry["cellId"] || entry["nci"]),
            tac: text(entry["tac"] || entry["trackingAreaCode"] || entry["lac"]),
            lac: text(entry["lac"] || entry["trackingAreaCode"]),
            psc: text(entry["psc"] || entry["primaryScramblingCode"]),
            signal_strength: int(entry["signalStrength"] || entry["dbm"] || entry["asu"]),
            rsrp: int(entry["rsrp"] || entry["RSRP"]),
            rsrq: int(entry["rsrq"] || entry["RSRQ"]),
            rssnr: int(entry["rssnr"] || entry["RSSNR"]),
            registered: truthy(entry["registered"] || entry["serving"]),
            serving: truthy(entry["serving"] || entry["registered"]),
            identity: text(entry["identity"] || entry["operator"] || entry["network"]),
            observed_at: now,
            raw: entry
          }
        end
      end

      def normalize_radio(entry)
        candidate = entry["type"] || entry["radio"] || entry["rat"] ||
                    entry["networkType"] || entry["technology"]
        return nil if candidate.nil?

        RADIO_ALIASES.fetch(candidate.to_s.upcase, candidate.to_s.upcase)
      end

      def text(value)
        value.nil? ? nil : value.to_s
      end

      def int(value)
        case value
        when Integer then value
        when Float then value.to_i
        when String then value.match?(/\A-?\d+\z/) ? value.to_i : nil
        end
      end

      def truthy(value)
        case value
        when true, 1 then true
        when false, 0, nil then false
        else value.to_s.downcase == "true"
        end
      end
    end
  end
end
