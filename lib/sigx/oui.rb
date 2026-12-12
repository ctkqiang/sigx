# frozen_string_literal: true

module Sigx
  # 内置的小型 OUI 表。未知前缀直接回退为原始三字节，
  # 这样异常引擎仍能跨观测比较厂商前缀，又不必打包数兆字节的厂商库。
  module OUI
    TABLE = {
      "F09FC2" => "Ubiquiti",
      "74ACB9" => "Ubiquiti",
      "0418D6" => "Ubiquiti",
      "B827EB" => "Raspberry Pi",
      "DCA632" => "Raspberry Pi",
      "E45F01" => "Raspberry Pi",
      "3C5AB4" => "Google",
      "F4F5D8" => "Google",
      "8C8590" => "Apple",
      "ACBC32" => "Apple",
      "A4C361" => "Apple",
      "001B77" => "Intel",
      "000C43" => "Ralink",
      "005056" => "VMware",
      "000C29" => "VMware",
      "001C14" => "VMware",
      "080027" => "VirtualBox",
      "00155D" => "Microsoft",
      "50C7BF" => "TP-Link",
      "002586" => "Netgear",
      "001E58" => "D-Link",
      "001A2B" => "ASUSTek",
      "24A43C" => "Ubiquiti"
    }.freeze

    module_function

    # 三字节前缀（大写），用于检测厂商变化。
    def prefix(bssid)
      octets = bssid.to_s.upcase.split(/[:\-]/)
      return nil unless octets.size >= 3

      octets[0, 3].join
    end

    # 本地管理位为 1 时返回 true（随机化 MAC）。
    def locally_administered?(bssid)
      first = bssid.to_s.split(/[:\-]/).first
      return false if first.nil? || first.empty?

      (first.to_i(16) & 0x02) != 0
    end

    def vendor(bssid)
      return nil if locally_administered?(bssid)

      TABLE.fetch(prefix(bssid), prefix(bssid))
    end

    # 比较同一 SSID 下 BSSID 时使用的稳定标识：全局管理地址按厂商前缀比较，
    # 随机化地址则统一归入 "local" 桶。
    def identity(bssid)
      return "local:#{bssid}" if locally_administered?(bssid)

      prefix(bssid) || bssid.to_s.upcase
    end
  end
end
