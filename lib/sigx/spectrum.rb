# frozen_string_literal: true

module Sigx
    # 终端 SDR 显示：按信道绘制的功率谱，下方带滚动瀑布图，
  # 数据来自每轮扫描的 Wi-Fi 记录。
  #
    #   SDR 频谱 · 各信道功率   峰值 -49 dBm  噪底 -93 dBm
  #   -30 ┤      ▄
  #   -50 ┤  ▄  █ █
  #   -70 ┤▅█▅█████▅▅
  #   -90 ┤██████████
  #        └1  3  5  7  9 11 13
    #        瀑布图 · 新数据在上
  #        ▃▅█▅▃▁▁▁▁▁▁▁▁▁
  class Spectrum
    CEIL = -30
    FLOOR = -100
    LEVELS = %w[▁ ▂ ▃ ▄ ▅ ▆ ▇ █].freeze
    FALLBACK = %w[_ . - : = + * #].freeze
    CHANNELS_24 = (1..14).to_a
    CHANNELS_5 = [36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120,
                  124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165].freeze
    DEPTH = 60

    def initialize
      @bins = []
      @power = {}
      @history = []
      @peak = nil
      @floor = nil
      @count = 0
    end

    def empty?
      @bins.empty?
    end

    # 吸收一轮 Wi-Fi 记录：刷新信道分组与功率，并向瀑布图追加一行。
    def update(rows)
      rows = Array(rows)
      @count = rows.size
      rebuild_bins(rows)
      @power = rows.each_with_object({}) do |row, table|
        channel = row[:channel] || channel_from_frequency(row[:frequency])
        next if channel.nil?
        next if row[:rssi].nil?

        table[channel] = [table[channel], row[:rssi]].compact.max
      end
      @history.unshift(@bins.map { |channel| level_of(@power[channel]) })
      @history = @history.first(DEPTH)
      seen = @power.values
      @peak = seen.max
      @floor = seen.min
    end

    # 渲染面板；+height+ 是调用方给出的行数预算。
    def render(width, height, t)
      return [t.call("empty.spectrum")] if empty?

      gutter = 5
      available = [width - gutter - 1, 4].max
      shown = [@bins.size, available].min
      cell = [[available / shown, 1].max, 3].min
      indexes = sample_indexes(shown)
      chart = [[height - 7, 3].max, 14].min

      lines = [title_line(t, width)]
      lines.concat(chart_lines(chart, gutter, indexes, cell))
      lines << axis_line(gutter, indexes, cell)
      lines << ""
      lines << t.call("spectrum.waterfall")
      lines.concat(waterfall_lines([height - chart - 4, 1].max, indexes, cell))
    end

    private

    def title_line(t, width)
      parts = [t.call("spectrum.title")]
      parts << t.call("spectrum.peak", value: @peak) if @peak
      parts << t.call("spectrum.floor", value: @floor) if @floor
      parts << t.call("spectrum.signals", n: @count)
      UI.fit_parts(parts, width)
    end

    # 柱状图的一行。第 0 行对应 CEIL（-30 dBm），最后一行对应 FLOOR（-100 dBm），
    # 信号越强，柱子越高。
    def chart_lines(rows, gutter, indexes, cell)
      (0...rows).map do |row|
        threshold = CEIL + ((FLOOR - CEIL) * row / (rows - 1).to_f)
        cells = indexes.map do |index|
          power = @power[@bins[index]]
          next " " * cell if power.nil?

          above = power - threshold
          next " " * cell if above.negative?

          fraction = above / ((CEIL - FLOOR) / (rows - 1).to_f)
          glyph = cell_for(fraction, power)
          glyph * cell
        end
        "#{gutter_label(row, rows, gutter)}#{UI.pastel.dim('┤')}#{cells.join}"
      end
    end

    # 左侧留白用于 dBm 刻度，只在需要标注的行上显示。
    def gutter_label(row, rows, gutter)
      step = [(rows - 1) / 3, 1].max
      return " " * gutter unless (row % step).zero?

      value = (CEIL + ((FLOOR - CEIL) * row / (rows - 1).to_f)).round
      UI.pastel.dim(value.to_s.rjust(gutter - 1)) + " "
    end

    def cell_for(fraction, power)
      index = [(fraction * LEVELS.size).floor, LEVELS.size - 1].min
      glyph = (unicode? ? LEVELS : FALLBACK)[[index, 0].max]
      strength(power).call(glyph)
    end

    # 柱状图下方的信道号；两个标签会重叠时跳过后者。
    def axis_line(gutter, indexes, cell)
      labels = +""
      cursor = 0
      indexes.each_with_index do |bin, position|
        label = @bins[bin].to_s
        start = position * cell
        next if start < cursor

        labels << (" " * (start - labels.length)) if start > labels.length
        labels << label
        cursor = start + label.length + 1
      end
      "#{' ' * gutter}#{UI.pastel.dim('└')}#{UI.pastel.dim(labels)}"
    end

    def waterfall_lines(rows, indexes, cell)
      glyph = unicode? ? LEVELS : FALLBACK
      @history.first(rows).map do |levels|
        cells = indexes.map do |index|
          power = @power[@bins[index]]
          next " " * cell if power.nil?

          value = levels[index] || 0
          strength(power).call(glyph[[value, glyph.size - 1].min] * cell)
        end
        "#{' ' * 5}#{cells.join}"
      end
    end

    # 选出 +count+ 个信道位置；终端太窄时优先保留真正有信号的信道。
    def sample_indexes(count)
      return (0...@bins.size).to_a if @bins.size <= count

      observed = @bins.each_index.select { |index| @power.key?(@bins[index]) }
      observed = @bins.each_index.to_a if observed.empty?
      stride = (observed.size / count.to_f).ceil
      observed.each_slice(stride).map(&:first).first(count).sort
    end

    def rebuild_bins(rows)
      bands = rows.filter_map { |row| band_of(row[:frequency]) }.uniq
      bins = bands.flat_map do |band|
        channels_for(band, rows).map { |channel| [band_order(band), channel] }
      end
      @bins = bins.uniq.sort.map(&:last)
    end

    def band_order(band)
      { "2.4" => 0, "5" => 1, "6" => 2 }.fetch(band, 3)
    end

    def channels_for(band, rows)
      case band
      when "2.4" then CHANNELS_24
      when "5"
        observed = rows.filter_map do |row|
          next unless band_of(row[:frequency]) == "5"

          row[:channel] || channel_from_frequency(row[:frequency])
        end.uniq
        CHANNELS_5.select { |channel| observed.any? { |other| (other - channel).abs <= 4 } }
      else
        rows.filter_map do |row|
          next unless band_of(row[:frequency]) == band

          row[:channel] || channel_from_frequency(row[:frequency])
        end.uniq.sort
      end
    end

    def band_of(frequency)
      return nil if frequency.nil?

      case frequency
      when 2_400..2_499 then "2.4"
      when 5_000..5_925 then "5"
      when 5_926..7_125 then "6"
      end
    end

    def channel_from_frequency(frequency)
      return nil if frequency.nil?

      case frequency
      when 2_484 then 14
      when 2_400..2_499 then (frequency - 2_407) / 5
      when 5_000..5_925 then (frequency - 5_000) / 5
      when 5_926..7_125 then (frequency - 5_950) / 5
      end
    end

    def level_of(rssi)
      return 0 if rssi.nil?

      span = (CEIL - FLOOR).to_f
      (((CEIL - rssi) / span) * LEVELS.size).round.clamp(0, LEVELS.size - 1)
    end

    def strength(rssi)
      pastel = UI.pastel
      case rssi
      when nil then ->(glyph) { pastel.dim(glyph) }
      when -55..0 then ->(glyph) { pastel.green(glyph) }
      when -67..-56 then ->(glyph) { pastel.yellow(glyph) }
      when -80..-68 then ->(glyph) { pastel.cyan(glyph) }
      else ->(glyph) { pastel.red(glyph) }
      end
    end

    def unicode?
      return @unicode unless @unicode.nil?

      @unicode = [Encoding.default_external, $stdout.external_encoding].compact
                          .any? { |encoding| encoding.to_s.match?(/UTF-?8/i) }
    end
  end
end
