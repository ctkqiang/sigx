# frozen_string_literal: true

require "tty-table"
require "pastel"

module Sigx
  # 终端输出共用的格式化工具：颜色、中文列宽、表格与截断。
  module UI
    ANSI = /\e\[[\d;]*[A-Za-z]/

    # 所有终端字体都按两格宽度渲染的码点区间。
    WIDE = [
      0x1100..0x115F, 0x2E80..0xA4CF, 0xAC00..0xD7A3, 0xF900..0xFAFF,
      0xFE10..0xFE19, 0xFE30..0xFE6F, 0xFF00..0xFF60, 0xFFE0..0xFFE6,
      0x1F300..0x1F64F, 0x1F900..0x1F9FF, 0x20000..0x3FFFD
    ].freeze

    module_function

    def pastel
      @pastel ||= Pastel.new
    end

    # 字符串占用的终端格数（忽略 ANSI 颜色码）。中日韩字形按两格计算，
    # 中英文混排时表格才能对齐。
    def display_width(text)
      text.to_s.gsub(ANSI, "").each_char.sum { |char| wide?(char) ? 2 : 1 }
    end

    def wide?(char)
      code = char.ord
      WIDE.any? { |range| range.cover?(code) }
    end

    # 按显示宽度截断到 +width+ 格，保留 ANSI 颜色码。
    def clip_width(text, width)
      return text if width <= 0 || display_width(text) <= width

      out = +""
      used = 0
      text.to_s.split(/(#{ANSI.source})/).each do |part|
        if part.match?(/\A\e\[/)
          out << part
          next
        end

        part.each_char do |char|
          cost = wide?(char) ? 2 : 1
          break if used + cost > width

          out << char
          used += cost
        end
      end
      out
    end

    # 右侧补空格到 +width+ 个显示格。
    def pad_width(text, width)
      text.to_s + (" " * [width - display_width(text), 0].max)
    end

    # 拼接由空格分隔的片段，放不下的整段丢弃，避免把一个词切成两半。
    def fit_parts(parts, width)
      line = +""
      parts.each do |part|
        need = line.empty? ? display_width(part) : display_width(part) + 2
        next if display_width(line) + need > width

        line << "  " unless line.empty?
        line << part.to_s
      end
      line.empty? ? clip_width(parts.first.to_s, width) : line
    end

    # 内部标识符照旧使用英文（过滤参数、数据库字段），只在显示时换成中文。
    def kind_text(kind)
      case kind.to_s
      when "wifi" then "无线"
      when "cell" then "基站"
      when "network" then "网络"
      else kind.to_s
      end
    end

    def state_text(state)
      case state.to_s
      when "open" then "开放"
      when "closed" then "关闭"
      when "filtered" then "过滤"
      else state.to_s
      end
    end

    def security_text(security)
      security.to_s == "open" ? "开放" : security.to_s
    end

    def severity_label(severity)
      case severity.to_s
      when "high"   then pastel.red("高危")
      when "medium" then pastel.yellow("中危")
      when "low"    then pastel.cyan("低危")
      else pastel.dim("提示")
      end
    end

    def signal_label(rssi)
      return "n/a" if rssi.nil?

      key = case rssi
            when -50..0   then "signal.excellent"
            when -67..-51 then "signal.good"
            when -75..-68 then "signal.fair"
            else "signal.weak"
            end
      Text.t(key)
    end

    def wifi_table(rows)
      headers = %w[bssid ssid ch freq width sec rssi vendor].map { |key| Text.t("th.#{key}") }
      data = rows.map do |row|
        [
          row[:bssid],
          truncate(row[:ssid].to_s, 22),
          row[:channel],
          row[:frequency],
          row[:channel_width],
          security_text(row[:security]),
          row[:rssi],
          truncate(row[:vendor].to_s, 16)
        ]
      end
      render_table(headers, data)
    end

    def cell_table(rows)
      headers = %w[radio mcc mnc cid tac signal rsrp reg identity].map { |key| Text.t("th.#{key}") }
      data = rows.map do |row|
        [
          row[:radio],
          row[:mcc],
          row[:mnc],
          row[:cid],
          row[:tac] || row[:lac],
          row[:signal_strength] || row[:rsrp],
          row[:rsrp],
          row[:registered] ? Text.t("value.yes") : Text.t("value.no"),
          truncate(row[:identity].to_s, 18)
        ]
      end
      render_table(headers, data)
    end

    def host_table(rows)
      headers = %w[ip port service banner].map { |key| Text.t("th.#{key}") }
      headers.insert(2, "状态")
      data = rows.map do |row|
        [
          row[:ip],
          row[:port],
          state_text(row[:state]),
          row[:service],
          truncate(row[:banner].to_s, 52)
        ]
      end
      render_table(headers, data)
    end

    def alerts_table(rows)
      headers = %w[time sev kind title].map { |key| Text.t("th.#{key}") }
      data = rows.map do |row|
        [
          short_time(row["observed_at"] || row[:observed_at]),
          severity_text(row["severity"] || row[:severity]),
          kind_text(row["kind"] || row[:kind]),
          truncate(row["title"] || row[:title].to_s, 74)
        ]
      end
      render_table(headers, data)
    end

    def alert_line(alert)
      severity = alert[:severity] || alert["severity"]
      kind     = alert[:kind] || alert["kind"]
      title    = alert[:title] || alert["title"]
      "#{severity_label(severity)} #{pastel.dim("[#{kind_text(kind)}]")} #{title}"
    end

    def render_table(headers, rows)
      cells = rows.map { |row| row.map { |cell| cell.nil? ? "" : cell } }
      widths = headers.each_index.map do |i|
        ([display_width(headers[i])] + cells.map { |row| display_width(row[i]) }).max
      end
      # 列宽 + 每列两侧留白 + 边框
      width = widths.sum + (headers.size * 3) + 1
      table = TTY::Table.new(headers: headers, rows: cells)
      table.render(:unicode, padding: [0, 1, 0, 1], width: width)
    rescue StandardError
      width = headers.map(&:to_s).size
      lines = [headers.join(" | ")]
      Array(cells).each { |row| lines << row.first(width).map { |c| c.to_s }.join(" | ") }
      lines.join("\n")
    end

    def truncate(text, width)
      value = text.to_s.gsub(/\s+/, " ").strip
      value.length <= width ? value : "#{value[0, width - 1]}…"
    end

    def short_time(iso)
      return "-" if iso.nil?

      Time.parse(iso).strftime("%Y-%m-%d %H:%M:%S")
    rescue ArgumentError
      iso.to_s
    end

    def severity_text(severity)
      case severity.to_s
      when "high" then "高危"
      when "medium" then "中危"
      when "low" then "低危"
      else "提示"
      end
    end
  end
end
