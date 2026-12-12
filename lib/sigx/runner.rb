# frozen_string_literal: true

require "ipaddr"

module Sigx
  # 执行一轮完整侦察：采集观测、运行异常引擎、写入数据库，
  # 并返回 CLI 与 TUI 共用的结果负载。
  class Runner
    attr_reader :db, :fixture

    def initialize(db:, fixture: nil, lan: false, location: false,
                   ports: Config::QUICK_PORTS)
      @db = db
      @fixture = fixture
      @lan = lan
      @location = location
      @ports = ports
    end

    def pass
      started_at = Time.now.utc.iso8601
      warnings = []
      loc = @location ? fetch_location(warnings) : nil

      wifi = collect_safely(:wifi, warnings)
      cells = collect_safely(:cells, warnings)
      connection = collect_connection(warnings)

      engine = Analyzers::AnomalyEngine.new(db)
      anomalies = engine.analyze_wifi(wifi, location: loc, before: started_at)
      anomalies += engine.analyze_cell(cells, location: loc, before: started_at)

      lan_hosts = []
      egress = []
      if @lan
        subnet = derive_subnet(connection)
        if subnet.nil?
          warnings << "未获取到 Wi-Fi 连接信息 — 跳过内网探测" \
                      "（可改用 `sigx probe <子网>`）"
        else
          probe = Collectors::LanProbe.new(fixture: fixture)
          lan_hosts = probe.probe(subnet, ports: @ports, timeout: 1.0, banners: true)
          egress = probe.check_egress(connection || {})
          anomalies += engine.analyze_egress(egress, location: loc)
        end
      end

      new_alerts = engine.persist(anomalies)

      persist_wifi(wifi, loc)
      persist_cells(cells, loc)
      persist_lan_hosts(lan_hosts, loc)

      {
        "scanned_at" => started_at,
        "location" => loc,
        "connection" => connection,
        "wifi" => wifi,
        "cells" => cells,
        "lan_hosts" => lan_hosts,
        "egress" => egress,
        "anomalies" => new_alerts,
        "warnings" => warnings
      }
    end

    def fetch_location(warnings)
      loc = Collectors::LocationCollector.new(fixture: fixture).collect
      if loc.nil?
        detail = fixture && fixture.location.nil? ? "（fixture 中没有 'location' 段）" : ""
        warnings << "定位不可用#{detail}"
      end
      loc
    rescue Sigx::Error => e
      warnings << "定位不可用：#{e.message}"
      nil
    end

    def persist_wifi(rows, location)
      rows.each do |row|
        db.insert_wifi(row.merge(
                         lat: location&.dig(:lat),
                         lon: location&.dig(:lon),
                         accuracy: location&.dig(:accuracy)
                       ))
      end
    end

    def persist_cells(rows, location)
      rows.each do |row|
        db.insert_cell(row.merge(
                         lat: location&.dig(:lat),
                         lon: location&.dig(:lon),
                         accuracy: location&.dig(:accuracy)
                       ))
      end
    end

    def persist_lan_hosts(rows, location)
      rows.each do |row|
        next unless row[:state] == "open"

        db.insert_lan_host(row.merge(
                             lat: location&.dig(:lat),
                             lon: location&.dig(:lon)
                           ))
      end
    end

    private

    def collect_safely(section, warnings)
      if fixture && fixture_section(section).nil?
        warnings << "fixture 中没有 '#{section}' 段 — 已跳过"
        return []
      end

      collector =
        case section
        when :wifi then Collectors::WifiCollector.new(fixture: fixture)
        when :cells then Collectors::CellCollector.new(fixture: fixture)
        end
      collector.collect
    rescue Sigx::Error => e
      warnings << e.message
      []
    end

    def fixture_section(section)
      case section
      when :wifi then fixture.wifi_scan
      when :cells then fixture.cell_info
      end
    end

    def collect_connection(warnings)
      Collectors::ConnectionCollector.new(fixture: fixture).collect
    rescue Sigx::Error => e
      warnings << e.message
      nil
    end

    def derive_subnet(connection)
      return nil unless connection.is_a?(Hash)

      ip = connection[:ip] || connection["ip"]
      return nil if ip.nil? || ip.empty?

      parts = ip.split(".")
      return nil unless parts.size == 4

      "#{parts[0]}.#{parts[1]}.#{parts[2]}.0/24"
    end
  end
end
