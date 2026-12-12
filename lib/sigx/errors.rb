# frozen_string_literal: true

module Sigx
  # sigx 所有异常的基类。
  class Error < StandardError; end

  # termux-api 二进制缺失、权限被拒或超时。
  class TermuxError < Error; end

  # fixture 文件缺失、格式错误或缺少所需字段。
  class FixtureError < Error; end

  # 探测目标无效、范围过大或扫描失败。
  class ProbeError < Error; end
end
