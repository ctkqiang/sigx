# frozen_string_literal: true

module Sigx
  # 全应用共用的中文文案。TUI、CLI 和图表都从这里取字符串，统一术语与措辞。
  module Text
    STRINGS = {
      "tab.overview" => "总览",
      "tab.spectrum" => "频谱",
      "tab.radar" => "雷达",
      "tab.wifi" => "无线",
      "tab.cells" => "基站",
      "tab.lan" => "内网",
      "tab.alerts" => "告警",

      "state.scanning" => "扫描中…",
      "state.paused" => "已暂停",
      "state.next" => "%{n} 秒后扫描",
      "state.pass" => "第 %{n} 轮",
      "state.error" => "错误：%{message}",

      "footer.keys" => "q 退出 · tab/1-7 面板 · 空格 暂停 · r 立即扫描",
      "footer.compact" => "q 退出 · tab 面板 · 空格 暂停 · r 扫描",

      "label.location" => "定位",
      "label.connection" => "连接",
      "label.stored" => "已存",
      "label.last_pass" => "上次扫描",
      "label.egress" => "出口检测",
      "label.warnings" => "警告",

      "value.waiting" => "等待首轮扫描…",
      "value.no_location" => "未采集",
      "value.no_connection" => "未连接 Wi-Fi",
      "value.hidden_ssid" => "（隐藏 SSID）",
      "value.none_yet" => "暂无",
      "value.yes" => "是",
      "value.no" => "否",
      "value.ip" => "IP %{ip}",
      "value.gateway" => "网关 %{gw}",
      "value.stored" => "无线 %{wifi} · 基站 %{cells} · 内网 %{lan} · 告警 %{alerts}",
      "value.pass_duration" => "%{time}（%{seconds}s）",

      "section.top_contacts" => "最强信号",

      "empty.wifi" => "暂无 Wi-Fi 记录",
      "empty.cells" => "暂无基站记录",
      "empty.lan" => "无开放服务（加 --lan 探测子网）",
      "empty.alerts" => "暂无异常记录",
      "empty.spectrum" => "暂无频谱数据",
      "empty.radar" => "暂无目标 — 请先执行扫描",

      "th.bssid" => "BSSID",
      "th.ssid" => "SSID",
      "th.ch" => "信道",
      "th.freq" => "频率",
      "th.width" => "带宽",
      "th.sec" => "加密",
      "th.rssi" => "信号",
      "th.vendor" => "厂商",
      "th.radio" => "制式",
      "th.mcc" => "MCC",
      "th.mnc" => "MNC",
      "th.cid" => "CID",
      "th.tac" => "TAC",
      "th.signal" => "强度",
      "th.rsrp" => "RSRP",
      "th.reg" => "注册",
      "th.identity" => "运营商",
      "th.ip" => "IP",
      "th.port" => "端口",
      "th.service" => "服务",
      "th.banner" => "横幅",
      "th.time" => "时间",
      "th.sev" => "级别",
      "th.kind" => "类型",
      "th.title" => "标题",

      "spectrum.title" => "SDR 频谱 · 各信道功率",
      "spectrum.peak" => "峰值 %{value} dBm",
      "spectrum.floor" => "噪底 %{value} dBm",
      "spectrum.signals" => "%{n} 个信号",
      "spectrum.waterfall" => "瀑布图 · 新数据在上",

      "radar.title" => "战术 PPI · 态势图",
      "radar.contacts" => "%{n} 个目标",
      "radar.sweep" => "扫描 %{bearing}°",
      "radar.rings" => "距离环 %{values} dBm",
      "radar.tracks" => "最强目标",

      "signal.excellent" => "极佳",
      "signal.good" => "良好",
      "signal.fair" => "一般",
      "signal.weak" => "较弱",

      "cli.wifi" => "无线 (%{n})",
      "cli.cells" => "蜂窝 (%{n})",
      "cli.lan" => "内网（%{n} 个开放）",
      "cli.location" => "定位：%{lat}, %{lon} ±%{accuracy}m（%{provider}）",
      "cli.no_wifi" => "无线：无记录",
      "cli.no_cells" => "基站：无记录",
      "cli.alerts" => "告警（%{n}）",
      "cli.no_alerts" => "告警：无",
      "cli.no_anomalies" => "暂无异常记录",
      "cli.alert_count" => "%{n} 条告警",
      "cli.watching" => "每 %{seconds} 秒扫描一次 — Ctrl-C 停止",
      "cli.stopped" => "已停止",
      "cli.wrote" => "已写入 %{path}",
      "cli.no_open_ports" => "未发现开放端口（尝试 %{n} 次）",
      "cli.probe_summary" => "已扫描 %{n} 个探测 — 开放 %{open}，关闭 %{closed}，过滤 %{filtered}"
    }.freeze

    class << self
      # 取文案并做 %{name} 插值；缺失的键直接返回键名，渲染不会因此中断。
      def t(key, **vars)
        template = STRINGS.fetch(key, key)
        vars.empty? ? template : template % vars
      rescue KeyError, ArgumentError
        template
      end
    end
  end
end
