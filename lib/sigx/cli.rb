# frozen_string_literal: true

require "json"
require "time"

module Sigx
  # Thor 命令行入口。
  class CLI < Thor
    class_option :fixture, type: :string,
                           desc: "离线运行用的 JSON fixture（spec/fixtures/*.json）"
    class_option :db, type: :string,
                      desc: "SQLite 路径（默认 ~/.local/share/sigx/sigx.db）"
    class_option :warnings, type: :boolean, default: true,
                            desc: "显示警告信息（--no-warnings 关闭）"

    def self.exit_on_failure?
      true
    end

    # Thor 自带的 help 输出是英文的 "Commands:/Options:"，这里整体替换为中文。
    def self.help(shell, _subcommand = false)
      shell.say "命令："
      commands.sort.each do |name, command|
        next if command.hidden?

        shell.say "  #{name.ljust(10)} #{command.description.lines.first.to_s.strip}"
      end
      shell.say ""
      shell.say "全局选项："
      class_options.sort.each do |_, option|
        shell.say "  #{option.usage.ljust(34)} #{option.description}"
      end
    end

    def self.command_help(shell, command_name)
      command = commands[command_name]
      if command.nil?
        shell.say "未知命令：#{command_name}"
        return
      end

      shell.say "用法： sigx #{command.usage}"
      shell.say "  #{command.description}"
      return if command.options.empty?

      shell.say ""
      shell.say "选项："
      command.options.sort.each do |_, option|
        line = "  #{option.usage}"
        line += "（默认：#{option.default}）" unless option.default.nil?
        shell.say "#{line.ljust(40)} #{option.description}"
      end
    end

    map %w[-v --version] => :version

    desc "version", "显示 sigx 版本"
    def version
      say "sigx #{Sigx::VERSION}"
    end

    desc "help [COMMAND]", "显示命令说明"
    def help(command = nil, subcommand = false)
      super
    end

    desc "tree", "打印全部命令"
    def tree
      say UI.pastel.bold("sigx 命令")
      self.class.commands.sort.each do |name, command|
        next if command.hidden?

        description = command.description.lines.first.to_s.strip
        say "  #{UI.pastel.cyan(name.ljust(10))} #{description}"
      end
    end

    desc "scan", "单轮侦察：Wi-Fi + 蜂窝基站，可选内网探测"
    option :lan, type: :boolean, default: false,
                 desc: "探测当前子网并做出口检测"
    option :location, type: :boolean, default: false,
                      desc: "附加 GPS 坐标（termux-location）"
    option :json, type: :boolean, default: false, desc: "输出 JSON 而非表格"
    option :ports, type: :string, desc: "--lan 使用的端口（如 22,80,443 或 1-1024）"
    def scan
      fixture = load_fixture
      db = open_db
      ports = options[:ports] ? Config.parse_ports(options[:ports]) : Config::QUICK_PORTS
      payload = run_pass(db, fixture,
                         lan: options[:lan], location: options[:location],
                         ports: ports)

      if options[:json]
        puts JSON.pretty_generate(payload)
      else
        render_scan(payload)
      end
      db.close
    end

    desc "tui", "全屏仪表盘：实时面板、键盘操作"
    option :interval, type: :numeric, default: 10, aliases: "-i",
                      desc: "两轮扫描之间的秒数"
    option :lan, type: :boolean, default: false, desc: "每轮探测子网"
    option :location, type: :boolean, default: false, desc: "附加 GPS 坐标"
    option :ports, type: :string, desc: "--lan 使用的端口（如 22,80,443 或 1-1024）"
    option :json, type: :boolean, default: false,
                  desc: "无 TTY 时：输出单轮 JSON 而非仪表盘"
    def tui
      fixture = load_fixture
      db = open_db
      ports = options[:ports] ? Config.parse_ports(options[:ports]) : Config::QUICK_PORTS
      runner = Runner.new(db: db, fixture: fixture, lan: options[:lan],
                          location: options[:location], ports: ports)

      if $stdin.tty? && $stdout.tty?
        Tui.new(runner: runner, db: db, interval: options[:interval]).run
      elsif options[:json]
        puts JSON.pretty_generate(runner.pass)
      else
        render_scan(runner.pass)
      end
    ensure
      db&.close
    end

    desc "watch", "持续轮询并实时告警（适合 tmux）"
    option :interval, type: :numeric, default: 10, aliases: "-i",
                      desc: "两轮扫描之间的秒数"
    option :count, type: :numeric, desc: "N 轮后停止（默认一直运行）"
    option :lan, type: :boolean, default: false, desc: "每轮探测子网"
    option :location, type: :boolean, default: false, desc: "附加 GPS 坐标"
    option :json, type: :boolean, default: false, desc: "每轮输出一行 JSON"
    def watch
      fixture = load_fixture
      db = open_db
      interval = [options[:interval].to_f, 1.0].max
      passes = 0

      say t("cli.watching", seconds: interval) if options[:warnings]

      loop do
        passes += 1
        payload = run_pass(db, fixture,
                           lan: options[:lan], location: options[:location],
                           ports: Config::QUICK_PORTS)

        if options[:json]
          puts JSON.generate(payload)
        else
          render_watch(payload)
        end

        break if options[:count] && passes >= options[:count]

        sleep interval
      end
    rescue Interrupt
      say "\n#{t('cli.stopped')}"
    ensure
      db&.close
    end

    desc "probe SUBNET", "对子网、地址段或主机做 TCP 连接与横幅扫描"
    option :ports, type: :string, desc: "端口（如 22,80,443 或 1-1024）"
    option :timeout, type: :numeric, default: Collectors::LanProbe::DEFAULT_TIMEOUT,
                     desc: "每次连接的超时秒数"
    option :banners, type: :boolean, default: true,
                     desc: "抓取开放端口的服务横幅"
    option :all, type: :boolean, default: false, desc: "包含关闭/过滤的结果"
    option :json, type: :boolean, default: false, desc: "输出 JSON 而非表格"
    option :location, type: :boolean, default: false, desc: "附加 GPS 坐标"
    def probe(subnet)
      fixture = load_fixture
      db = open_db
      ports = Config.parse_ports(options[:ports])
      warnings = []
      location = options[:location] ? fetch_location(fixture, warnings) : nil
      warnings.each { |message| warn_user(message) }

      rows = Collectors::LanProbe.new(fixture: fixture).probe(
        subnet, ports: ports, timeout: options[:timeout], banners: options[:banners]
      )

      persist_lan_hosts(db, rows, location)
      db.close

      open_rows = rows.select { |row| row[:state] == "open" }
      if options[:json]
        puts JSON.pretty_generate(
          "target" => subnet, "ports" => ports, "results" => rows,
          "open" => open_rows.size, "total" => rows.size
        )
        return
      end

      shown = options[:all] ? rows : open_rows
      if shown.empty?
        say t("cli.no_open_ports", n: rows.size)
      else
        say UI.host_table(shown)
      end
      closed = rows.count { |row| row[:state] == "closed" }
      filtered = rows.count { |row| row[:state] == "filtered" }
      say t("cli.probe_summary", n: rows.size, open: open_rows.size,
                                closed: closed, filtered: filtered)
    end

    desc "alerts", "查询已记录的异常"
    option :kind, type: :string, enum: %w[wifi cell network],
                  desc: "按类型过滤"
    option :severity, type: :string, enum: %w[high medium low info],
                      desc: "按严重级别过滤"
    option :since, type: :string,
                   desc: "只看该时间之后的告警：30m / 24h / 7d / ISO8601"
    option :limit, type: :numeric, default: 50, desc: "最大条数"
    option :json, type: :boolean, default: false, desc: "输出 JSON"
    def alerts
      db = open_db
      rows = db.anomalies(
        kind: options[:kind],
        severity: options[:severity],
        since: parse_since(options[:since]),
        limit: options[:limit]
      )
      db.close

      if options[:json]
        puts JSON.pretty_generate(rows)
        return
      end

      if rows.empty?
        say t("cli.no_anomalies")
      else
        say UI.alerts_table(rows)
        say t("cli.alert_count", n: rows.size)
      end
    end

    desc "export", "导出已存的侦察数据"
    option :format, type: :string, default: "json",
                    desc: "json、geojson 或 csv"
    option :output, aliases: "-o", type: :string,
                    desc: "输出文件（json/geojson）或目录（csv）"
    def export
      format = options[:format].to_s
      unless %w[json geojson csv].include?(format)
        raise Error, "不支持的格式 '#{format}'（可用 json、geojson 或 csv）"
      end

      db = open_db
      exporter = Exporters::Exporter.new(db)
      result = exporter.export(format: format, output: options[:output])
      db.close

      if format == "csv"
        Array(result).each { |path| say t("cli.wrote", path: path) }
      elsif options[:output]
        File.write(options[:output], result)
        say t("cli.wrote", path: options[:output])
      else
        puts result
      end
    end

    no_commands do
      def t(key, **vars)
        Text.t(key, **vars)
      end

      def load_fixture
        path = options[:fixture]
        return nil if path.nil? || path.to_s.strip.empty?

        Fixture.load(path)
      end

      def open_db
        Db.new(options[:db] || Config.db_path)
      end

      def fetch_location(fixture, warnings)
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

      def warn_user(message)
        say UI.pastel.yellow("! #{message}") if options[:warnings]
      end

      # 执行一轮完整流程：采集、探测、分析、入库。
      def run_pass(db, fixture, lan:, location:, ports:)
        Runner.new(db: db, fixture: fixture, lan: lan, location: location,
                   ports: ports).pass
      end

      def persist_lan_hosts(db, rows, location)
        rows.each do |row|
          next unless row[:state] == "open"

          db.insert_lan_host(row.merge(
                               lat: location&.dig(:lat),
                               lon: location&.dig(:lon)
                             ))
        end
      end

      def parse_since(value)
        return nil if value.nil? || value.to_s.strip.empty?

        text = value.to_s.strip
        if (m = text.match(/\A(\d+)([smhd])\z/))
          unit = { "s" => 1, "m" => 60, "h" => 3600, "d" => 86_400 }[m[2]]
          return (Time.now.utc - m[1].to_i * unit).iso8601
        end

        Time.parse(text).utc.iso8601
      rescue ArgumentError
        raise Error, "--since 无效：'#{value}'（可用 30m、24h、7d 或 ISO8601）"
      end

      def render_scan(payload)
        p = UI.pastel
        warn_user_list(payload["warnings"])

        if payload["wifi"].empty?
          say p.dim(t("cli.no_wifi"))
        else
          say p.bold(t("cli.wifi", n: payload["wifi"].size))
          say UI.wifi_table(payload["wifi"])
        end

        if payload["cells"].empty?
          say p.dim(t("cli.no_cells"))
        else
          say p.bold(t("cli.cells", n: payload["cells"].size))
          say UI.cell_table(payload["cells"])
        end

        render_lan(payload) if payload["lan_hosts"].any? || payload["egress"].any?

        if payload["location"]
          loc = payload["location"]
          say p.dim(t("cli.location", lat: loc[:lat], lon: loc[:lon],
                                         accuracy: loc[:accuracy], provider: loc[:provider]))
        end

        render_alerts(payload["anomalies"])
      end

      def render_lan(payload)
        p = UI.pastel
        open_rows = payload["lan_hosts"].select { |row| row[:state] == "open" }
        if open_rows.any?
          say p.bold(t("cli.lan", n: open_rows.size))
          say UI.host_table(open_rows)
        end

        payload["egress"].each do |check|
          ok = check["ok"]
          label = ok.nil? ? UI.pastel.dim("跳过") : (ok ? UI.pastel.green("正常") : UI.pastel.red("失败"))
          say "  #{label} #{check['name']}: #{check['detail']}"
        end
      end

      def render_alerts(anomalies)
        if anomalies.nil? || anomalies.empty?
          say UI.pastel.dim(t("cli.no_alerts"))
        else
          say UI.pastel.bold(t("cli.alerts", n: anomalies.size))
          anomalies.each { |alert| say "  #{UI.alert_line(alert)}" }
        end
      end

      def render_watch(payload)
        p = UI.pastel
        stamp = Time.now.strftime("%H:%M:%S")
        parts = ["无线=#{payload['wifi'].size}", "基站=#{payload['cells'].size}"]
        open_hosts = payload["lan_hosts"].count { |row| row[:state] == "open" }
        parts << "开放=#{open_hosts}" if payload["lan_hosts"].any?
        parts << "告警=#{payload['anomalies'].size}"
        say "#{p.dim(stamp)} #{parts.join(' ')}"

        warn_user_list(payload["warnings"])
        payload["anomalies"].each { |alert| say "  #{UI.alert_line(alert)}" }
      end

      def warn_user_list(warnings)
        return unless options[:warnings]

        Array(warnings).each { |message| say UI.pastel.yellow("! #{message}") }
      end
    end
  end
end
