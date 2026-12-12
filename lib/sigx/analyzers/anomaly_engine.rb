# frozen_string_literal: true

require "json"
require "set"
require "time"

module Sigx
  module Analyzers
    # 启发式异常引擎：把本轮观测与 SQLite 中的历史基线对比，产出异常记录。
    class AnomalyEngine
      # 同一 BSSID 相邻两次观测的 RSSI 差值（dB）达到该值即视为
      # 异常跳变。
      RSSI_JUMP_THRESHOLD = 25

      # 蜂窝制式降级回看的时间窗口。
      CELL_BASELINE_WINDOW = 7 * 24 * 3600

      # 相同告警在该秒数内不再重复写入。
      DEDUPE_WINDOW = 6 * 3600

      def initialize(db)
        @db = db
      end

      # wifi_rows：WifiCollector 归一化后的记录。
      # before：本批采集开始前的 ISO8601 时间戳，
      #         这样当前批次不会把自己当成历史基线。
      def analyze_wifi(wifi_rows, location: nil, before: nil)
        return [] if wifi_rows.empty?

        anomalies = []
        anomalies.concat(evil_twin_checks(wifi_rows, location, before))
        anomalies.concat(security_downgrade_checks(wifi_rows, location, before))
        anomalies.concat(rssi_jump_checks(wifi_rows, location, before))
        anomalies
      end

      def analyze_cell(cell_rows, location: nil, before: nil)
        return [] if cell_rows.empty?

        anomalies = []
        anomalies.concat(generation_downgrade_checks(cell_rows, location, before))
        anomalies.concat(unknown_cell_id_checks(cell_rows, location, before))
        anomalies.concat(unregistered_tower_checks(cell_rows, location, before))
        anomalies
      end

      # egress：LanProbe#check_egress 返回的检测结果。
      def analyze_egress(egress, location: nil)
        return [] if egress.nil? || egress.empty?

        egress.filter_map do |check|
          name = check["name"] || check[:name]
          ok = check.key?("ok") ? check["ok"] : check[:ok]
          next if ok.nil? || ok == true

          severity = check["severity"] || check[:severity] || "medium"
          detail = check["detail"] || check[:detail] || "检查失败"

          anomaly(
            kind: "network",
            severity: severity,
            title: detail,
            detail: { "check" => name, "detail" => detail },
            location: location
          )
        end
      end

      # 写入与近期告警不重复的异常记录。
      def persist(anomalies)
        written = []
        anomalies.each do |anomaly|
          next if duplicate?(anomaly)

          @db.insert_anomaly(anomaly)
          written << anomaly
        end
        written
      end

      private

      def evil_twin_checks(rows, location, before)
        anomalies = []
        rows.group_by { |r| r[:ssid] }.each do |ssid, group|
          next if ssid.nil? || ssid.empty?

          # 同一 SSID 既有开放 BSSID 又有加密 BSSID：
          # 典型的邪恶双胞胎特征。
          securities = group.map { |r| r[:security] }
          if securities.include?("open") && (securities - ["open"]).any?
            anomalies << anomaly(
              kind: "wifi", severity: "high",
              title: "疑似邪恶双胞胎：开放网络 '#{ssid}' 与已加密 BSSID 同时存在",
              detail: {
                "ssid" => ssid,
                "bssids" => group.map { |r| [r[:bssid], r[:security]] }.to_h,
                "pattern" => "open_and_secured_same_ssid"
              },
              location: location
            )
          end

          history = @db.wifi_history(ssids: [ssid], before: before)
          next if history.empty?

          known_bssids = history.map { |h| h["bssid"] }.uniq
          known_identities = history.map { |h| OUI.identity(h["bssid"]) }.to_set
          had_global = history.any? { |h| !OUI.locally_administered?(h["bssid"]) }

          group.each do |row|
            bssid = row[:bssid]
            next if known_bssids.include?(bssid)

            if had_global && OUI.locally_administered?(bssid)
              anomalies << anomaly(
                kind: "wifi", severity: "medium",
                title: "已知 SSID '#{ssid}' 下出现本地管理地址 #{bssid}",
                detail: {
                  "ssid" => ssid, "bssid" => bssid,
                  "known_bssids" => known_bssids.take(5),
                  "pattern" => "randomized_bssid_on_known_ssid"
                },
                location: location
              )
              next
            end

            next if known_identities.include?(OUI.identity(bssid))

            anomalies << anomaly(
              kind: "wifi", severity: "medium",
              title: "已知 SSID '#{ssid}' 下出现新厂商 BSSID #{bssid}（#{row[:vendor] || '未知'}）",
              detail: {
                "ssid" => ssid, "bssid" => bssid, "vendor" => row[:vendor],
                "known_vendors" => history.map { |h| h["vendor"] }.compact.uniq.take(5),
                "pattern" => "new_bssid_oui_for_known_ssid"
              },
              location: location
            )
          end
        end
        anomalies
      end

      def security_downgrade_checks(rows, location, before)
        anomalies = []
        rows.each do |row|
          next unless row[:security] == "open"

          history = @db.wifi_history(bssids: [row[:bssid]], before: before, limit: 20)
          secured = history.find { |h| h["security"] && h["security"] != "open" }
          next if secured.nil?

          anomalies << anomaly(
            kind: "wifi", severity: "high",
            title: "加密降级：#{row[:bssid]}（#{row[:ssid]}）当前 #{row[:security]}，" \
                   "原为 #{secured['security']}",
            detail: {
              "bssid" => row[:bssid], "ssid" => row[:ssid],
              "previous_security" => secured["security"],
              "current_security" => row[:security],
              "pattern" => "security_downgrade"
            },
            location: location
          )
        end
        anomalies
      end

      def rssi_jump_checks(rows, location, before)
        anomalies = []
        rows.each do |row|
          next if row[:rssi].nil?

          history = @db.wifi_history(bssids: [row[:bssid]], before: before, limit: 20)
          previous = history.find { |h| !h["rssi"].nil? }
          next if previous.nil?

          delta = row[:rssi] - previous["rssi"]
          next if delta.abs < RSSI_JUMP_THRESHOLD

          direction = delta.positive? ? "增强" : "减弱"
          anomalies << anomaly(
            kind: "wifi", severity: "low",
            title: "#{row[:bssid]} 信号异常跳变：#{previous['rssi']} → #{row[:rssi]} dBm" \
                   "（#{delta.abs} dB #{direction}）",
            detail: {
              "bssid" => row[:bssid], "ssid" => row[:ssid],
              "previous_rssi" => previous["rssi"], "current_rssi" => row[:rssi],
              "delta_db" => delta,
              "pattern" => "rssi_jump"
            },
            location: location
          )
        end
        anomalies
      end

      def generation_downgrade_checks(rows, location, before)
        since = (Time.now.utc - CELL_BASELINE_WINDOW).iso8601
        history = @db.cell_history(before: before, since: since, limit: 1000)
        baseline = history.select { |h| h["registered"] == 1 && h["generation"] }
                          .map { |h| h["generation"] }
                          .max
        return [] if baseline.nil? || baseline < 4

        anomalies = []
        rows.select { |r| r[:registered] && r[:generation] }.each do |row|
          next if row[:generation] >= baseline

          if row[:generation] <= 2
            anomalies << anomaly(
              kind: "cell", severity: "high",
              title: "制式降级：基线为 LTE/5G，当前 #{row[:radio]}" \
                     "（#{row[:mcc]}#{row[:mnc]} cid #{row[:cid]}）",
              detail: {
                "baseline_generation" => baseline, "current_radio" => row[:radio],
                "current_generation" => row[:generation], "cid" => row[:cid],
                "mcc" => row[:mcc], "mnc" => row[:mnc],
                "pattern" => "downgrade_to_2g"
              },
              location: location
            )
          elsif row[:generation] == 3
            anomalies << anomaly(
              kind: "cell", severity: "medium",
              title: "制式降级：基线为 LTE/5G，当前 #{row[:radio]}" \
                     "（cid #{row[:cid]}）",
              detail: {
                "baseline_generation" => baseline, "current_radio" => row[:radio],
                "current_generation" => row[:generation], "cid" => row[:cid],
                "pattern" => "downgrade_to_3g"
              },
              location: location
            )
          end
        end
        anomalies
      end

      def unknown_cell_id_checks(rows, location, before)
        history = @db.cell_history(before: before, limit: 1000)
        known = Hash.new { |hash, key| hash[key] = Set.new }
        history.each do |h|
          zone = h["tac"] || h["lac"]
          known[zone] << h["cid"] if zone && h["cid"]
        end

        anomalies = []
        rows.each do |row|
          zone = row[:tac] || row[:lac]
          next if zone.nil? || zone.empty? || row[:cid].nil?
          next if known[zone].empty? || known[zone].include?(row[:cid])

          known_cids = known[zone].to_a.take(4)
          anomalies << anomaly(
            kind: "cell", severity: row[:registered] ? "medium" : "low",
            title: "熟悉的跟踪区 #{zone} 中出现未知小区 #{row[:cid]} " \
                   "（已知：#{known_cids.join('、')}）",
            detail: {
              "cid" => row[:cid], "tac" => row[:tac], "lac" => row[:lac],
              "known_cids" => known_cids, "registered" => row[:registered],
              "pattern" => "unknown_cell_id_in_familiar_zone"
            },
            location: location
          )
        end
        anomalies
      end

      def unregistered_tower_checks(rows, location, _before)
        anomalies = []

        visible = rows.select { |r| r[:signal_strength] || r[:rsrp] }
        if visible.any? && visible.none? { |r| r[:registered] }
          anomalies << anomaly(
            kind: "cell", severity: "medium",
            title: "可见 #{visible.size} 个基站但无已注册服务小区" \
                   "（疑似伪基站）",
            detail: {
              "visible_towers" => visible.map { |r| [r[:cid], r[:radio]] }.to_h,
              "pattern" => "no_serving_cell"
            },
            location: location
          )
        end

        rows.each do |row|
          next if row[:registered]

          signal = row[:signal_strength] || row[:rsrp]
          next if signal.nil? || signal < -85

          anomalies << anomaly(
            kind: "cell", severity: "medium",
            title: "强信号未注册基站 #{row[:cid] || '未知'} " \
                   "（#{row[:radio]}，#{signal} dBm，#{row[:mcc]}#{row[:mnc]}）",
            detail: {
              "cid" => row[:cid], "radio" => row[:radio], "signal" => signal,
              "mcc" => row[:mcc], "mnc" => row[:mnc],
              "pattern" => "strong_unregistered_tower"
            },
            location: location
          )
        end
        anomalies
      end

      def anomaly(kind:, severity:, title:, detail:, location: nil)
        {
          observed_at: Time.now.utc.iso8601,
          kind: kind,
          severity: severity,
          title: title,
          detail: detail,
          lat: location.is_a?(Hash) ? (location[:lat] || location["lat"]) : nil,
          lon: location.is_a?(Hash) ? (location[:lon] || location["lon"]) : nil
        }
      end

      def duplicate?(anomaly)
        @db.recent_anomaly?(
          kind: anomaly[:kind],
          title: anomaly[:title],
          since: (Time.now.utc - DEDUPE_WINDOW).iso8601
        )
      end
    end
  end
end
