# frozen_string_literal: true

require "test_helper"
require "json"

class TestVisuals < Minitest::Test
  FIXTURE = File.expand_path("../spec/fixtures/scan_bundle.json", __dir__)

  def setup
    data = JSON.parse(File.read(FIXTURE))
    @wifi = data["wifi"].map do |row|
      {
        bssid: row["BSSID"],
        ssid: row["SSID"],
        frequency: row["frequency"],
        channel: channel_of(row["frequency"]),
        rssi: row["level"]
      }
    end
    @cells = data["cells"].map do |row|
      { cid: row["cid"], identity: row["identity"], rsrp: row["rsrp"] }
    end
    @lan = Array(data.dig("lan", "hosts")).map do |host|
      { ip: host["ip"], port: host["port"], state: "open" }
    end
  end

  def test_chinese_string_table
    assert_equal "总览", Sigx::Text.t("tab.overview")
    assert_equal "SDR 频谱 · 各信道功率", Sigx::Text.t("spectrum.title")
    assert_equal "频谱", Sigx::Text.t("tab.spectrum")
    assert_equal "第 3 轮", Sigx::Text.t("state.pass", n: 3)
    assert_equal "no-such-key", Sigx::Text.t("no-such-key")
  end

  def test_cjk_labels_measure_two_cells_per_glyph
    assert_equal 4, Sigx::UI.display_width("扫描")
    assert_equal 2, Sigx::UI.display_width("ab")
    assert_equal 6, Sigx::UI.display_width("ab扫描")
    assert_equal "扫描", Sigx::UI.clip_width("扫描雷达", 4)
    assert_equal "扫  ", Sigx::UI.pad_width("扫", 4)
  end

  def test_spectrum_draws_bars_axis_and_waterfall
    spectrum = Sigx::Spectrum.new
    spectrum.update(@wifi)
    lines = spectrum.render(80, 26, translator).map { |line| plain(line) }

    assert_match(/SDR 频谱/, lines.first)
    assert_includes lines.first, "峰值 -35 dBm"
    assert(lines.any? { |line| line.include?("█") }, "应当出现填充的频谱柱")
    assert(lines.any? { |line| line.include?("└") }, "应当出现信道轴")
    assert(lines.any? { |line| line.include?("瀑布图") })
    assert_operator lines.size, :<=, 26
    assert_operator lines.size, :>=, 17
  end

  def test_spectrum_survives_narrow_terminals
    spectrum = Sigx::Spectrum.new
    spectrum.update(@wifi)
    lines = spectrum.render(34, 12, translator).map { |line| plain(line) }

    assert_operator lines.size, :<=, 12
    lines.each { |line| assert_operator Sigx::UI.display_width(line), :<=, 34 }
  end

  def test_spectrum_without_data
    spectrum = Sigx::Spectrum.new

    assert_predicate spectrum, :empty?
    assert_equal ["暂无频谱数据"], spectrum.render(80, 20, translator).map { |line| plain(line) }
  end

  def test_radar_plots_contacts_and_sweeps
    radar = Sigx::Radar.new
    radar.update("wifi" => @wifi, "cells" => @cells, "lan_hosts" => @lan)

    first = radar.bearing
    radar.tick
    refute_equal first, radar.bearing, "扫描线必须转动"

    lines = radar.render(90, 38, translator).map { |line| plain(line) }
    joined = lines.join("\n")
    assert_includes lines.first, "战术 PPI"
    assert_includes joined, "●"
    assert_includes joined, "▲"
    assert_includes joined, "■"
    assert(lines.any? { |line| line.match?(/[\u2800-\u28FF]/) }, "应当出现盲文点阵")
    assert_includes joined, "000"
    assert_includes joined, "270"
    assert_includes joined, "090"
    assert_includes joined, "180"
    assert_includes joined, "最强目标"
    assert_equal 38, lines.size
  end

  def test_radar_pause_freezes_the_sweep
    radar = Sigx::Radar.new
    radar.update("wifi" => @wifi)
    radar.pause!
    angle = radar.bearing
    3.times { radar.tick }

    assert_equal angle, radar.bearing
    assert_predicate radar, :paused?
    radar.resume!
    radar.tick
    refute_equal angle, radar.bearing
  end

  def test_radar_without_contacts
    radar = Sigx::Radar.new

    assert_equal ["暂无目标 — 请先执行扫描"],
                 radar.render(80, 20, translator).map { |line| plain(line) }
  end

  private

  def translator
    ->(key, **vars) { Sigx::Text.t(key, **vars) }
  end

  def plain(line)
    line.gsub(/\e\[[0-9;]*[A-Za-z]/, "")
  end

  def channel_of(frequency)
    case frequency
    when 2_484 then 14
    when 2_400..2_499 then (frequency - 2_407) / 5
    when 5_000..5_925 then (frequency - 5_000) / 5
    when 5_926..7_125 then (frequency - 5_950) / 5
    end
  end
end
