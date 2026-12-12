# frozen_string_literal: true

require "json"
require "fileutils"
require "sqlite3"

module Sigx
  # SQLite 持久化：观测记录、主机与异常。
  class Db
    COLUMNS = {
      wifi_observations: %i[
        observed_at bssid ssid frequency channel channel_width security
        capabilities rssi vendor lat lon accuracy raw
      ],
      cell_observations: %i[
        observed_at radio generation mcc mnc cid tac lac psc
        signal_strength rsrp rsrq rssnr registered serving identity
        lat lon accuracy raw
      ],
      lan_hosts: %i[observed_at ip port state service banner lat lon],
      anomalies: %i[observed_at kind severity title detail lat lon]
    }.freeze

    SCHEMA = <<~SQL
      CREATE TABLE IF NOT EXISTS wifi_observations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        observed_at TEXT NOT NULL,
        bssid TEXT NOT NULL,
        ssid TEXT,
        frequency INTEGER,
        channel INTEGER,
        channel_width TEXT,
        security TEXT,
        capabilities TEXT,
        rssi INTEGER,
        vendor TEXT,
        lat REAL,
        lon REAL,
        accuracy REAL,
        raw TEXT
      );
      CREATE INDEX IF NOT EXISTS idx_wifi_ssid ON wifi_observations(ssid, observed_at);
      CREATE INDEX IF NOT EXISTS idx_wifi_bssid ON wifi_observations(bssid, observed_at);

      CREATE TABLE IF NOT EXISTS cell_observations (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        observed_at TEXT NOT NULL,
        radio TEXT,
        generation INTEGER,
        mcc TEXT,
        mnc TEXT,
        cid TEXT,
        tac TEXT,
        lac TEXT,
        psc TEXT,
        signal_strength INTEGER,
        rsrp INTEGER,
        rsrq INTEGER,
        rssnr INTEGER,
        registered INTEGER,
        serving INTEGER,
        identity TEXT,
        lat REAL,
        lon REAL,
        accuracy REAL,
        raw TEXT
      );
      CREATE INDEX IF NOT EXISTS idx_cell_cid ON cell_observations(cid, observed_at);
      CREATE INDEX IF NOT EXISTS idx_cell_tac ON cell_observations(tac, observed_at);

      CREATE TABLE IF NOT EXISTS lan_hosts (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        observed_at TEXT NOT NULL,
        ip TEXT NOT NULL,
        port INTEGER NOT NULL,
        state TEXT NOT NULL,
        service TEXT,
        banner TEXT,
        lat REAL,
        lon REAL
      );
      CREATE INDEX IF NOT EXISTS idx_lan_ip ON lan_hosts(ip, observed_at);

      CREATE TABLE IF NOT EXISTS anomalies (
        id INTEGER PRIMARY KEY AUTOINCREMENT,
        observed_at TEXT NOT NULL,
        kind TEXT NOT NULL,
        severity TEXT NOT NULL,
        title TEXT NOT NULL,
        detail TEXT,
        lat REAL,
        lon REAL
      );
      CREATE INDEX IF NOT EXISTS idx_anom_observed ON anomalies(observed_at);
      CREATE INDEX IF NOT EXISTS idx_anom_kind ON anomalies(kind, severity);
    SQL

    attr_reader :path

    def initialize(path = Config.db_path)
      FileUtils.mkdir_p(File.dirname(path))
      @path = path
      @db = SQLite3::Database.new(path)
      @db.busy_timeout = 5_000
      @db.execute_batch(SCHEMA)
      @db.results_as_hash = true
    end

    def insert_wifi(row)
      insert(:wifi_observations, row)
    end

    def insert_cell(row)
      insert(:cell_observations, row)
    end

    def insert_lan_host(row)
      insert(:lan_hosts, row)
    end

    def insert_anomaly(row)
      insert(:anomalies, row)
    end

    def wifi_history(ssids: [], bssids: [], before: nil, limit: 500)
      clauses = []
      params = []

      unless ssids.empty?
        clauses << "ssid IN (#{(['?'] * ssids.size).join(', ')})"
        params.concat(ssids)
      end
      unless bssids.empty?
        clauses << "bssid IN (#{(['?'] * bssids.size).join(', ')})"
        params.concat(bssids)
      end
      return [] if clauses.empty?

      clauses << "observed_at < ?" if before
      params << before if before
      params << limit

      execute(
        "SELECT * FROM wifi_observations WHERE #{clauses.join(' AND ')} " \
        "ORDER BY observed_at DESC LIMIT ?", params
      )
    end

    def cell_history(before: nil, since: nil, limit: 500)
      clauses = []
      params = []
      if before
        clauses << "observed_at < ?"
        params << before
      end
      if since
        clauses << "observed_at >= ?"
        params << since
      end
      where = clauses.empty? ? "" : "WHERE #{clauses.join(' AND ')}"
      params << limit

      execute(
        "SELECT * FROM cell_observations #{where} ORDER BY observed_at DESC LIMIT ?", params
      )
    end

    def anomalies(kind: nil, severity: nil, since: nil, limit: 50)
      clauses = []
      params = []
      if kind
        clauses << "kind = ?"
        params << kind
      end
      if severity
        clauses << "severity = ?"
        params << severity
      end
      if since
        clauses << "observed_at >= ?"
        params << since
      end
      where = clauses.empty? ? "" : "WHERE #{clauses.join(' AND ')}"
      params << limit

      execute(
        "SELECT * FROM anomalies #{where} ORDER BY observed_at DESC, id DESC LIMIT ?", params
      )
    end

    # 供异常引擎抑制重复告警。
    def recent_anomaly?(kind:, title:, since:)
      row = @db.get_first_row(
        "SELECT id FROM anomalies WHERE kind = ? AND title = ? AND observed_at >= ? LIMIT 1",
        [kind, title, since]
      )
      !row.nil?
    end

    def export_rows(table)
      key = table.to_sym
      raise Error, "未知数据表：#{table}" unless COLUMNS.key?(key)

      execute("SELECT * FROM #{key} ORDER BY id ASC")
    end

    def counts
      COLUMNS.keys.to_h { |table| [table, scalar("SELECT COUNT(*) FROM #{table}")] }
    end

    def close
      @db.close
    end

    private

    def insert(table, row)
      columns = COLUMNS.fetch(table)
      values = columns.map { |column| normalize(row[column], column) }
      placeholders = (["?"] * columns.size).join(", ")
      @db.execute(
        "INSERT INTO #{table} (#{columns.join(', ')}) VALUES (#{placeholders})", values
      )
      @db.last_insert_row_id
    end

    def normalize(value, column)
      case column
      when :raw, :detail
        return nil if value.nil?

        value.is_a?(String) ? value : JSON.generate(value)
      when :observed_at
        value || Time.now.utc.iso8601
      when :registered, :serving
        case value
        when true then 1
        when false then 0
        else value
        end
      else
        value
      end
    end

    def execute(sql, params = [])
      @db.execute(sql, params)
    end

    def scalar(sql, params = [])
      @db.get_first_value(sql, params)
    end
  end
end
