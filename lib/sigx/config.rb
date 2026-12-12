# frozen_string_literal: true

require "fileutils"

module Sigx
  # 统一管理路径与默认扫描参数。
  module Config
    DEFAULT_PORTS = [
      21, 22, 23, 25, 53, 80, 110, 135, 139, 143, 443, 445, 465, 587,
      993, 995, 1433, 1521, 2049, 2375, 3000, 3306, 3389, 5000, 5432,
      5900, 6379, 8000, 8080, 8443, 8888, 9000, 9090, 9200, 10000,
      11211, 27017
    ].freeze

    # `sigx scan --lan` 使用的小端口集，保证单轮扫描足够快。
    QUICK_PORTS = [21, 22, 23, 80, 443, 445, 8080, 8443].freeze

    # 出口检测时检查默认网关的端口。
    GATEWAY_PORTS = [22, 23, 80, 443, 8080, 8443].freeze

    module_function

    def data_dir
      path = ENV.fetch("SIGX_DATA_DIR") { File.join(Dir.home, ".local", "share", "sigx") }
      FileUtils.mkdir_p(path)
      path
    end

    def db_path
      ENV.fetch("SIGX_DB_PATH") { File.join(data_dir, "sigx.db") }
    end

    # 把 "22,80,443" 与 "1-1024" 这类写法解析成端口数组。
    def parse_ports(spec)
      return default_ports if spec.nil? || spec.to_s.strip.empty?

      ports = spec.to_s.split(",").flat_map do |token|
        token = token.strip
        next [] if token.empty?

        if (m = token.match(/\A(\d{1,5})-(\d{1,5})\z/))
          first = m[1].to_i
          last  = m[2].to_i
          raise Error, "端口范围无效：#{token}" if first < 1 || last > 65_535 || last < first

          (first..last).to_a
        elsif token.match?(/\A\d{1,5}\z/)
          value = token.to_i
          raise Error, "端口无效：#{token}" if value < 1 || value > 65_535

          [value]
        else
          raise Error, "端口片段无法解析：#{token}"
        end
      end.uniq

      raise Error, "未选择任何端口" if ports.empty?

      ports
    end

    def default_ports
      DEFAULT_PORTS
    end
  end
end
