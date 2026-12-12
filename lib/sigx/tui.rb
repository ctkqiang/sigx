# frozen_string_literal: true

require "io/console"

module Sigx
  # 由 Runner#pass 驱动的全屏仪表盘：七个面板（总览、SDR 频谱、战术雷达、
  # 无线、基站、内网、告警），带下一轮倒计时与键盘控制。
  class Tui
    TABS = %w[overview spectrum radar wifi cells lan alerts].freeze
    POLL = 0.25

    def initialize(runner:, db:, interval: 10)
      @runner = runner
      @db = db
      @interval = [interval.to_f, 1.0].max
      @tab = 0
      @paused = false
      @quit = false
      @entered = false
      @passes = 0
      @payload = nil
      @error = nil
      @duration = nil
      @last_pass_at = nil
      @next_at = Time.now
      @width = 80
      @height = 24
      @spectrum = Spectrum.new
      @radar = Radar.new
    end

    def run
      unless interactive?
        raise Error, "the TUI needs an interactive terminal (stdin/stdout are not a TTY)"
      end

      enter
      begin
        $stdin.raw do
          until @quit
            run_pass_if_due
            draw
            handle_key(read_key(POLL))
          end
        end
      rescue Interrupt
        nil
      ensure
        leave
      end
      nil
    end

    private

    def t(key, **vars)
      Text.t(key, **vars)
    end

    def interactive?
      $stdin.tty? && $stdout.tty?
    end

    def enter
      @console = IO.console
      @stdout_encoding = $stdout.external_encoding
      $stdout.set_encoding(Encoding::UTF_8)
      refresh_size
      $stdout.write("\e[?1049h\e[?25l\e[2J")
      $stdout.flush
      @entered = true
    rescue StandardError
      nil
    end

    def leave
      return unless @entered

      $stdout.write("\e[?25h\e[?1049l")
      $stdout.flush
      $stdout.set_encoding(@stdout_encoding) if @stdout_encoding
    rescue StandardError
      nil
    end

    def refresh_size
      rows, columns = @console.winsize
      @width = columns.positive? ? columns : 80
      @height = rows.positive? ? rows : 24
    rescue StandardError
      @width = 80
      @height = 24
    end

    def run_pass_if_due
      return if @paused || Time.now < @next_at

      @scanning = true
      draw
      started = Time.now
      begin
        @payload = @runner.pass
        @passes += 1
        @duration = Time.now - started
        @last_pass_at = Time.now
        @error = nil
        @spectrum.update(@payload["wifi"])
        @radar.update(@payload)
      rescue Error => e
        @error = e.message
      ensure
        @scanning = false
      end
      @next_at = Time.now + @interval
    end

    # 每行只写到 width-1 列并补齐空格：写满最后一列会触发终端自动换行，
    # 再叠加 "\r\n" 就会多占一行，导致整屏滚动、旧帧残影和状态栏重复。
    def draw
      refresh_size
      @radar.tick unless @paused
      buffer = +""
      if @drawn_size != [@width, @height]
        buffer << "\e[2J"
        @drawn_size = [@width, @height]
      end
      buffer << "\e[H"
      limit = [@width - 1, 1].max
      frame.first(@height).each_with_index do |line, index|
        buffer << "\r\n" unless index.zero?
        buffer << UI.pad_width(UI.clip_width(line, limit), limit)
      end
      buffer << "\e[J"
      $stdout.write(buffer)
      $stdout.flush
    end

    def frame
      p = UI.pastel
      budget = [@height - 5, 1].max
      content = content_lines.first(budget)
      # 面板内容不足时补空行，保证状态栏始终贴在最后一行。
      content += [""] * (budget - content.size)
      [header(p), tabs_line(p), rule, *content, "", footer]
    end

    def rule
      UI.pastel.dim("─" * @width)
    end

    def header(p)
      parts = [p.bold("sigx #{Sigx::VERSION}"), p.dim(Time.now.strftime("%H:%M:%S"))]
      parts << p.dim(t("state.pass", n: @passes)) if @passes.positive?
      parts << state_label(p)
      parts << p.red(t("state.error", message: @error)) if @error
      parts.join("  ")
    end

    def state_label(p)
      return p.cyan(t("state.scanning")) if @scanning
      return p.yellow(t("state.paused")) if @paused

      remaining = (@next_at - Time.now).ceil
      remaining.positive? ? p.dim(t("state.next", n: remaining)) : p.cyan(t("state.scanning"))
    end

    # 当前页签用反色色块；其余页签为暗色文字。手机宽度下收成
    # 编号加当前页签名称。
    def tabs_line(p)
      full = TABS.each_with_index.map do |name, index|
        label = " #{index + 1} #{t("tab.#{name}")} "
        index == @tab ? "\e[7m\e[1m#{label}\e[0m" : p.dim(label)
      end.join(" ")
      return full if UI.display_width(full) <= @width

      numbers = TABS.each_index.map { |index| index == @tab ? "[#{index + 1}]" : (index + 1).to_s }
      active = p.bold(p.cyan("▸ #{t("tab.#{TABS[@tab]}")}"))
      "#{active}  ·  #{p.dim(numbers.join(' '))}"
    end

    # 反色状态栏：整个界面里唯一需要看起来像"界面"而不是输出的部件。
    def footer
      key = @width < 60 ? "footer.compact" : "footer.keys"
      text = UI.pad_width(UI.clip_width(t(key), @width), @width)
      "\e[7m#{text}\e[0m"
    end

    def content_lines
      case TABS[@tab]
      when "spectrum" then spectrum_lines
      when "radar" then radar_lines
      when "wifi" then wifi_lines
      when "cells" then cell_lines
      when "lan" then lan_lines
      when "alerts" then alerts_lines
      else overview_lines
      end
    end

    def translator
      ->(key, **vars) { t(key, **vars) }
    end

    def budget
      [@height - 5, 1].max
    end

    def spectrum_lines
      @spectrum.render(@width, budget, translator)
    end

    def radar_lines
      @radar.render(@width, budget, translator)
    end

    def overview_lines
      p = UI.pastel
      return [p.dim(t("value.waiting"))] unless @payload

      lines = [
        labeled(t("label.location"), location_text(p)),
        labeled(t("label.connection"), connection_text(p)),
        labeled(t("label.stored"), stored_text),
        labeled(t("label.last_pass"), last_pass_text(p))
      ]
      lines << ""
      lines.concat(egress_lines(p))
      lines.concat(warning_lines(p))
      lines.concat(top_contacts(p))
      lines
    end

    def labeled(label, text)
      UI.pad_width(label, 12) + text
    end

    def location_text(p)
      loc = @payload["location"]
      return p.dim(t("value.no_location")) unless loc

      "#{loc[:lat]}, #{loc[:lon]} ±#{loc[:accuracy]}m (#{loc[:provider]})"
    end

    def connection_text(p)
      conn = @payload["connection"]
      return p.dim(t("value.no_connection")) unless conn

      ssid = conn[:ssid].to_s
      ssid = p.dim(t("value.hidden_ssid")) if ssid.empty?
      [ssid, conn[:bssid],
       t("value.ip", ip: conn[:ip] || "-"),
       t("value.gateway", gw: conn[:gateway] || "-")].join("  ")
    end

    def stored_text
      counts = @db.counts
      t("value.stored",
        wifi: counts[:wifi_observations], cells: counts[:cell_observations],
        lan: counts[:lan_hosts], alerts: counts[:anomalies])
    end

    def last_pass_text(p)
      return p.dim(t("value.none_yet")) unless @last_pass_at

      t("value.pass_duration", time: @last_pass_at.strftime("%H:%M:%S"),
                               seconds: @duration.round(1))
    end

    def egress_lines(p)
      checks = @payload["egress"]
      return [] if checks.nil? || checks.empty?

      [p.bold(t("label.egress"))] + checks.map do |check|
        label = case check["ok"]
                when nil then p.dim("跳过")
                when true then p.green("正常")
                else p.red("失败")
                end
        "  #{label} #{check['name']}: #{check['detail']}"
      end
    end

    def warning_lines(p)
      warnings = Array(@payload["warnings"])
      return [] if warnings.empty?

      [p.yellow(t("label.warnings"))] + warnings.map { |message| "  ! #{message}" }
    end

    # 本轮最强的几路信号，紧凑列出。
    def top_contacts(p)
      rows = Array(@payload["wifi"]).sort_by { |row| row[:rssi].to_i }.first(4).reverse
      return [] if rows.empty?

      [p.bold(t("section.top_contacts"))] + rows.map do |row|
        power = row[:rssi] ? "#{row[:rssi]} dBm" : "-"
        "  #{UI.pad_width(UI.signal_label(row[:rssi]).to_s, 6)} #{power.rjust(8)}  " \
          "#{UI.truncate(row[:ssid].to_s, 28)} #{p.dim(row[:bssid])}"
      end
    end

    def wifi_lines
      rows = @payload ? @payload["wifi"] : []
      return [UI.pastel.dim(t("empty.wifi"))] if rows.empty?

      data = rows.map do |row|
        [row[:bssid], row[:ssid].to_s, row[:channel], row[:channel_width],
         UI.security_text(row[:security]), row[:rssi], row[:vendor].to_s]
      end
      grid(%w[th.bssid th.ssid th.ch th.width th.sec th.rssi th.vendor].map { |key| t(key) }, data)
    end

    def cell_lines
      rows = @payload ? @payload["cells"] : []
      return [UI.pastel.dim(t("empty.cells"))] if rows.empty?

      data = rows.map do |row|
        [row[:radio], row[:mcc], row[:mnc], row[:cid], row[:tac] || row[:lac],
         row[:signal_strength] || row[:rsrp], row[:rsrp],
         row[:registered] ? t("value.yes") : t("value.no"), row[:identity].to_s]
      end
      grid(%w[th.radio th.mcc th.mnc th.cid th.tac th.signal th.rsrp th.reg th.identity]
             .map { |key| t(key) }, data)
    end

    def lan_lines
      rows = @payload ? @payload["lan_hosts"] : []
      open_rows = rows.select { |row| row[:state] == "open" }
      if open_rows.empty?
        return [UI.pastel.dim(t("empty.lan"))]
      end

      data = open_rows.map do |row|
        [row[:ip], row[:port], row[:service].to_s, UI.truncate(row[:banner].to_s, 40)]
      end
      grid(%w[th.ip th.port th.service th.banner].map { |key| t(key) }, data)
    end

    def alerts_lines
      rows = @db.anomalies(limit: 100)
      return [UI.pastel.dim(t("empty.alerts"))] if rows.empty?

      data = rows.map do |row|
        [UI.short_time(row["observed_at"]), UI.severity_label(row["severity"]),
         UI.kind_text(row["kind"]), row["title"]]
      end
      grid(%w[th.time th.sev th.kind th.title].map { |key| t(key) }, data)
    end

    # 按显示宽度排版的表格：列宽以终端格计算，中文字段才能对齐。
    def grid(headers, rows)
      cells = rows.map { |row| row.map { |cell| cell.nil? ? "" : cell.to_s } }
      widths = headers.each_index.map do |index|
        ([UI.display_width(headers[index])] + cells.map { |row| UI.display_width(row[index]) }).max
      end
      fit(widths, @width - (headers.size * 3) - 1)

      [grid_line(headers, widths), *cells.map { |row| grid_line(row, widths) }]
    end

    def grid_line(cells, widths)
      cells.each_with_index.map do |cell, index|
        UI.pad_width(UI.clip_width(cell, widths[index]), widths[index])
      end.join("  ")
    end

    def fit(widths, budget_width)
      while widths.sum > budget_width && widths.max > 4
        widths[widths.index(widths.max)] -= 1
      end
    end

    def read_key(timeout)
      return nil unless IO.select([$stdin], nil, nil, timeout)

      char = $stdin.getc
      return nil if char.nil?
      return char unless char == "\e"

      sequence = +char
      while sequence.length < 4 && IO.select([$stdin], nil, nil, 0.02)
        sequence << $stdin.getc.to_s
      end
      sequence
    end

    def handle_key(key)
      case key
      when "q", "\u0003"
        @quit = true
      when "\t", "\e[C", "\e[B"
        @tab = (@tab + 1) % TABS.size
      when "\e[Z", "\e[D", "\e[A"
        @tab = (@tab - 1) % TABS.size
      when /\A[1-#{TABS.size}]\z/
        @tab = key.to_i - 1
      when " "
        @paused = !@paused
        @paused ? @radar.pause! : @radar.resume!
      when "r"
        @next_at = Time.now
      when "l"
        Text.toggle
      end
    end
  end
end
