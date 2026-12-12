# frozen_string_literal: true

require "test_helper"
require "json"
require "tmpdir"

class TestSigx < Minitest::Test
  def fixture_path(name)
    File.expand_path("../spec/fixtures/#{name}", __dir__)
  end

  def test_that_it_has_a_version_number
    refute_nil ::Sigx::VERSION
  end

  def test_fixture_bundle_loads_all_sections
    fixture = Sigx::Fixture.load(fixture_path("scan_bundle.json"))

    assert_equal 6, fixture.wifi_scan.size
    assert_equal 3, fixture.cell_info.size
    assert_equal "CoffeeShop", fixture.connection["ssid"]
    assert_in_delta 31.230416, fixture.location["latitude"]
    assert_equal 3, fixture.lan_hosts.size
    assert_equal 4, fixture.egress.size
  end

  def test_wifi_collector_parses_fixture
    fixture = Sigx::Fixture.load(fixture_path("wifi_scan.json"))
    rows = Sigx::Collectors::WifiCollector.new(fixture: fixture).collect

    assert_equal 10, rows.size
    coffee = rows.select { |row| row[:ssid] == "CoffeeShop" }
    assert_equal %w[open wpa2], coffee.map { |row| row[:security] }.sort
    five_gig = rows.find { |row| row[:frequency] == 5180 }
    assert_equal 36, five_gig[:channel]
    two_four = rows.find { |row| row[:frequency] == 2437 }
    assert_equal 6, two_four[:channel]
    assert rows.all? { |row| row[:bssid].match?(/\A[0-9a-f:]{17}\z/) }
  end

  def test_cell_collector_normalizes_radio_types
    fixture = Sigx::Fixture.load(fixture_path("cell_info.json"))
    rows = Sigx::Collectors::CellCollector.new(fixture: fixture).collect

    assert_equal %w[GSM LTE NR WCDMA], rows.map { |row| row[:radio] }.uniq.sort
    nr = rows.find { |row| row[:radio] == "NR" }
    assert_equal 5, nr[:generation]
    assert nr[:registered]
    assert_equal "12841", nr[:tac]
  end

  def test_database_roundtrip
    Dir.mktmpdir do |dir|
      db = Sigx::Db.new(File.join(dir, "sigx.db"))
      db.insert_wifi(observed_at: Time.now.utc.iso8601, bssid: "aa:bb:cc:dd:ee:ff",
                     ssid: "test", security: "wpa2", rssi: -50)
      db.insert_anomaly(observed_at: Time.now.utc.iso8601, kind: "wifi",
                        severity: "high", title: "evil twin", detail: { "a" => 1 })

      assert_equal 1, db.wifi_history(ssids: ["test"]).size
      assert_equal 1, db.anomalies(kind: "wifi").size
      assert db.recent_anomaly?(kind: "wifi", title: "evil twin",
                               since: (Time.now.utc - 60).iso8601)
      assert_equal 1, db.counts[:wifi_observations]
      db.close
    end
  end

  def test_anomaly_engine_flags_evil_twin_in_one_scan
    Dir.mktmpdir do |dir|
      db = Sigx::Db.new(File.join(dir, "sigx.db"))
      fixture = Sigx::Fixture.load(fixture_path("wifi_scan.json"))
      rows = Sigx::Collectors::WifiCollector.new(fixture: fixture).collect

      engine = Sigx::Analyzers::AnomalyEngine.new(db)
      alerts = engine.analyze_wifi(rows)
      titles = alerts.map { |alert| alert[:title] }

      assert(titles.any? { |title| title.include?("邪恶双胞胎") },
             "应当出现邪恶双胞胎告警，实际为：#{titles.inspect}")

      persisted = engine.persist(alerts)
      assert_equal alerts.size, persisted.size
      assert_equal 0, engine.persist(alerts).size, "重复告警必须被抑制"
      db.close
    end
  end

  def test_exporter_produces_geojson_feature_collection
    Dir.mktmpdir do |dir|
      db = Sigx::Db.new(File.join(dir, "sigx.db"))
      db.insert_wifi(observed_at: Time.now.utc.iso8601, bssid: "aa:bb:cc:dd:ee:ff",
                     ssid: "test", lat: 31.23, lon: 121.47)

      doc = JSON.parse(Sigx::Exporters::Exporter.new(db).export(format: "geojson"))
      assert_equal "FeatureCollection", doc["type"]
      assert_equal 1, doc["features"].size
      assert_equal [121.47, 31.23], doc["features"].first["geometry"]["coordinates"]
      db.close
    end
  end

  def test_lan_probe_uses_fixture_hosts_offline
    fixture = Sigx::Fixture.load(fixture_path("lan_probe.json"))
    rows = Sigx::Collectors::LanProbe.new(fixture: fixture).probe("10.0.0.0/24")

    assert_equal 7, rows.size
    assert_equal 5, rows.count { |row| row[:state] == "open" }
    assert(rows.any? { |row| row[:banner].to_s.include?("OpenSSH") })
  end

  def test_lan_probe_rejects_oversized_ranges
    assert_raises(Sigx::ProbeError) do
      Sigx::Collectors::LanProbe.new.probe("10.0.0.0/8", ports: [22])
    end
  end
end
