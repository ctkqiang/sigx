# frozen_string_literal: true

require "ipaddr"
require "resolv"
require "socket"

module Sigx
  module Collectors
    # 用户态异步 TCP 连接扫描器，附带强制门户与出口泄漏检测。
    # 全部走普通 socket：不需要原始套接字、不需要 root、不依赖 nmap。
    class LanProbe
      MAX_HOSTS = 1024
      DEFAULT_TIMEOUT = 1.0
      DEFAULT_CONCURRENCY = 256
      BANNER_TIMEOUT = 1.2
      BANNER_LIMIT = 512
      HTTP_BODY_LIMIT = 8192

      PORT_SERVICES = {
        21 => "ftp", 22 => "ssh", 23 => "telnet", 25 => "smtp", 53 => "dns",
        80 => "http", 110 => "pop3", 135 => "msrpc", 139 => "netbios-ssn",
        143 => "imap", 443 => "https", 445 => "smb", 465 => "smtps",
        587 => "submission", 993 => "imaps", 995 => "pop3s",
        1433 => "mssql", 1521 => "oracle", 2049 => "nfs", 2375 => "docker",
        3000 => "http-alt", 3306 => "mysql", 3389 => "rdp", 5000 => "http-alt",
        5432 => "postgres", 5900 => "vnc", 6379 => "redis", 8000 => "http-alt",
        8080 => "http-proxy", 8443 => "https-alt", 8888 => "http-alt",
        9000 => "http-alt", 9090 => "http-alt", 9200 => "elasticsearch",
        10000 => "http-alt", 11211 => "memcached", 27017 => "mongodb"
      }.freeze

      # 会对 HTTP 请求作出响应的明文端口。
      HTTP_PORTS = [
        80, 81, 591, 3000, 5000, 8000, 8008, 8080, 8081, 8088, 8888,
        9000, 9090, 10000
      ].freeze

      def initialize(fixture: nil, concurrency: DEFAULT_CONCURRENCY)
        @fixture = fixture
        @concurrency = concurrency
      end

      # 扫描目标可以是 CIDR、"a.b.c.d-e.f.g.h" 地址段、"a.b.c.d-50" 简写、
      # 单个 IP 或主机名。每个主机/端口尝试返回一条记录。
      def probe(target, ports: Config.default_ports, timeout: DEFAULT_TIMEOUT, banners: true)
        fixture_hosts = @fixture&.lan_hosts
        return Array(fixture_hosts).map { |host| normalize_fixture_host(host) } if fixture_hosts

        hosts = expand_target(target)
        scan(hosts, ports: ports, timeout: timeout, banners: banners)
      end

      # 针对当前所连网络做强制门户、DNS 劫持、明文流量拦截与网关暴露检测。
      def check_egress(connection)
        if @fixture
          canned = @fixture.egress
          return canned if canned.is_a?(Array)

          return [{
            "name" => "出口检测", "ok" => nil, "severity" => "info",
            "detail" => "已跳过：fixture 模式且没有 'egress' 段"
          }]
        end

        checks = []
        checks << dns_check
        checks << captive_check
        checks << plain_http_check
        checks.concat(gateway_checks(connection))
        checks
      end

      private

      def expand_target(spec)
        value = spec.to_s.strip
        raise ProbeError, "目标为空" if value.empty?

        hosts =
          if value.include?("/")
            cidr_expand(value)
          elsif (m = value.match(/\A(\d+\.\d+\.\d+\.\d+)\s*-\s*(\d+\.\d+\.\d+\.\d+)\z/))
            range_expand(m[1], m[2])
          elsif (m = value.match(/\A(\d+\.\d+\.\d+\.)(\d+)\s*-\s*(\d+)\z/))
            first = m[2].to_i
            last = m[3].to_i
            raise ProbeError, "地址段无效：#{value}" if last < first || last > 255

            (first..last).map { |i| "#{m[1]}#{i}" }
          else
            [value]
          end

        if hosts.size > MAX_HOSTS
          raise ProbeError, "目标展开为 #{hosts.size} 个主机（上限 #{MAX_HOSTS}）"
        end

        hosts
      end

      def cidr_expand(value)
        addr = IPAddr.new(value)
        raise ProbeError, "仅支持 IPv4 目标：#{value}" unless addr.ipv4?

        range = addr.to_range
        ensure_host_count!(range.last.to_i - range.first.to_i + 1, value)
        range.map(&:to_s)
      rescue IPAddr::InvalidAddressError
        raise ProbeError, "目标无效：#{value}"
      end

      def range_expand(first_spec, last_spec)
        first = IPAddr.new(first_spec)
        last = IPAddr.new(last_spec)
        unless first.ipv4? && last.ipv4?
          raise ProbeError, "仅支持 IPv4 目标：#{first_spec}-#{last_spec}"
        end
        raise ProbeError, "地址段无效：#{first_spec}-#{last_spec}" if last.to_i < first.to_i

        ensure_host_count!(last.to_i - first.to_i + 1, "#{first_spec}-#{last_spec}")
        (first.to_i..last.to_i).map { |i| IPAddr.new(i, Socket::AF_INET).to_s }
      rescue IPAddr::InvalidAddressError
        raise ProbeError, "地址段无效：#{first_spec}-#{last_spec}"
      end

      def ensure_host_count!(count, target)
        return if count <= MAX_HOSTS

        raise ProbeError, "目标展开为 #{count} 个主机（上限 #{MAX_HOSTS}）：#{target}"
      end

      def scan(hosts, ports:, timeout:, banners:)
        results = []
        connecting = {}
        banner_wait = {}
        queue = hosts.product(ports).each
        exhausted = false

        loop do
          unless exhausted
            while connecting.size + banner_wait.size < @concurrency
              pair = begin
                queue.next
              rescue StopIteration
                exhausted = true
                nil
              end
              break if pair.nil?

              start_connection(pair[0], pair[1], timeout, banners,
                               connecting, banner_wait, results)
            end
          end

          reap_expired(connecting, banner_wait, results)
          break if connecting.empty? && banner_wait.empty?

          wait = next_wait(connecting, banner_wait)
          ready_read, ready_write = IO.select(banner_wait.keys, connecting.keys, nil, wait)

          Array(ready_write).each do |sock|
            state = connecting.delete(sock)
            next unless state

            error = socket_error(sock)
            if error != 0
              safe_close(sock)
              results << row(state, "closed", error: errno_message(error))
              next
            end

            handle_connected(sock, state, banner_wait, results)
          end

          Array(ready_read).each do |sock|
            state = banner_wait[sock]
            next unless state

            read_banner(sock, state, banner_wait, results)
          end
        end

        results
      end

      def start_connection(ip, port, timeout, banners, connecting, banner_wait, results)
        state = {
          ip: ip, port: port, banners: banners,
          deadline: monotonic + timeout, banner: +"", http: false
        }

        begin
          address = resolve(ip)
        rescue ProbeError => e
          results << row(state, "closed", error: e.message)
          return
        end

        sock = Socket.new(Socket::AF_INET, Socket::SOCK_STREAM, 0)
        begin
          rc = sock.connect_nonblock(Socket.sockaddr_in(port, address), exception: false)
          if rc == 0
            handle_connected(sock, state, banner_wait, results)
          else
            connecting[sock] = state
          end
        rescue SystemCallError => e
          safe_close(sock)
          results << row(state, "closed", error: "#{e.class}: #{e.message}")
        end
      end

      def handle_connected(sock, state, banner_wait, results)
        if state[:banners]
          state[:deadline] = monotonic + BANNER_TIMEOUT
          state[:http] = HTTP_PORTS.include?(state[:port])
          if state[:http]
            begin
              sock.write_nonblock(http_request(state[:ip]))
            rescue IO::WaitWritable, SystemCallError
              nil
            end
          end
          banner_wait[sock] = state
        else
          safe_close(sock)
          results << row(state, "open")
        end
      end

      def read_banner(sock, state, banner_wait, results)
        chunk =
          begin
            sock.read_nonblock(1024, exception: false)
          rescue SystemCallError, IOError
            nil
          end

        case chunk
        when :wait_readable
          nil
        when nil, ""
          banner_wait.delete(sock)
          finish_banner(sock, state, results)
        else
          state[:banner] << chunk
          done =
            if state[:banner].bytesize >= BANNER_LIMIT
              true
            elsif state[:http]
              false
            else
              state[:banner].include?("\n")
            end
          if done
            banner_wait.delete(sock)
            finish_banner(sock, state, results)
          end
        end
      end

      def finish_banner(sock, state, results)
        banner = sanitize(state[:banner])
        safe_close(sock)
        results << row(state, "open",
                       banner: banner.empty? ? nil : banner,
                       service: service_for(state[:port], banner))
      end

      def reap_expired(connecting, banner_wait, results)
        now = monotonic

        connecting.keys.each do |sock|
          state = connecting[sock]
          next if now < state[:deadline]

          connecting.delete(sock)
          safe_close(sock)
          results << row(state, "filtered")
        end

        banner_wait.keys.each do |sock|
          state = banner_wait[sock]
          next if now < state[:deadline]

          banner_wait.delete(sock)
          finish_banner(sock, state, results)
        end
      end

      def next_wait(connecting, banner_wait)
        deadlines = (connecting.values + banner_wait.values).map { |s| s[:deadline] - monotonic }
        return 0.05 if deadlines.empty?

        [[deadlines.min, 0.25].min, 0.0].max
      end

      def row(state, status, banner: nil, service: nil, error: nil)
        {
          ip: state[:ip],
          port: state[:port],
          state: status,
          service: service || PORT_SERVICES[state[:port]],
          banner: banner,
          error: error,
          observed_at: Time.now.utc.iso8601
        }
      end

      def resolve(ip)
        return ip if ip.match?(/\A\d{1,3}(\.\d{1,3}){3}\z/)

        Resolv.getaddress(ip)
      rescue Resolv::ResolvError
        raise ProbeError, "无法解析主机：#{ip}"
      end

      def socket_error(sock)
        sock.getsockopt(Socket::SOL_SOCKET, Socket::SO_ERROR).int
      rescue SystemCallError
        0
      end

      def errno_message(error)
        SystemCallError.new(error).message
      rescue StandardError
        "socket 错误 #{error}"
      end

      def safe_close(sock)
        sock.close
      rescue IOError
        nil
      end

      def monotonic
        Process.clock_gettime(Process::CLOCK_MONOTONIC)
      end

      def sanitize(banner)
        banner.gsub(/[^\x20-\x7E\r\n\t]/, " ").gsub(/\s+/, " ").strip[0, 300]
      end

      def service_for(port, banner)
        return "http" if banner.match?(%r{\AHTTP/\d})
        return "ssh" if banner.start_with?("SSH-")
        return "ftp" if banner.match?(/\A220 .*FTP/i)
        return "smtp" if banner.start_with?("220")
        return "pop3" if banner.start_with?("+OK")
        return "imap" if banner.start_with?("* OK")

        PORT_SERVICES[port] || "unknown"
      end

      def http_request(host)
        "GET / HTTP/1.0\r\nHost: #{host}\r\nUser-Agent: sigx/#{Sigx::VERSION}\r\n" \
        "Accept: */*\r\nConnection: close\r\n\r\n"
      end

      def normalize_fixture_host(host)
        return host unless host.is_a?(Hash)

        {
          ip: host["ip"],
          port: host["port"],
          state: host["state"] || "open",
          service: host["service"],
          banner: host["banner"],
          error: host["error"],
          observed_at: host["observed_at"] || Time.now.utc.iso8601
        }
      end

      def dns_check
        name = "connectivitycheck.gstatic.com"
        records = Resolv::DNS.open do |dns|
          dns.getresources(name, Resolv::DNS::Resource::IN::A).map { |r| r.address.to_s }
        end

        if records.empty?
          { "name" => "DNS 检测", "ok" => false, "severity" => "medium",
            "detail" => "#{name} 未返回 A 记录" }
        elsif records.any? { |addr| private_address?(addr) }
          { "name" => "DNS 检测", "ok" => false, "severity" => "high",
            "detail" => "#{name} 解析到内网地址 " \
                        "#{records.join('、')} — 疑似 DNS 劫持" }
        else
          { "name" => "DNS 检测", "ok" => true, "severity" => "info",
            "detail" => "#{name} → #{records.first}" }
        end
      rescue Resolv::ResolvError, SystemCallError, IOError => e
        { "name" => "DNS 检测", "ok" => false, "severity" => "medium",
          "detail" => "DNS 解析失败：#{e.class}: #{e.message}" }
      end

      def captive_check
        host = "connectivitycheck.gstatic.com"
        status, body = http_get(host, "/generate_204")

        if status.nil?
          { "name" => "强制门户", "ok" => false, "severity" => "medium",
            "detail" => "HTTP 连通性检测失败（无出口或被拦截）" }
        elsif status == 204
          { "name" => "强制门户", "ok" => true, "severity" => "info",
            "detail" => "generate_204 返回 204 — 可直接访问互联网" }
        else
          title = body[%r{<title>([^<]+)</title>}i, 1]
          detail = "generate_204 返回 HTTP #{status}"
          detail += " (#{title.strip})" if title
          detail += " — 强制门户或流量拦截"
          { "name" => "强制门户", "ok" => false, "severity" => "high",
            "detail" => detail }
        end
      rescue SystemCallError, SocketError, IOError => e
        { "name" => "强制门户", "ok" => false, "severity" => "medium",
          "detail" => "HTTP 连通性检测失败：#{e.class}: #{e.message}" }
      end

      def plain_http_check
        host = "www.example.com"
        status, body = http_get(host, "/")

        if status.nil?
          { "name" => "明文出口", "ok" => false, "severity" => "medium",
            "detail" => "到 #{host} 的明文 HTTP 请求失败" }
        elsif status == 200 && body.include?("Example Domain")
          { "name" => "明文出口", "ok" => true, "severity" => "info",
            "detail" => "明文 HTTP 出口正常" }
        else
          { "name" => "明文出口", "ok" => false, "severity" => "high",
            "detail" => "到 #{host} 的明文 HTTP 返回 #{status} 且内容异常" \
                        " — 网络正在拦截未加密流量" }
        end
      rescue SystemCallError, SocketError, IOError => e
        { "name" => "明文出口", "ok" => false, "severity" => "medium",
          "detail" => "明文 HTTP 检测失败：#{e.class}: #{e.message}" }
      end

      def gateway_checks(connection)
        gateway = connection.is_a?(Hash) ? (connection["gateway"] || connection[:gateway]) : nil
        return [] if gateway.nil? || gateway.to_s.empty?

        ports = Config::GATEWAY_PORTS
        open_rows = scan([gateway.to_s], ports: ports, timeout: 1.0, banners: false)
                 .select { |r| r[:state] == "open" }

        if open_rows.empty?
          [{ "name" => "网关", "ok" => true, "severity" => "info",
             "detail" => "网关 #{gateway} 未暴露常见管理端口" }]
        else
          exposed = open_rows.map { |r| "#{r[:port]}/#{r[:service]}" }.join(", ")
          [{ "name" => "网关", "ok" => false, "severity" => "low",
             "detail" => "网关 #{gateway} 暴露了 #{exposed}" }]
        end
      end

      # 极简 HTTP/1.0 客户端，避免引入额外依赖。
      def http_get(host, path, port: 80, timeout: 4)
        buffer = +""
        status = nil

        Socket.tcp(host, port, connect_timeout: timeout) do |sock|
          sock.write(http_request(host).sub(%r{GET / }, "GET #{path} "))
          deadline = monotonic + timeout

          while buffer.bytesize < HTTP_BODY_LIMIT
            remaining = deadline - monotonic
            break if remaining <= 0

            ready = IO.select([sock], nil, nil, remaining)
            break if ready.nil?

            chunk = sock.read_nonblock(2048, exception: false)
            case chunk
            when :wait_readable
              next
            when nil, ""
              break
            else
              buffer << chunk
            end
          end
        end

        status = buffer[%r{\AHTTP/\d(?:\.\d)? (\d{3})}, 1].to_i if buffer.match?(/\AHTTP\//)
        [status.zero? ? nil : status, buffer]
      end

      def private_address?(addr)
        ip = IPAddr.new(addr)
        ip.private? || ip.loopback? || ip.link_local?
      rescue IPAddr::InvalidAddressError
        false
      end
    end
  end
end
