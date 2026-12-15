# riantr/IPTapDance（中文文档）

Windows 本地 IP 轮换与网络监控工具（MoonBit 实现）。每 N 分钟把本机 IPv4 地址改到一个
空闲地址上，切换前先扫描空闲地址；可选并行轮换 IPv6；附带 htop 风格的外联连接监控、
剪切板外传告警，以及基于 Windows 防火墙的远端端点 / 按进程入站阻断。

> 英文版见 `README.mbt.md`。

## 功能

- **IPv4 轮换**：默认每 2 分钟切换一次，切换前全段扫描空闲地址（ARP 缓存 + 并发 ICMP
  sweep + 逐地址 ping 三级探测，能识别 ICMP 静默但 ARP 在场的邻居）。
- **随机抽取**：优先随机探测空闲地址（默认最多 10 次），失败后自动走全量扫描，保证
  有界终止、不会死循环。
- **IPv6 双栈**：`--v6` 并行轮换 IPv6，自动探测当前 /64 前缀，在受限 IID 池内随机抽取；
  切换后 deprecate 旧的 SLAAC/临时地址；DAD 检查失败会自动临时关闭 dadtransmits 重试。
- **网络监控**：`--monitor` 提供 htop 式实时外联表（进程聚合、全局 TX/RX、上/下键
  选行、`k` 或 `F9` 手动 kill 进程），可与轮换并发运行（`--with-rotate`）。
- **剪切板外传告警**：检测到"读过剪贴板且有外联连接"的进程时整行标红（`CLIP` 标记），
  仅告警不自动 kill。
- **大流量标红**：全局 TX 超过阈值（默认 1 MB/s）时标红，用于发现录屏/大文件上传。
- **防火墙阻断**：
  - `--block-remote`：阻断到指定远端端点的出站 TCP（IPv6 需 `[addr]:port` 写法）；
  - `--block-inbound`：按 PID / 进程名 / exe 路径阻断特定进程的入站流量，进程重启
    仍然有效；路径不可读时降级为该进程当前监听端口规则；
  - `--unblock-*` 解除，`--list-blocks` 查看，`--block-keep` 保留现有连接。

## 环境要求

- Windows 10/11（netsh / PowerShell / Windows 防火墙）
- MoonBit 工具链（`moon` ≥ 0.1.20261126），或直接用 `moonx` 运行单文件版
- 修改 IP 或安装/移除防火墙规则需要**管理员终端**

## 快速开始

```powershell
# 原生构建
moon build --target native
./_build/native/debug/build/cmd/main/main.exe --with-rotate --interval 2 --v6-prefix auto

# 或免构建：moonx 单文件版（ipflip.mbtx 已随仓库提供）
moonx ipflip.mbtx --with-rotate --interval 2 --v6-prefix auto
```

常用模式：

```powershell
# 只扫描，随机抽一个空闲地址并打印（不修改系统）
moonx ipflip.mbtx --scan

# 全量占用表
moonx ipflip.mbtx --scan-all

# 单次轮换
moonx ipflip.mbtx --once

# 实时监控 + 轮换并发
moonx ipflip.mbtx --monitor --with-rotate

# 阻断外联端点（IPv6 必须方括号）
moonx ipflip.mbtx --block-remote "[240e:930:c300:100::98]:443"

# 阻断特定进程入站
moonx ipflip.mbtx --block-inbound wpscloudsvr
moonx ipflip.mbtx --block-inbound 11724
moonx ipflip.mbtx --block-inbound "C:\...\wpscloudsvr.exe"
```

## 配置选项

| 选项 | 说明 | 默认 |
| --- | --- | --- |
| `--iface` | 网卡名（传给 netsh） | `以太网` |
| `--prefix` | 网段前三段 | `192.168.1` |
| `--range` | 目标主机范围，如 `100-244`、`all` | 全段 `1-254` |
| `--start` / `--end` | 显式范围（可写完整 IP） | — |
| `--interval` | 轮换间隔（分钟） | `2` |
| `--sweep-timeout` | 单次 ICMP 超时（ms） | `200` |
| `--max-probes` | 随机探测预算 | `10` |
| `--block-duration` | 随机阻塞时长（s 或 s-s） | `5`（0=不阻塞） |
| `--block-interval` | 阻塞间隔（分钟） | `10` |
| `--v6` | 并行轮换 IPv6 | 关 |
| `--v6-prefix` | /64 前缀，`auto` 自动探测 | `auto` |
| `--v6-range` | IID 池（十进制或 0x/::） | `100-244` |
| `--monitor` | htop 式外联监控 | — |
| `--monitor-refresh` | 刷新间隔 | `1s` |
| `--monitor-scope` | `external` / `all` | `external` |
| `--with-rotate` | 监控中并发轮换（隐含 `--v6`） | — |
| `--clip-window` | 剪贴板读取回看窗口 | `15s` |
| `--tx-alert` | TX 标红阈值（0 关闭） | `1mb` |
| `--block-remote` | 阻断出站端点 | — |
| `--block-inbound` | 阻断进程入站 | — |
| `--dry-run` | 只扫描报告，不动网卡 | — |
| `--times` / `--once` | 轮换次数 / 单次 | `0`=永久 |

**等价写法**：`--opt=value`；`--range 100..244`（`- .. ~ :` 均可）；单位后缀
`ms/s/m/h`、`kb/mb/gb/bps`；`--block-remote` 支持逗号分隔列表或重复传参。

## 项目结构

```
config.mbt    配置模型与解析（范围、间隔、IPv6、监控、阻断）
shell.mbt     子进程封装、GBK 安全解码、管理员检测
scan.mbt      空闲地址发现（ARP / ICMP sweep / ping 回退、随机抽取、IPv6 IID 池）
adapter.mbt   netsh 读写 IPv4/IPv6、DNS、DAD、旧地址 deprecate
rotate.mbt    轮换主循环（扫描→选址→提交→随机阻塞）
monitor.mbt   htop 式外联监控、进程聚合、ANSI 渲染、键位、剪贴板/TX 告警
block.mbt     Windows 防火墙：远端端点规则、按进程入站规则、规则列举
log.mbt       日志（ipflip.log）与监控共享状态
cmd/main/     CLI 解析与分发
ipflip.mbtx   单文件 moonx 版（由上述模块拼接生成，勿手改）
```

运行时日志写入 `ipflip.log`（已在 `.gitignore` 中）。

## 已知限制

- IPv6 地址写入、DAD 状态查询、防火墙规则均需管理员权限；非管理员下
  `--dry-run` 可完整验证扫描与选址逻辑。
- `monitor` 中显示的 `?` 不是进程名，而是"PID 暂时解析不到"的占位符
  （进程在枚举与取名之间退出了），不能按字面阻断。
- 端口降级阻断规则是共享的：同一端口上其他程序也会被拦。
- 无可靠 per-process 网络字节计数器，TX 告警基于全局网卡速率。
