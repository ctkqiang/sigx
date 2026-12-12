# frozen_string_literal: true

module Sigx
  # 平面位置显示器（PPI）雷达。圆环用盲文点阵绘制（每个字符 2×4 个子点，
  # 在等宽字体中为正方形），因此圆环保持正圆；波束是一条细的引导线加
  # 两道淡出的拖尾，目标以字符叠加在点阵之上。
  class Radar
    GLYPHS = { wifi: "●", cell: "▲", lan: "■" }.freeze
    MAX_CONTACTS = 48
    SWEEP_STEP = 12.0
    TRAIL_STEPS = 2
    TRAIL_GAP = 9.0

    BRAILLE = 0x2800
    DOTS = {
      [0, 0] => 0x01, [0, 1] => 0x02, [0, 2] => 0x04, [1, 0] => 0x08,
      [1, 1] => 0x10, [1, 2] => 0x20, [0, 3] => 0x40, [1, 3] => 0x80
    }.freeze
    INK_PRIORITY = {
      ring: 1, axis: 2, sweep_trail: 3, sweep: 4,
      contact_dim: 5, contact_cool: 5, contact_warm: 5, contact_hot: 5
    }.freeze
    RIM_POWER = -95

    def initialize
      @angle = 0.0
      @contacts = []
      @sweeping = true
      @background = nil
      @background_radius = nil
    end

    def pause!
      @sweeping = false
    end

    def resume!
      @sweeping = true
    end

    def paused?
      !@sweeping
    end

    def tick
      @angle = (@angle + SWEEP_STEP) % 360 if @sweeping
    end

    def bearing
      @angle.round % 360
    end

    def update(payload)
      return if payload.nil?

      rows = []
      Array(payload["wifi"]).each do |row|
        next if row[:rssi].nil?

        rows << build(row[:bssid], row[:ssid].to_s, :wifi, row[:rssi])
      end
      Array(payload["cells"]).each do |row|
        power = row[:rsrp] || row[:signal_strength]
        next if power.nil?

        rows << build(row[:cid].to_s, [row[:identity], row[:cid]].compact.join(" "), :cell, power)
      end
      Array(payload["lan_hosts"]).each do |row|
        next unless row[:state] == "open"

        rows << build(row[:ip].to_s, "#{row[:ip]}:#{row[:port]}", :lan, nil)
      end

      @contacts = rows.uniq { |contact| [contact[:id], contact[:kind]] }
                      .sort_by { |contact| contact[:power] || -100 }
                      .last(MAX_CONTACTS)
    end

    # 渲染扫描区、外围罗盘刻度与一行目标列表。总高度为 2·radius + 6，
    # 调用方传入自己的行数预算。
    def render(width, height, t)
      return [t.call("empty.radar")] if @contacts.empty?

      radius = radius_for(width, height)
      margin = scope_margin(radius, width)
      lines = [title_line(t, width)]
      lines.concat(compass_lines(radius, width))
      lines << (" " * margin) + info_line(t, width - margin)
      lines.concat(track_lines(width - margin, t).map { |line| (" " * margin) + line })
    end

    private

    def radius_for(width, height)
      by_height = (height - 6) / 2
      by_width = (width - 11) / 4
      [[by_height, by_width, 16].min, 3].max
    end

    def build(id, label, kind, power)
      seed = id.to_s.each_byte.each_with_index.sum { |byte, index| byte * (index + 1) }
      {
        id: id,
        label: label.to_s.empty? ? id.to_s : label,
        kind: kind,
        power: power,
        bearing: seed % 360,
        range: range_of(power)
      }
    end

    # 信号强度映射到半径：信号越强，目标越靠近圆心。
    def range_of(power)
      return 0.12 if power.nil?

      fraction = (-power - 30) / 65.0
      [[fraction, 0.12].max, 0.95].min
    end

    def title_line(t, width)
      parts = [
        t.call("radar.title"),
        t.call("radar.contacts", n: @contacts.size),
        t.call("radar.sweep", bearing: bearing)
      ]
      UI.fit_parts(parts, width)
    end

    def info_line(t, width)
      UI.clip_width(t.call("radar.rings", values: "-52 / -73 / #{RIM_POWER}"), width)
    end

    # 一行目标列表，按信号从强到弱排；放不下的条目整条丢弃，
    # 而不是截成半截。
    def track_lines(width, t)
      line = t.call("radar.tracks")
      @contacts.last(3).reverse.each do |contact|
        power = contact[:power] ? "#{contact[:power]}" : "-"
        entry = "#{UI.truncate(contact[:label], 24)} #{format('%03d°', contact[:bearing])} #{power}"
        candidate = "#{line}  #{entry}"
        break if UI.display_width(candidate) > width

        line = candidate
      end
      [line]
    end

    # 罗盘刻度：在扫描区外标注四个方位，窄终端下也能一眼看出是雷达。
    # 宽终端上把扫描区水平居中，右侧不再留一大块空白。
    def scope_margin(radius, width)
      [((width - (radius * 4 + 11)) / 2), 0].max
    end

    def compass_lines(radius, width)
      columns = radius * 4 + 1
      pad = " " * scope_margin(radius, width)
      rows = scope(radius)
      lines = ["#{pad}#{' ' * 5}#{centre('000', columns)}"]
      rows.each_with_index do |line, index|
        left = index == radius ? "270  " : " " * 5
        right = index == radius ? "  090" : ""
        lines << "#{pad}#{left}#{line}#{right}"
      end
      lines << "#{pad}#{' ' * 5}#{centre('180', columns)}"
      lines
    end

    def centre(text, columns)
      left = (columns - text.length) / 2
      "#{' ' * left}#{text}#{' ' * (columns - text.length - left)}"
    end

    def scope(radius)
      rows = radius * 2 + 1
      columns = radius * 4 + 1
      dots = Array.new(rows) { Array.new(columns, 0) }
      inks = Array.new(rows) { Array.new(columns) }
      overlay = Array.new(rows) { Array.new(columns) }

      copy_background(dots, inks, radius)
      paint_sweep(dots, inks, radius)
      paint_contacts(overlay, radius)
      compose(dots, inks, overlay)
    end

    def copy_background(dots, inks, radius)
      unless @background_radius == radius
        @background = rasterize_background(radius)
        @background_radius = radius
      end
      bitmap, inkmap = @background
      dots.each_with_index do |row, index|
        row.replace(bitmap[index])
        inks[index].replace(inkmap[index])
      end
    end

    def rasterize_background(radius)
      rows = radius * 2 + 1
      columns = radius * 4 + 1
      dots = Array.new(rows) { Array.new(columns, 0) }
      inks = Array.new(rows) { Array.new(columns) }
      width, height, centre_x, centre_y, limit = geometry(radius)

      (0...height).each do |y|
        dy = y - centre_y
        (0...width).each do |x|
          dx = x - centre_x
          distance = Math.hypot(dx, dy)
          next if distance > limit + 0.6

          outer = outer_ring?(distance, limit)
          inner = (distance - limit / 3.0).abs <= 0.5 ||
                  (distance - limit * 2 / 3.0).abs <= 0.5
          # 内圈用点线绘制，避免盖住波束与目标。
          put(dots, inks, x, y, :ring) if outer
          put(dots, inks, x, y, :ring) if inner && ((x + y) % 3).positive?
          put(dots, inks, x, y, :axis) if dy.abs <= 0.45
          put(dots, inks, x, y, :axis) if dx.abs <= 0.25
        end
      end
      put(dots, inks, centre_x, centre_y, :axis)
      [dots, inks]
    end

    def outer_ring?(distance, limit)
      (distance - limit).abs <= 0.5
    end

    # 给定 +radius+ 行时的点阵几何：画布尺寸、圆心以及外圈半径（单位：点）。
    def geometry(radius)
      columns = radius * 4 + 1
      rows = radius * 2 + 1
      width = columns * 2
      height = rows * 4
      [width, height, width / 2, height / 2, [width, height].min / 2 - 1]
    end

    # 波束用盲文点绘制：1 个点粗细，任何角度都是连续细线。
    # 后面跟两道更稀疏的点线作为余辉。
    def paint_sweep(dots, inks, radius)
      _width, _height, centre_x, centre_y, limit = geometry(radius)
      trail = @sweeping ? TRAIL_STEPS : 0
      trail.downto(0) do |step|
        heading = (@angle - step * TRAIL_GAP) % 360
        radians = heading * Math::PI / 180.0
        ink = step.zero? ? :sweep : :sweep_trail
        spacing = step.zero? ? 0.4 : 1.2
        start = step.zero? ? 0 : limit * 0.12
        start.step(limit, spacing) do |reach|
          x = (centre_x + Math.sin(radians) * reach).round
          y = (centre_y - Math.cos(radians) * reach).round
          next unless x.between?(0, dots.first.size * 2 - 1)
          next unless y.between?(0, dots.size * 4 - 1)

          put(dots, inks, x, y, ink)
        end
      end
    end

    def paint_contacts(overlay, radius)
      columns = overlay.first.size
      _width, _height, centre_x, centre_y, limit = geometry(radius)
      @contacts.each do |contact|
        radians = contact[:bearing] * Math::PI / 180.0
        reach = contact[:range] * limit
        column = ((centre_x + Math.sin(radians) * reach) / 2.0).floor
        row = ((centre_y - Math.cos(radians) * reach) / 4.0).floor
        next unless row.between?(0, overlay.size - 1) && column.between?(0, columns - 1)

        overlay[row][column] = [GLYPHS.fetch(contact[:kind], "●"), glow_ink(contact)]
      end
    end

    # 波束扫过目标时它闪白，随后在四分之一圈内淡回常态颜色。
    def glow_ink(contact)
      delta = ((@angle - contact[:bearing]) % 360)
      return :contact_hot if delta < 12.0
      return :contact_warm if delta < 90.0

      case contact[:power]
      when -55..0 then :contact_warm
      when -75..-56 then :contact_cool
      else :contact_dim
      end
    end

    def put(dots, inks, x, y, ink)
      column = x / 2
      row = y / 4
      return unless row.between?(0, dots.size - 1) && column.between?(0, dots.first.size - 1)

      dots[row][column] |= DOTS.fetch([x % 2, y % 4], 0)
      current = inks[row][column]
      return if current && INK_PRIORITY.fetch(current, 0) > INK_PRIORITY.fetch(ink, 0)

      inks[row][column] = ink
    end

    def compose(dots, inks, overlay)
      dots.each_with_index.map do |row, row_index|
        line = +""
        run = +""
        ink = nil
        row.each_with_index do |bits, column_index|
          glyph, cell_ink = overlay[row_index][column_index]
          glyph ||= braille(bits)
          cell_ink ||= inks[row_index][column_index] if bits.positive?
          if cell_ink != ink
            line << wrap(run, ink)
            run = +""
            ink = cell_ink
          end
          run << glyph
        end
        line << wrap(run, ink)
        line
      end
    end

    def braille(bits)
      return " " if bits.zero?
      return "#" unless utf8?

      (BRAILLE + bits).chr(Encoding::UTF_8)
    end

    def utf8?
      return @utf8 unless @utf8.nil?

      @utf8 = [Encoding.default_external, $stdout.external_encoding].compact
                          .any? { |encoding| encoding.to_s.match?(/UTF-?8/i) }
    end

    def wrap(text, ink)
      return text if ink.nil? || text.empty?

      ink_for(ink).call(text)
    end

    def ink_for(ink)
      pastel = UI.pastel
      case ink
      when :ring then ->(text) { pastel.dim(pastel.blue(text)) }
      when :axis then ->(text) { pastel.dim(pastel.blue(text)) }
      when :sweep then ->(text) { pastel.bold(pastel.green(text)) }
      when :sweep_trail then ->(text) { pastel.dim(pastel.green(text)) }
      when :contact_hot then ->(text) { pastel.bold(pastel.white(text)) }
      when :contact_warm then ->(text) { pastel.bold(pastel.green(text)) }
      when :contact_cool then ->(text) { pastel.cyan(text) }
      else ->(text) { pastel.dim(pastel.cyan(text)) }
      end
    end
  end
end
