# frozen_string_literal: true

require "csv"
require "json"
require "fileutils"

module Sigx
  module Exporters
    # 把已存的侦察数据序列化为 JSON、GeoJSON 或 CSV。
    class Exporter
      JSON_FIELDS = %w[raw detail].freeze

      def initialize(db)
        @db = db
      end

      # json/geojson 返回 JSON 字符串；csv 返回写入的文件路径数组。
      def export(format:, output: nil)
        case format.to_s
        when "json"
          JSON.pretty_generate(json_document)
        when "geojson"
          JSON.pretty_generate(geojson_document)
        when "csv"
          write_csv(output || "./sigx-export")
        else
          raise Error, "不支持的导出格式：#{format}（可用 json、geojson 或 csv）"
        end
      end

      def json_document
        {
          "generated_at" => Time.now.utc.iso8601,
          "source" => "sigx #{Sigx::VERSION}",
          "counts" => @db.counts.transform_keys(&:to_s),
          "wifi_observations" => rows("wifi_observations"),
          "cell_observations" => rows("cell_observations"),
          "lan_hosts" => rows("lan_hosts"),
          "anomalies" => rows("anomalies")
        }
      end

      def geojson_document
        features = []

        rows("wifi_observations").each do |row|
          features << point_feature(row, geometry(row), %w[ssid bssid security rssi channel], "wifi")
        end
        rows("cell_observations").each do |row|
          features << point_feature(row, geometry(row),
                                    %w[radio cid tac lac mcc mnc registered], "cell")
        end
        rows("lan_hosts").each do |row|
          features << point_feature(row, geometry(row),
                                    %w[ip port state service banner], "lan_host")
        end
        rows("anomalies").each do |row|
          features << point_feature(row, geometry(row),
                                    %w[kind severity title detail], "anomaly")
        end

        {
          "type" => "FeatureCollection",
          "generated_at" => Time.now.utc.iso8601,
          "features" => features
        }
      end

      def write_csv(dir)
        FileUtils.mkdir_p(dir)
        written = []

        Db::COLUMNS.each_key do |table|
          columns = Db::COLUMNS.fetch(table)
          table_rows = @db.export_rows(table)
          path = File.join(dir, "#{table}.csv")

          CSV.open(path, "w") do |csv|
            csv << %w[id] + columns.map(&:to_s)
            table_rows.each do |row|
              csv << [row["id"]] + columns.map { |column| csv_value(row[column.to_s]) }
            end
          end
          written << path
        end

        written
      end

      private

      def rows(table)
        @db.export_rows(table).map do |row|
          JSON_FIELDS.each do |field|
            raw = row[field]
            next if raw.nil?

            row[field] = JSON.parse(raw)
          rescue JSON::ParserError
            next
          end
          row
        end
      end

      def geometry(row)
        lat = row["lat"]
        lon = row["lon"]
        return nil if lat.nil? || lon.nil?

        { "type" => "Point", "coordinates" => [lon, lat] }
      end

      def point_feature(row, geometry_value, fields, source)
        properties = {
          "source" => source,
          "observed_at" => row["observed_at"]
        }
        fields.each do |field|
          properties[field] = row[field]
        end

        {
          "type" => "Feature",
          "geometry" => geometry_value,
          "properties" => properties
        }
      end

      def csv_value(value)
        case value
        when nil then ""
        when Hash, Array then JSON.generate(value)
        else value
        end
      end
    end
  end
end
