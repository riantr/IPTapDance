# riantr/IPTapDance（中文文档）

Windows 本地 IP 轮换与网络监控工具（MoonBit 实现）。默认每分钟把本机 IPv4 与 IPv6
地址轮换到空闲地址，并在每轮先随机暂停 50ms（动态阻塞）；附带 htop 风格的外联连接监控、
剪切板外传告警，基于 Windows 防火墙的远端端点 / 按进程入站阻断，以及系统级局域网隐身。

> **范围说明**：默认的 IPv4/IPv6 轮换只改变本机在局域网内的地址（netsh）；由于路由器的
> NAT44/NAT66，网站看到的外网出口 IP 不会随之改变。需要改变对外出口 IP 时，请使用
> 「外网出口轮换框架」（`--rotate-cmd` + `--egress-url`）。

许可协议：MIT（详见仓库根目录 `LICENSE`）。

> Mooncakes 默认 README 见 `README.mbt.md`（正文相同）。

## 功能

- **IPv4 轮换**：默认每 1 分钟切换一次，切换前全段扫描空闲地址（ARP 缓存 + 并发 ICMP
  sweep + 逐地址 ping 三级探测，能识别 ICMP 静默但 ARP 在场的邻居）。
- **随机抽取**：优先随机探测空闲地址（默认最多 10 次），失败后自动走全量扫描，保证
  有界终止、不会死循环。
- **动态阻塞**：默认每分钟暂停 50ms（`--block-duration` / `--block-interval`，
  可传范围做随机抽样，`--no-block` 关闭）。
- **IPv6 双栈**：默认与 IPv4 并行轮换 IPv6（`--no-v6` 关闭），自动探测当前 /64 前缀，在受限 IID 池内随机抽取；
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
- **局域网隐身（系统级）**：`--lan-stealth` 对 LocalSubnet 添加入站阻断规则
  （ICMPv4/ICMPv6 echo、TCP 137-139/445/5357/5358、UDP 137-139/5353/5355/1900/3702），
  停止并禁用网络发现相关服务（SSDP/UPnP/FDResPub/fdPHost），并把各接口的 NetBIOS over
  TCP/IP 设为禁用；`--lan-stealth-off` 删除规则并按 `ipflip-stealth.state` 精确恢复
  服务启动类型与 NetBIOS 设置。
- **外网出口轮换框架（可插拔）**：`--rotate-cmd <命令>` 每轮先执行一次你提供的出口切换命令
  （代理切换、拨号重拨、多线切换脚本等，经 PowerShell 执行），再用 `--egress-url <url>`
  （返回纯文本 IP 的回显服务，如 `https://api.ipify.org`）读取当前公网出口 IP，并在
  `ipflip.log` 记录 `egress: changed A -> B` / `egress: unchanged`；`--once` / `--times` /
  `--interval` 与轮换循环一致。该模式不修改本机局域网地址，也不需要管理员权限。

## 环境要求

- Windows 10/11（netsh / PowerShell / Windows 防火墙）
- MoonBit 工具链（`moon` ≥ 0.1.20261126），或直接用 `moonx` 运行 Mooncakes 包 / 单文件版
- 修改 IP、安装/移除防火墙规则或开启/关闭局域网隐身需要**管理员终端**

## 快速开始

```powershell
# 从 Mooncakes 运行（需管理员终端；默认即开启 IPv4+IPv6 每分钟轮换 + 每轮 50ms 阻塞）
moonx riantr/IPTapDance@latest

# 原生构建（默认行为相同）
moon build --target native
./_build/native/debug/build/IPTapDance.exe

# 或免构建：moonx 单文件版（ipflip.mbtx 已随仓库提供，默认行为相同）
moonx ipflip.mbtx
```

默认行为可用参数覆盖，例如还原成旧的 IPv4 慢速模式：
`moonx riantr/IPTapDance@latest --no-v6 --interval 2 --block-duration 5s --block-interval 10m`。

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

# 开启/关闭系统级局域网隐身（需管理员）
moonx ipflip.mbtx --lan-stealth
moonx ipflip.mbtx --lan-stealth-off
```

## 外网出口轮换（通用框架）

默认的 `netsh` 轮换只改本机在局域网内的地址，网站看到的出口 IP 由路由器 / NAT 决定，不会变化。
要改变对端看到的 IP，用 `--rotate-cmd` 接入真实的出口切换方式（代理池、拨号重拨、多线等）：

```powershell
# 只检查当前公网出口 IP（跑一轮后退出）
moonx ipflip.mbtx --egress-url https://api.ipify.org --once

# 每轮先执行切换命令，再验证出口 IP 是否变化（每轮 2 分钟，共 5 轮）
moonx ipflip.mbtx --egress-url https://api.ipify.org --rotate-cmd "C:\path\switch-egress.ps1" --interval 2 --times 5
```

- `--rotate-cmd` 经 PowerShell（`powershell -NoProfile -NonInteractive -Command ...`）执行，
  命令需自行完成实际切换（切换系统代理、调用 `rasdial` 重拨、调用路由器重拨接口等）；
- `--egress-url` 需返回纯文本 IPv4/IPv6。探测优先 PowerShell `Invoke-WebRequest`（走系统/WinINET
  代理设置），仅当它失败时才回退 `curl.exe`（不读系统代理，只认 `http_proxy`/`https_proxy` 环境变量）；
  因此 `--rotate-cmd` 必须切到探测可见的出口（系统代理、路由/拨号/VPN、多线等）——只对 curl 可见的
  代理，或在 `--rotate-cmd` 子进程里设置的环境变量，都会被记成 `unchanged`；
- 该模式不修改本机局域网地址，通常不需要管理员权限（切换命令自身若需提权由它自行处理）；
- `--dry-run` 不执行切换命令（只记录 would run），仍执行回显检查；
- `--once` / `--times N` 按循环轮数计（每轮执行一次切换命令并校验一次），不是按检测到的 IP 变化次数计。

## 常驻运行（moonx，推荐方式）

以管理员 PowerShell 启动一次，`moonx riantr/IPTapDance@latest` 作为常驻进程运行：
每 60 秒先暂停 50ms，再轮换 IPv4 + IPv6 各一个地址。

```powershell
# 启动：先卸载旧的 IPTapDanceBlock 计划任务，再在后台拉起 moonx（UAC 会弹一次）
powershell -ExecutionPolicy Bypass -File scripts\start-moonx-rotate.ps1

# 只轮换 IPv4 时加 -NoV6
powershell -ExecutionPolicy Bypass -File scripts\start-moonx-rotate.ps1 -NoV6

# 停止
powershell -ExecutionPolicy Bypass -File scripts\stop-moonx-rotate.ps1
```

- `scripts\moonx-rotate-supervisor.ps1` 是后台守护进程：moonx 若意外退出，10 秒后自动重启
  （30 秒内反复退出会退避重试），因此不再需要每分钟拉起的计划任务；
- 工作目录为仓库根目录，程序日志仍写入 `ipflip.log`；守护进程自身日志在 `moonx-rotate.log`；
- 默认不随开机自启；需要开机即跑时，把启动脚本放进开机启动项，或改用下面的计划任务模式。

### 监控效果

```powershell
# 每分钟采样一次，写入 moonx-monitor.csv：
# moonx 是否存活 / ipflip.log 行数与最新时间戳 / 当前 IPv4 与 IPv6 / 日志停滞秒数
powershell -ExecutionPolicy Bypass -File scripts\watch-moonx-rotate.ps1 -Minutes 30
```

日志停滞超过 300s 会在 `note` 列标记 `log_stale_..._suspected_hang`，用来发现
Wasm 运行时卡死（进程还在但不再推进）。正常时每分钟一组：

```
block: pausing 50ms -> pick/changed -> 192.168.1.x -> v6 pick/v6 changed -> done: 2 change(s)
```

## 计划任务模式（备用：每分钟单次执行）

只有需要"开机即跑、不依赖登录会话"时才用；仓库仍保留安装/卸载脚本（管理员）：

```powershell
powershell -ExecutionPolicy Bypass -File scripts\install-minute-task.ps1        # 注册（默认含 IPv6）
powershell -ExecutionPolicy Bypass -File scripts\install-minute-task.ps1 -NoV6  # 只轮换 IPv4
powershell -ExecutionPolicy Bypass -File scripts\uninstall-minute-task.ps1      # 卸载
```

该模式用 `--once --block-duration 50ms --block-interval 0` 每分钟拉起一次单轮执行，
规避长驻循环里 `@async.sleep(60s)` 偶发卡死；不要与上面的常驻运行同时启用。

## 配置选项

| 选项 | 说明 | 默认 |
| --- | --- | --- |
| `--iface` | 网卡名（传给 netsh） | `以太网` |
| `--prefix` | 网段前三段 | `192.168.1` |
| `--range` | 目标主机范围，如 `100-244`、`all` | 全段 `1-254` |
| `--start` / `--end` | 显式范围（可写完整 IP） | — |
| `--interval` | 轮换间隔（分钟） | `1` |
| `--sweep-timeout` | 单次 ICMP 超时（ms） | `200` |
| `--max-probes` | 随机探测预算 | `10` |
| `--block-duration` | 随机阻塞时长（ms/s 及范围） | `50ms`（0=不阻塞） |
| `--block-interval` | 阻塞间隔（分钟） | `1` |
| `--v6` | 并行轮换 IPv6（默认开启，`--no-v6` 关闭） | 开 |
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
| `--lan-stealth` | 开启系统级局域网隐身（LocalSubnet 规则 + 禁用发现服务/NetBIOS） | — |
| `--lan-stealth-off` | 撤销隐身并按状态文件恢复服务/NetBIOS | — |
| `--egress-url` | 外网出口回显 URL（纯文本 IP），进入出口轮换模式 | — |
| `--rotate-cmd` | 每轮执行的出口切换命令（PowerShell） | — |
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
stealth.mbt   系统级局域网隐身：LocalSubnet 入站规则、发现服务/NetBIOS 开关与状态恢复
egress.mbt    外网出口轮换框架：--rotate-cmd 切换命令钩子与 --egress-url 回显校验
log.mbt       日志（ipflip.log）与监控共享状态
main.mbt      CLI 解析与分发（根包可执行入口，moonx 坐标 riantr/IPTapDance）
ipflip.mbtx   单文件 moonx 版（由上述模块拼接生成，勿手改）
scripts/      启动/停止/守护/监控脚本（moonx 常驻运行）与计划任务兜底脚本
```

运行时日志写入 `ipflip.log`（已在 `.gitignore` 中）。

## 已知限制

- IPv6 地址写入、DAD 状态查询、防火墙规则均需管理员权限；非管理员下
  `--dry-run` 可完整验证扫描与选址逻辑。
- `monitor` 中显示的 `?` 不是进程名，而是"PID 暂时解析不到"的占位符
  （进程在枚举与取名之间退出了），不能按字面阻断。
- 端口降级阻断规则是共享的：同一端口上其他程序也会被拦。
- 无可靠 per-process 网络字节计数器，TX 告警基于全局网卡速率。
- 局域网隐身无法屏蔽 ARP（Windows 防火墙不处理 ARP），局域网主机仍可通过 ARP 看到本机 MAC。
- 隐身恢复依赖工作目录下的 `ipflip-stealth.state`：开启与关闭需在同一工作目录执行（经 UAC
  提权启动的进程默认工作目录常是 `C:\Windows\System32`，请先 `cd` 到目标目录）；
  该文件缺失时 `--lan-stealth-off` 只删除防火墙规则，不会改动服务启动类型或 NetBIOS 设置。
- 隐身停用发现服务/禁用 NetBIOS 需要管理员权限；NetBIOS 注册表改动可能需要重启网卡或
  重启系统后完全生效；LocalSubnet 入站阻断也会影响局域网文件共享、投屏与网络发现。
- 默认 netsh 轮换与局域网隐身都不改变网站看到的外网出口 IP（出口由路由器 WAN / NAT 决定）。
- 外网出口轮换依赖用户提供的 `--rotate-cmd`（代理池/拨号/多线等由命令自己实现）与可达的
  纯文本回显 URL；`--rotate-cmd` 经 PowerShell 执行且无内置超时，命令阻塞会拖住循环。
- `--rotate-cmd` 原文会在 `--dry-run` 时写入 `ipflip.log`，命令失败时其错误输出也会被记录；
  不要把代理凭据直接写进命令行，建议写成脚本文件。
