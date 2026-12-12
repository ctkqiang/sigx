# sigx

面向 Termux 的无线与网络侦察命令行工具，直接在 Android 上原生运行 ——
不需要外接硬件、不需要 root、不使用原始套接字。

sigx 通过标准 `termux-api` 命令采集 Wi-Fi 扫描、蜂窝基站与局域网服务横幅，
把结果存入本地 SQLite，并用启发式引擎标记邪恶双胞胎、加密降级、可疑制式降级、
异常小区、强制门户与明文出口劫持等问题。

所有采集器都接受 `--fixture <路径>` 形式的 JSON 模拟数据，因此整套工具可以在
Linux 与 macOS 上离线开发和测试。

界面、提示、告警与文档均为简体中文。

## 环境要求

- Ruby >= 3.0
- Android 端需要 [Termux](https://termux.dev)（请从 F-Droid 安装，不要用应用商店版本），
  以及同样来自 F-Droid 的 [Termux:API](https://github.com/termux/termux-api) 应用
  （两个应用必须同源安装，否则签名冲突）

## 作为 gem 安装

构建并安装到本机 RubyGems：

```sh
gem build sigx.gemspec
gem install ./sigx-0.1.0.gem
sigx version
```

如果提示权限不足，改用 `gem install --user-install ./sigx-0.1.0.gem`，并确认
`Gem.user_dir` 下的 `bin` 目录在 `PATH` 中（`ruby -e 'print Gem.user_dir'` 可查看）。

或者用 Makefile 一步完成（构建到 `pkg/` 再安装）：

```sh
make gem-install
```

安装后可以直接在任意目录使用 `sigx` 命令（开发时改动代码请用
`bundle exec bin/sigx` 或 `make run`，或重新 `make gem-install` 同步）：

```sh
sigx tui --location --lan
sigx scan --location
sigx alerts --since 24h
```

卸载：`gem uninstall sigx`。

如果已经发布到 RubyGems（`make gem-release` 或 `gem push pkg/sigx-0.1.0.gem`），
其他机器直接：

```sh
gem install sigx
```

> 注意：**目前还没有发布到 RubyGems**，所以现在执行 `gem install sigx` 会报
> `could not find gem sigx`。发布前请使用上面的本地 `.gem` 安装方式；发布后
> 该命令才会生效。

### 在 Termux 上本地安装 gem

```sh
pkg install -y ruby clang make libsqlite
git clone https://github.com/ctkqiang/sigx.git
cd sigx
gem build sigx.gemspec
gem install ./sigx-0.1.0.gem
sigx version
```

`sqlite3` 是原生扩展，安装时会本机编译，所以 Termux 上必须先装好 `clang` 与
`make`（见下一节）。

> 如果以前装过又卸载过 `sigx`，系统里可能残留一个找不到 gem 的启动器，执行
> `sigx` 会报 `can't find gem sigx ... (Gem::GemNotFoundException)`。
> 重新执行 `make gem-install`（或 `gem install ./sigx-0.1.0.gem`）覆盖安装即可；
> 必要时先 `gem uninstall sigx` 再重装。

### 发布到 RubyGems（让 `gem install sigx` 可用）

`gem install sigx` 读取的是 rubygems.org 上的公开 gem；只有执行过 `gem push`
之后才能这样安装。需要一个 RubyGems 账号并开启 MFA：
<https://rubygems.org/sign_up>。`sigx` 这个名字目前还没有被占用。

方式一：本机发布

```sh
gem signin
make gem-release        # 构建 pkg/sigx-0.1.0.gem 并 gem push
```

方式二：打标签，由 GitHub Actions 发布

1. 在 <https://rubygems.org/profile/api_keys> 生成 API key（勾选 `push_rubygem`）；
2. 仓库 Settings → Secrets and variables → Actions，新增 `RUBYGEMS_API_KEY`；
3. 推送标签：

```sh
git tag v0.1.0
git push origin v0.1.0
```

`.github/workflows/release.yml` 会运行测试、构建并推送 gem。发布完成后约一分钟：

```sh
gem install sigx
```

## 从源码安装（Termux）

```sh
pkg update && pkg upgrade -y
pkg install -y ruby clang make pkg-config git libsqlite openssl
pkg install -y termux-api

# 还必须安装 Termux:API 这个 Android 应用（同样来自 F-Droid）。
# 先验证桥接是否可用：
termux-wifi-scaninfo
termux-wifi-connectioninfo
termux-telephony-cellinfo
termux-location -p gps -r once

gem install bundler
git clone <仓库地址> sigx
cd sigx
bundle install
bundle exec bin/sigx version
```

`sqlite3` gem 在系统库缺失时会编译自带 SQLite，上面的 `clang` 与 `make` 就是
为此准备的。

如果原生扩展编译失败，执行 `pkg install -y binutils build-essential` 后重新
`bundle install`。

### 手机上的 TUI

```sh
bundle exec bin/sigx tui --location --lan
```

仪表盘每帧都会重新计算布局，因此旋转屏幕、双指缩放字号、弹出 Termux 扩展按键栏
都能自适应。雷达需要纵向空间，横屏效果最好。可以把 TUI 用到的按键加进
`~/.termux/termux.properties`，避免频繁调出软键盘：

```
extra-keys = [['TAB','ESC','CTRL','-'],['1','2','3','4','5','6','7','q']]
```

执行 `termux-reload-settings` 立即生效。Android 自带中文字体，中文界面无需额外
安装字体。

## 离线开发（Linux / macOS）

不需要 Termux，直接喂采集器 fixture JSON：

```sh
bundle exec bin/sigx scan --fixture spec/fixtures/scan_bundle.json --location --lan
bundle exec bin/sigx probe 10.0.0.0/24 --fixture spec/fixtures/lan_probe.json
bundle exec bin/sigx watch --count 3 --fixture spec/fixtures/scan_bundle.json
```

## 用法

### sigx tui

全屏仪表盘（`make run` 启动的就是它）。启动后立即扫描一轮，之后每隔
`--interval` 秒扫描一次，实时刷新七个面板：

| 按键 | 作用 |
| --- | --- |
| `q` / `Ctrl-C` | 退出（会恢复终端状态） |
| `Tab` / `→` / `↓` | 下一个面板 |
| `Shift-Tab` / `←` / `↑` | 上一个面板 |
| `1`–`7` | 跳到总览 / 频谱 / 雷达 / 无线 / 基站 / 内网 / 告警 |
| `空格` | 暂停或继续轮询（雷达扫描线一并冻结） |
| `r` | 立即扫描一轮 |

```sh
sigx tui --interval 10                    # 每 10 秒扫描 Wi-Fi + 基站
sigx tui --lan --location                 # 附带子网探测与 GPS 定位
sigx tui --fixture spec/fixtures/scan_bundle.json   # 完全离线
make run                                  # 等价的 Makefile 目标
```

顶部显示轮次、距下一轮的倒计时与上一轮耗时；当前页签是反色色块，底部是贴底的
反色状态栏。界面固定为简体中文，不提供 `--lang` / `SIGX_LANG` 切换。

终端窄于约 60 列时，页签与底栏会自动收成紧凑形式（`▸ 雷达 · 1 2 [3] 4 5 6 7`）；
窗口缩放、切换面板或轮询刷新时都会整屏重绘，不会留下残影或重复的状态栏。

各面板：

- **总览** —— 定位、连接、已存行数、出口检测结果、采集警告，以及本轮最强的
  几路信号。
- **频谱** —— SDR 风格的分信道功率柱状图，带 `dBm` 刻度、信道轴与下方滚动的
  瀑布图。柱子按功率着色（绿 → 黄 → 青 → 红）。
- **雷达** —— 全高战术 PPI：盲文点阵圆环（每个字符 2×4 个子点，圆环保持正圆）、
  外围罗盘刻度（`000`/`090`/`180`/`270`）、三道带 dBm 标注的距离环，以及由
  盲文点绘制的细波束和两道淡出余辉。波束扫过目标时目标闪白：
  ● = Wi-Fi、▲ = 基站、■ = 内网主机。方位来自标识符的稳定哈希，距离由信号
  强度映射，扫描区下方列出最强的三个目标。
- **无线 / 基站 / 内网** —— 本轮观测的表格。
- **告警** —— 已记录的异常历史，按严重级别着色。

所有面板都按显示宽度排版：中文字形按两格计算，因此在桌面终端和手机 Termux 上
中英文数字混排都能对齐。没有 TTY（管道、cron）时，`sigx tui` 会退化为单轮
渲染输出；加 `--json` 则输出 JSON。

### sigx scan

单轮扫描 Wi-Fi 与蜂窝基站，可选内网探测、出口检测与 GPS 标注：

```sh
sigx scan                                  # Wi-Fi + 基站
sigx scan --location                       # 附带 GPS 坐标
sigx scan --lan                            # 顺便探测当前 /24 并做出口检测
sigx scan --lan --ports 22,80,443          # 自定义内网探测端口
sigx scan --json                           # 机器可读输出
sigx scan --fixture spec/fixtures/wifi_scan.json
```

### sigx watch

持续轮询循环，适合 `tmux` / `termux-screen` 会话。发现新告警时立即打印；
相同告警六小时内只提示一次：

```sh
sigx watch --interval 10
sigx watch -i 30 --lan --location
sigx watch --count 5 --json                # 五轮后退出（便于脚本化）
```

### sigx probe

快速用户态异步 TCP 连接与横幅扫描，支持 CIDR、IP 地址段、简写范围或单台主机：

```sh
sigx probe 192.168.1.0/24
sigx probe 192.168.1.1-192.168.1.50 --ports 1-1024
sigx probe 192.168.1.1-80 --timeout 0.5
sigx probe router.local --json --all       # 包含关闭/过滤的结果
```

开放端口会连同横幅写入 `lan_hosts` 表。

### sigx alerts

按条件查询已记录的异常：

```sh
sigx alerts
sigx alerts --kind wifi --severity high
sigx alerts --since 24h --limit 100
sigx alerts --since 2026-12-01T00:00:00Z --json
```

### sigx export

导出侦察数据，便于制图或写报告：

```sh
sigx export --format geojson -o map.geojson   # 带 GPS 的记录转为点要素
sigx export --format json   -o dump.json      # 完整结构化导出
sigx export --format csv    -o ./export-dir   # 每张表一个 CSV
sigx export                                       # JSON 输出到 stdout
```

CSV 导出会在目标目录写入 `wifi_observations.csv`、`cell_observations.csv`、
`lan_hosts.csv` 与 `anomalies.csv`。

## fixture 格式

fixture 是一个 JSON 对象，各段均可省略：

```json
{
  "wifi":       [ { "BSSID": "...", "SSID": "...", "capabilities": "[WPA2-PSK-CCMP][ESS]", "frequency": 2437, "level": -60, "channelWidth": 0 } ],
  "cells":      [ { "type": "LTE", "mcc": "460", "mnc": "00", "cid": "29491234", "tac": "12841", "signalStrength": -85, "registered": true } ],
  "connection": { "ssid": "...", "bssid": "...", "ip": "192.168.43.77", "gateway": "192.168.43.1" },
  "location":   { "latitude": 31.23, "longitude": 121.47, "accuracy": 8.5, "provider": "gps" },
  "lan":        { "hosts": [ { "ip": "192.168.43.12", "port": 22, "state": "open", "service": "ssh", "banner": "SSH-2.0-OpenSSH_9.6" } ] },
  "egress":     [ { "name": "captive_portal", "ok": false, "severity": "high", "detail": "generate_204 returned HTTP 302" } ]
}
```

也接受裸 JSON 数组，由调用它的采集器自行解释
（例如 `--fixture spec/fixtures/wifi_scan.json`）。

自带 fixture 位于 `spec/fixtures/`：

| 文件 | 内容 |
| --- | --- |
| `wifi_scan.json` | `termux-wifi-scaninfo` 形状的扫描结果，包含一个邪恶双胞胎候选 |
| `cell_info.json` | NR / LTE / WCDMA / GSM 基站列表及邻区 |
| `wifi_connection.json` | 含网关的连接信息 |
| `location.json` | GPS 定位结果 |
| `lan_probe.json` | 预置的探测结果与出口检测 |
| `scan_bundle.json` | 上述内容合并，供完整离线运行 |

## 异常启发式

Wi-Fi（基线来自 SQLite 中的历史扫描）：

| 模式 | 级别 | 触发条件 |
| --- | --- | --- |
| `open_and_secured_same_ssid` | 高危 | 同一轮扫描中，同一 SSID 既有开放 BSSID 又有加密 BSSID |
| `security_downgrade` | 高危 | 已知 BSSID 原为 WPA2/WPA3，现在报开放 |
| `randomized_bssid_on_known_ssid` | 中危 | 历史上只用固化地址的 SSID 下出现本地管理地址 |
| `new_bssid_oui_for_known_ssid` | 中危 | 该 SSID 下出现从未见过的厂商前缀 |
| `rssi_jump` | 低危 | 同一 BSSID 两次观测间 RSSI 变化 ≥ 25 dB（中继/伪造迹象） |

蜂窝：

| 模式 | 级别 | 触发条件 |
| --- | --- | --- |
| `downgrade_to_2g` | 高危 | 基线为 LTE/5G，当前注册在 GSM/CDMA |
| `downgrade_to_3g` | 中危 | 基线为 LTE/5G，当前注册在 WCDMA |
| `unknown_cell_id_in_familiar_zone` | 中危/低危 | 曾见过的跟踪区内出现新的小区 ID |
| `strong_unregistered_tower` | 中危 | 未注册基站信号强于 -85 dBm |
| `no_serving_cell` | 中危 | 能看到邻区却没有任何注册小区（疑似伪基站） |

网络（出口检测）：

| 检测 | 级别 | 触发条件 |
| --- | --- | --- |
| DNS 检测 | 高危 | 域名解析到内网/回环地址（DNS 劫持） |
| 强制门户 | 高危 | `generate_204` 返回的不是 204 |
| 明文出口 | 高危 | 明文 HTTP 内容被篡改（透明拦截） |
| 网关 | 低危 | 默认网关暴露常见管理端口 |

## 目录结构

```
bin/sigx                              可执行文件
lib/sigx.rb                           统一 require
lib/sigx/cli.rb                       Thor 命令
lib/sigx/runner.rb                    单轮完整侦察（CLI 与 TUI 共用）
lib/sigx/tui.rb                       全屏仪表盘（原始终端模式 + ANSI 面板）
lib/sigx/spectrum.rb                  SDR 柱状频谱 + 瀑布图
lib/sigx/radar.rb                     盲文战术 PPI 雷达
lib/sigx/text.rb                      中文文案表
lib/sigx/db.rb                        SQLite 层（~/.local/share/sigx/sigx.db）
lib/sigx/config.rb                    路径与默认端口集
lib/sigx/command.rb                   带硬超时的 Open3 执行器
lib/sigx/fixture.rb                   JSON fixture 加载器
lib/sigx/oui.rb                       OUI 厂商与本地管理地址工具
lib/sigx/ui.rb                        tty-table / pastel 格式化
lib/sigx/collectors/wifi_collector.rb termux-wifi-scaninfo 解析
lib/sigx/collectors/cell_collector.rb termux-telephony-cellinfo 解析
lib/sigx/collectors/connection_collector.rb 连接信息 + 默认网关
lib/sigx/collectors/location_collector.rb   termux-location（gps/network 回退）
lib/sigx/collectors/lan_probe.rb      异步 TCP 扫描 + 出口检测
lib/sigx/analyzers/anomaly_engine.rb  异常启发式
lib/sigx/exporters/exporter.rb        json / geojson / csv
spec/fixtures/                        离线模拟数据
test/                                 minitest 测试（离线、基于 fixture）
.github/workflows/release.yml         推送 v* 标签时自动发布 gem
```

数据默认存放在 `~/.local/share/sigx/sigx.db`，可用 `SIGX_DATA_DIR`、
`SIGX_DB_PATH` 或 `--db <路径>` 覆盖。

## 优雅降级

- `termux-api` 缺失、权限被拒或卡住：跳过对应采集器并给出警告，其余流程继续。
- 没有 GPS 定位：记录照常入库，只是不带坐标，并打印警告。
- 未连接 Wi-Fi：跳过 `--lan` 并提示可手动执行 `sigx probe <子网>`。

## 开发

```sh
make install    # bundle install
make check      # 语法检查 + 测试（19 个用例）
make run        # 用 fixture 启动全屏 TUI（等同 make tui）
make help       # 列出全部目标
```

等价的原始命令：

```sh
bundle install
bundle exec rake            # 语法检查 + 测试
bundle exec rake test       # 只跑测试（19 个用例，离线、基于 fixture）
```

测试覆盖 fixture 加载、Wi-Fi/基站解析、SQLite 往返、邪恶双胞胎检测与去重、
GeoJSON 导出、离线探测、频谱与雷达渲染、中文文案与 CJK 宽度处理，以及一个
PTY 驱动的 TUI 会话（遍历全部面板、干净退出）。

## 授权使用

sigx 只用于你拥有或已获得明确书面授权的网络与设备。被动 Wi-Fi/基站观测在多数
司法辖区是允许的，但内网探测（`--lan`、`probe`）会主动连接目标主机，可能触发
告警或违反当地法律。使用前请确认授权范围，风险自负。
