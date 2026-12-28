# PD-proxy

> 一个 `pd` 命令，部署和管理 Snell、Hysteria2、VLESS Reality、AnyTLS 与 IPv4 / IPv6 端口转发。

<p>
  <kbd>v4.2.8</kbd>
  <kbd>Debian / Ubuntu</kbd>
  <kbd>amd64 / arm64</kbd>
  <kbd>Surge / Shadowrocket</kbd>
</p>

[快速开始](#快速开始) · [更新中心](#更新中心) · [支持协议](#支持协议) · [常用命令](#常用命令) · [部署示例](#部署示例) · [端口转发](#端口转发) · [旧版更新](#旧版无中断更新) · [故障诊断](#故障诊断)

---

## 主要特点

- **统一管理**：交互菜单与完整 CLI，安装、升级、启停、日志、配置集中处理。
- **失败回滚**：安装、升级和 Snell 模式切换采用事务流程，验证失败自动尝试恢复。
- **双栈支持**：支持 IPv4、IPv6 和双栈，只输出实际验证可用的地址。
- **Snell 多版本**：安装时可选 v4、v5、v6，并按所选大版本自动解析官方最新资产。
- **ShadowTLS 可切换**：安装时可启用，也可在 Snell 深入管理中后续启用、修改或关闭，无需重装 Snell。
- **安全更新**：HTTPS 下载、可选 SHA-256 严格校验、原子写入和资源所有权保护。
- **独立端口转发**：支持 IPv4、IPv6、域名和端口范围，可选 TCP、UDP 或 TCP+UDP，支持规则检查与开机恢复。
- **一键诊断**：`pd --doctor` 检查服务、端口、监听族、防火墙和 BBR。

## 支持协议

| 协议 | 标识 | 传输 | 客户端 | 说明 |
|---|---|---|---|---|
| Snell v4 / v5 / v6 | `snell` | TCP | Surge | 默认选择 v5；v6 支持 `default` / `unshaped` |
| Snell + ShadowTLS | `snell` | TCP | Surge | ShadowTLS v2 / v3，可后续启用、修改或关闭 |
| Hysteria2 | `hy2` | UDP | Surge、Shadowrocket | 支持端口跳跃 |
| VLESS Reality | `vless` | TCP | 支持 REALITY + Vision 的客户端 | Reality + TCP Vision |
| AnyTLS | `anytls` | TCP | Surge、Shadowrocket | 轻量 TLS 隧道 |

## 快速开始

### 1. 下载脚本

```bash
curl --proto '=https' --proto-redir '=https' -fsSLo install.sh \
  https://raw.githubusercontent.com/DDIPP1005/PD-proxy/main/install.sh
```

> [!NOTE]
> 私有仓库无法直接使用普通 raw 地址时，请在 GitHub 下载 `install.sh`，再通过可信方式上传到 VPS。不要把 GitHub Token 写进 URL 或命令历史。

### 2. 检查并运行

```bash
bash -n install.sh
sudo bash install.sh
```

> [!IMPORTANT]
> 交互菜单必须先下载再执行，不能使用 `curl ... | bash`，否则菜单无法读取键盘输入。

安装完成后即可使用：

```bash
pd --status
sudo pd --config-all
sudo pd --doctor
```

### 非交互安装

```bash
sudo bash install.sh --install snell
sudo bash install.sh --install hy2
sudo bash install.sh --install vless
sudo bash install.sh --install anytls
```

首次安装时，将安装选项和 `--install <协议>` 一起使用。对已安装的协议重复执行安装命令会保留原版本和配置。显式指定 `PD_SNELL_MODE=shadowtls` 或 `standard` 可以切换现有 Snell 的 ShadowTLS 模式。

选择 Snell 大版本：

```bash
sudo env PD_SNELL_MAJOR=4 bash install.sh --install snell
sudo env PD_SNELL_MAJOR=5 bash install.sh --install snell
sudo env PD_SNELL_MAJOR=6 PD_SNELL_V6_MODE=unshaped \
  bash install.sh --install snell
```

未设置 `PD_SNELL_MAJOR` 时默认安装 v5。脚本优先从 Snell 官方英文发布说明中的真实下载资产解析所选大版本最新版；无法读取时再探测下载源，最后才使用上次成功缓存。要求官方最新版检测失败时直接停止，可设置 `PD_STRICT_LATEST=1`；需要固定具体版本时使用 `PD_SNELL_VERSION=vX.Y.Z`。

本版改动与升级注意事项见 [v4.2.8 发布说明](RELEASE_NOTES.md)。

## 交互界面

首页按终端宽度排版。64 列及以上使用服务表格和双列快捷键，窄屏或无法获取宽度时使用单列。Snell 下方单独显示 v6 模式和 ShadowTLS 状态。服务状态只能说明本机运行情况，代理可用性仍需通过真实客户端验证。

<img src="docs/panel.png" width="600" alt="PD-proxy 宽屏首页示例，包含服务概览和常用操作">

上图按模拟节点的终端输出渲染，实际配色取决于 SSH 客户端主题。可用 `sudo env NO_COLOR=1 pd` 关闭颜色。输出到管道或文件时自动去色。

菜单支持 `B` 返回、`Q` 退出。有默认值的选项可直接回车。无效编号会重新提示，端口、域名和转发字段输错后只重填当前项，保留其他输入。交互操作结束后等待回车，再返回菜单。命令行调用不增加等待。

在“管理协议”里选择“升级服务端”也会先显示版本和影响，等待确认。只读诊断位于“诊断与系统工具 → 只读诊断”。

## 更新中心

运行 `sudo pd`，选择 **[5] 更新中心**。进入后只检查版本。选择带编号的可更新组件，查看当前版本、目标版本、发布类型和预计中断范围。输入 `y` 确认，直接回车取消。`1` 重新检查，`H` 查看最近 50 次成功更新，`B` 返回。

如果只想知道有没有新版，运行 `sudo pd --check-update`。它按组件显示查询结果，无需停服。部分来源无法访问时，其他结果仍会显示，命令返回非零。服务端版本来自本机安装记录，ShadowTLS 通过已安装的程序查询版本。首次安装前的组件显示为“未安装”。

**命令行会直接执行指定操作**，请选择需要的一行。更新中心会在执行前再次核对目标版本。

| 需要更新的内容 | 命令 | 对正在运行的服务的影响 |
|---|---|---|
| PD 管理脚本和菜单 | `sudo pd --update` | 代理继续运行。更新后重新打开 `sudo pd` |
| Snell | `sudo pd --upgrade snell` | 仅升级当前大版本内的 Snell。已启用的 ShadowTLS 前端会随 Snell 短暂中断 |
| ShadowTLS | `sudo pd --upgrade shadowtls` | 只替换 ShadowTLS 程序。需要 Snell 正在运行，前端连接会中断 |
| Hysteria2 | `sudo pd --upgrade hy2` | 短暂中断 Hysteria2，重新加载已启用的跳跃规则 |
| VLESS Reality | `sudo pd --upgrade vless` | 短暂中断 Xray |
| AnyTLS | `sudo pd --upgrade anytls` | 短暂中断当前的 sing-box 或 anytls-go 后端 |

例如，已在用 Snell v6 + ShadowTLS 时，更新菜单只需执行第一行。Snell 和 ShadowTLS 各有独立版本，可以单独升级。ShadowTLS 的程序版本与握手模式 v2/v3 分开管理。

- Snell v6 允许 Beta、RC。脚本会识别发布说明和版本后缀。只有数字版本号、缺少明确发布标注时，v6 显示“发布类型待确认”。检查和升级需要能确认官方版本，或显式指定 `PD_SNELL_VERSION`。首次安装仍支持下载源探测和缓存回退。
- Hysteria2 从 [HyNetworks/hysteria](https://github.com/HyNetworks/hysteria/releases/latest) 查询最新正式版，只接受 `app/v2.x.y` 标签。旧脚本因仓库迁移而查询失败时，将管理脚本更新到 v4.2.4 或更高版本，再执行 `sudo pd --check-update`。无需重装或重启 Hysteria2。
- ShadowTLS、Hysteria2、Xray 和 AnyTLS 的两个后端查询 GitHub 发布信息时最多跟随三次 HTTPS 跳转。传输中断或版本标签异常会阻止该组件继续安装或升级。更新中心会提示域名解析、连接、超时、请求失败或标签格式等问题。
- 版本相同会跳过，目标更旧会拒绝降级。执行升级前先下载并校验候选程序，备份完成后切换。启动、端口或监听地址族验证失败时自动尝试回滚。生产验收仍需真实客户端握手或代理请求。
- 历史记录位于 `/opt/pd/update-history`，只记录成功更新的 UTC 时间、组件和版本变化。安装前及旧版的历史不会补录。

### 如果提示“回滚不完整”

暂停升级、重装和卸载，先运行 `sudo pd --doctor`。脚本会显示仅限 root 访问的备份目录，默认位于 `/opt/pd/.recovery-*`。备份可能包含凭据，请勿上传或公开内容。

- 协议事务的 `manifest` 记录原路径，`items/` 保存对应文件，`services` 记录原来的运行及开机启动状态。对照备份与当前状态，只恢复受影响组件。不要用旧状态文件覆盖其他协议的新变更。
- Snell 直连模式切换的原配置保存在 `original`。恢复后核对原模式、服务状态和监听地址族，再用真实客户端验证。确认恢复成功后再清理对应的备份目录。

## 常用命令

| 命令 | 用途 | 权限 |
|---|---|---|
| `pd` | 打开交互菜单 | Root |
| `pd --status` | 查看本地服务状态，与首页一样不查询公网 IP | 普通用户 |
| `pd --show` | 查看状态和全部配置 | 建议 Root |
| `pd --config <协议>` | 显示单协议配置 | 建议 Root |
| `pd --config-all` | 显示全部配置 | 建议 Root |
| `pd --install <协议>` | 安装协议 | Root |
| `pd --check-update` | 只检查管理脚本与已安装组件版本 | 建议 Root |
| `pd --upgrade <组件>` | 升级 snell、shadowtls、hy2、vless 或 anytls | Root |
| `pd --update` | 只更新管理脚本 | Root |
| `pd --restart <协议>` | 重启并验证服务 | Root |
| `pd --stop <协议>` / `pd --start <协议>` | 停止 / 启动服务 | Root |
| `pd --log <协议>` | 查看日志 | 普通用户 |
| `pd --doctor [--json]` | 只读诊断 | 建议 Root |
| `pd --export` | 导出配置到 `/opt/pd/export.conf` | Root |
| `pd --bbr` / `pd --bbrv3` | 启用 BBR / 安装 BBRv3 内核 | Root |
| `pd --remove-all --yes` | 删除可确认由脚本管理的资源 | Root |

> `pd --upgrade` 更新代理程序；`pd --update` 更新管理脚本，两者用途不同。

运行 `sudo pd`，选择 **[3] 端口转发** 管理规则。单独刷新域名可用 `sudo pd --forward-refresh`。

## 部署示例

### Snell + ShadowTLS

```bash
sudo env PD_SNELL_MODE=shadowtls \
  PD_SNELL_MAJOR=6 \
  PD_SNELL_TLS_VERSION=v3 \
  PD_SNELL_TLS_SNI=www.microsoft.com \
  pd --install snell
```

已经安装 Snell 后，可运行 `sudo pd`，依次进入“协议管理 → Snell → Snell 深入管理”启用、修改或关闭 ShadowTLS。切换时保留 Snell 版本、PSK 和二进制；验证失败会回滚原模式。

Snell v6 直连默认使用 `default`（加密和流量整形）。从 v4.2.3 开始，新装或新启用 ShadowTLS 时使用 `unshaped`，保留 Snell 加密，关闭流量整形。关闭 ShadowTLS 后恢复原直连模式。每次切换后，请按 `sudo pd --config snell` 的输出同步 Surge，避免公开包含凭据的配置。

#### 切换 Snell v6 直连模式

关闭 ShadowTLS 后，如果想从 `unshaped` 改回 `default`，无需重装或手动编辑配置。

1. 确认 Snell v6 正在运行，保留独立的管理连接。运行 `sudo pd`，进入“协议管理 → Snell → [11] Snell v6 直连模式管理”。
2. 选择 **[1] default**（加密和流量整形，推荐）或 **[2] unshaped**（加密，关闭流量整形）。选择当前模式不会重启。切换模式需输入 `yes` 确认，直接回车取消。
3. 确认后只重启 Snell，连接会短暂中断。端口、密钥、监听配置和服务端版本保持不变。重启、监听检查或状态保存失败时，脚本会尝试恢复原配置并重新检查 Snell。
4. 服务端切换成功后，将所有客户端改成相同模式，保持 ShadowTLS 关闭。用真实客户端验证代理请求，双栈节点分别验证 IPv4 和 IPv6。客户端配置错误不会触发服务端回滚。

启用 ShadowTLS 时不提供直连切换选项。旧版 `unsafe-raw` 节点的 [11] 用于下方的加密迁移。

#### 已使用 unsafe-raw 的节点

旧版 `unsafe-raw` 关闭了 Snell 加密，ShadowTLS 的流量伪装不能替代数据加密。`sudo pd --update` 只更新管理脚本。重复安装、升级服务端或修改 ShadowTLS 参数也不会自动迁移旧模式。

1. 用 `sudo pd --status` 查看模式。若显示 `unsafe-raw` 且已启用 ShadowTLS，请准备好独立于该节点的管理连接，并安排可中断的维护时间。
2. 运行 `sudo pd`，进入“协议管理 → Snell → [11] 启用 Snell 加密”。输入 `yes` 后会重启 Snell 与 ShadowTLS。启动或监听检查失败时，脚本会尝试自动回滚。请先确认回滚结果，再决定是否调整客户端。
3. 服务端切换成功后，将所有客户端的 Snell v6 模式改为 `unshaped`，保留原 ShadowTLS 设置。用真实客户端发起代理请求，双栈节点分别验证 IPv4 和 IPv6。脚本的监听检查无法发现客户端配置错误，客户端连接失败不会触发自动回滚。

### Hysteria2 端口跳跃

新生成的跳跃服务会核对整张 `inet pd_hy2_hop` 表，发现外来规则或查询失败时拒绝修改。旧节点更新管理脚本后可用 `sudo pd --doctor` 检查迁移提示。需要迁移时，在获准的维护窗口运行 `sudo pd --restart hy2`，期间 Hysteria2 会短暂中断。只有能核实旧版所有权、服务定义、规则文件和运行规则时才可迁移。

Surge 使用官方 `port-hopping=` 参数；分享 URI 会携带完整跳跃端口范围。


```bash
sudo env PD_HY2_HOP=5 pd --install hy2
# 或指定完整范围
sudo env PD_HY2_HOP_RANGE=30000-30100 pd --install hy2
```

### VLESS Reality

使用 Xray 的 TCP + REALITY + Vision。安装时可选预设目标或 **[5] 自定义目标与 SNI**。目标是 Xray 连接的 TLS 站点，SNI 是客户端握手使用的域名，二者都与客户端连接的 VPS 地址分开设置。目标为域名时可省略 SNI。指定 IPv4 目标时需提供与证书匹配的域名。

```bash
sudo env PD_VLESS_DEST=addons.mozilla.org:443 \
  PD_VLESS_SNI=addons.mozilla.org \
  pd --install vless
```

- 安装或修改目标、SNI 前，从服务器检查目标是否能以首个 SNI 完成 TLS 1.3 握手、通过证书链和主机名验证、协商 HTTP/2。失败会停止操作。多个 SNI 用英文逗号分隔，所有列出的域名组成服务端允许列表，仅第一项用于预检、二维码和客户端链接。
- 在 `sudo pd` → **协议管理 → VLESS Reality → [8]** 修改目标、SNI 列表或客户端指纹，输入 `yes` 确认。端口、监听地址和认证信息保留。目标或 SNI 变化时会替换允许列表，只重启正在运行的 Xray，重启或监听检查失败时自动尝试回滚。已停止的服务保持停止。只改指纹不会重启。服务运行后用 `sudo pd --config vless` 重新导入客户端。
- 新安装会自动安装缺少的 `jq`。旧节点执行 `sudo pd --update` 后无需重装，原配置未单独记录 SNI 时继续按原目标主机名导出。旧节点修改前如缺少 `jq`，请先执行 `sudo apt-get install jq`。修改仅支持 PD 生成的单入站配置。
- 安装、变更目标和升级使用 `xray run -test` 检查配置。升级先用候选程序检查现有配置，通过后才会停服。`sudo pd --doctor` 同时检查目标站和配置一致性，缺少 `jq` 时提示跳过一致性检查。目标不可达时给出警告。预检通过仍须使用真实客户端分别验证启用的地址族，见[真实客户端验收](#真实客户端验收)。

### IPv4、IPv6 与双栈

```bash
sudo env PD_LISTEN_FAMILY=ipv4 pd --install snell
sudo env PD_LISTEN_FAMILY=ipv6 pd --install snell
sudo env PD_LISTEN_FAMILY=dual pd --install snell
```

支持值：`auto`、`ipv4`、`ipv6`、`dual`。双栈模式启动后必须分别确认两个地址族，否则回滚。仅看到 IPv6 通配监听（`[::]` / `*`）和全局 `bindv6only=0`，不能证明该服务接受 IPv4；Xray 使用单个 IPv6 通配 TCP 套接字时，脚本还会通过 `ss -e` 核对相同进程和端口的 `v6only` 标志。无法确认时双栈操作会失败并回滚。`auto` 只记录已确认的监听族。配置输出会重新检查当前监听，旧状态中的可用标记不能单独作为输出依据。只确认一个地址族时，输出该族的公网 IP；`PD_PUBLIC_HOST` 可能解析到另一个地址族，因此只有两个监听族均确认时才作为连接地址输出，TLS SNI 独立保留。设置域名后，单栈节点优先使用显式指定的 IP，否则只探测已确认监听的地址族。探测失败时可设置 `PD_PUBLIC_IPV4` 或 `PD_PUBLIC_IPV6` 重试。没有匹配地址时拒绝输出，`--export` 会保留上次成功导出的文件。

Surge 配置行的主机与端口是独立字段，IPv6 地址不带方括号；Shadowrocket 分享 URI 和二维码中的 IPv6 地址仍保留方括号。例如配置行使用 `2001:db8::42, 443`，URI 使用 `[2001:db8::42]:443`。安装完成后的输出、`--config`、`--config-all` 和导出采用相同格式。

> [!NOTE]
> Snell v4/v5 普通模式受上游服务端能力限制，仅使用 IPv4 监听；Snell v6 以及 ShadowTLS 公网前端可按实际网络能力使用双栈。脚本不会为未验证成功的地址族输出客户端配置。

## 端口转发

在中转机运行 `sudo pd`，进入 **[3] 端口转发**。按 **A** 添加，输入列表序号管理单条规则，按 **R** 检查并修复、重新解析已启用的域名。修改、删除前核对名称和端口。中转机可以只运行转发，落地机只需运行目标服务。

| 入口 | 目标 | 结果 |
|---|---|---|
| TCP `10001` | `198.51.100.20` 的 `443` | IPv4 单端口转发 |
| UDP `20000-20100` | `node.example.org` 的 `30000-30100` | 按偏移对应，`20001` 转到 `30001` |
| UDP `20000-20100` | `2001:db8::20` 的 `443` | IPv6 整段转到同一端口 |

表中各行是独立示例，地址请换成实际目标。选择 TCP、UDP 或 TCP+UDP。端口范围为 1–65535，输入范围时用半角连字符。每条规则最多一个入口范围，目标可以是单个端口或等长范围。不同规则不能共用入口端口，停用仍保留端口。最多保存 100 条规则。等长映射会逐端口生成 DNAT 规则，大范围会增加加载时间和内存占用。

### 地址与域名

- 固定 IP 自动选择地址族。IPv6 输入时省略方括号。仅支持 IPv4 到 IPv4、IPv6 到 IPv6。域名可选择 IPv4、IPv6 或双栈，双栈分别检查两个地址族。没有跨族转换。
- 使用系统解析器，域名每个地址族选用一个地址。原地址仍在结果中时优先保留。域名不会自动转向私网、回环或链路本地目标，内网服务可填写明确的私网单播 IP。脚本拒绝路由到本机的目标。
- 仅在启用域名转发时使用 systemd 定时器。首次启动约一分钟后检查，之后约每五分钟刷新。可用 `sudo pd --forward-refresh` 手动刷新。地址不变时跳过重载。某一目标无法解析或无路由时，停止整批刷新并保留上一次成功的映射。开机先加载已保存的地址，不等待 DNS。遇到持续失败可查看 `journalctl -u pd-forward-dns.service`。
- 需要 nftables、iproute2、对应地址族的 iptables / ip6tables 及其 restore 工具。IPv6 还需要全局地址和可用路由。若 IPv6 转发尚未开启且默认路由依赖路由器通告（RA），脚本会停止并提示先核对网络，避免自动改变该路由的接收行为。

### 检查与统计

列表显示启用状态和 nftables 转发链匹配的双向字节合计，TCP 与 UDP、IPv4 与 IPv6 按规则汇总。统计从当前规则加载时开始，重建规则或重启后可归零，不用于计费。`sudo pd --doctor` 会核对已配置的转发。

进入单条规则后可选择 **[4] 测试目标 TCP 首端口**。该操作会从中转机连接所选目标，只检查每个地址族的首个 TCP 端口。规则检查和 TCP 连通均不能证明真实代理可用。客户端应通过中转入口实际握手或发起代理请求，双栈分别验收 IPv4、IPv6，UDP 和端口段另行验证。云安全组需放行入口，中转机需能访问目标。默认使用 MASQUERADE，落地端通常看到中转机地址。

### 旧版升级与恢复

执行 `sudo pd --update` 只更新管理脚本。旧 IPv4 单端口记录可继续读取。安排维护时间后进入 **[3] 端口转发 → R** 迁移运行规则与开机脚本。首次迁移可能重建旧表，之后按规则句柄更新有变化的 nftables 条目。请在迁移后核对规则并通过客户端验收。

- 转发文件位于 `/opt/pd/forward/`。`rules` 保存设置，`active` 保存上次应用的具体目标。`pd-port-forward.service` 负责开机加载，`pd-forward-dns.timer` 仅用于域名刷新。
- nftables 使用 `ip` 和 `ip6` 各自的 `pd_port_forward` 表。iptables 与 ip6tables 仅管理带标记的入口和专属 `PD_PORT_FORWARD` 链。转发操作不再保存整机防火墙规则。旧版已写入系统持久化文件的内容不会被自动改写。
- 删除最后一条规则时清理自有转发资源，保留运行中的内核转发开关，避免影响其他服务。变更失败时尝试恢复旧映射，恢复也失败时保留仅限 root 访问的 `rules` 和 `active` 备份，并提示路径。

## 旧版无中断更新

使用默认更新源的旧版节点可以执行 `sudo pd --update`，然后通过 `pd --version` 确认管理脚本版本，再运行 `sudo pd --check-update`。旧版的转发和端口跳跃执行脚本需按各自的维护步骤迁移。

v3.7.x / v3.8.x / v3.9.x 已安装节点不需要重装协议。只替换管理脚本即可：

```bash
bash -n ./install.sh
sudo cp -a /opt/pd/install.sh "/opt/pd/install.sh.bak.$(date +%Y%m%d-%H%M%S)"
sudo install -o root -g root -m 0755 ./install.sh /opt/pd/.install.sh.new
sudo mv -f /opt/pd/.install.sh.new /opt/pd/install.sh

pd --version
sudo pd --doctor
```

该流程不会重启协议、修改端口、密码、配置或防火墙。旧状态可能出现 `snell.family`、`snell.firewall` 等警告，这不代表代理服务已经故障。

## 故障诊断

```bash
sudo pd --doctor
sudo pd --doctor --json
```

Doctor 会检查：

- 系统、架构和 systemd；
- 协议状态、目录、二进制和 unit；
- 服务、端口、TCP / UDP 与 IPv4 / IPv6 监听；
- ShadowTLS 双层、Hysteria2 hop 和防火墙；
- VLESS 的 Xray 原生配置、客户端记录及目标站 TLS 握手；
- 公网地址与 BBR 状态。

存在确认故障时返回非零；无法安全判断的项目显示为 `warn`。Doctor 会明确标注真实客户端验收尚未执行；退出码为零或 JSON 的 `ok=true` 只说明没有发现确认故障，不代表代理请求可用。

## BBR 与 BBRv3

```bash
sudo pd --bbr
sudo pd --bbrv3
```

- BBR 配置写入 `/etc/sysctl.d/99-pdproxy.conf`，不会改写 `/etc/sysctl.conf`。
- BBRv3 使用 XanMod 内核，安装成功后通常需要重启。
- OpenVZ / LXC 等受限容器可能不支持更换内核。

<details>
<summary><strong>常用环境变量</strong></summary>

| 变量 | 用途 |
|---|---|
| `PD_SNELL_MAJOR=4/5/6` | 选择 Snell 大版本，默认 v5 |
| `PD_SNELL_MODE=shadowtls` | 安装 Snell 时同时启用 ShadowTLS |
| `PD_SNELL_TLS_VERSION=v2/v3` | ShadowTLS 版本 |
| `PD_SNELL_TLS_SNI=host` | ShadowTLS 握手 SNI |
| `PD_SNELL_V6_MODE=default/unshaped` | Snell v6 直连模式，默认 `default`。首次同时安装 ShadowTLS 时，此值用于关闭 ShadowTLS 后恢复直连 |
| `PD_SNELL_VERSION=vX.Y.Z` | 固定所选大版本的具体 Snell 版本 |
| `PD_SNELL_MANUAL_TIMEOUT=6` | 官方发布说明读取超时秒数 |
| `PD_SNELL_PROBE_PARALLEL=12` | 下载源版本探测并发数 |
| `PD_STRICT_LATEST=1` | 官方最新版检测失败时拒绝回退 |
| `PD_HY2_HOP=5` | HY2 连续端口跳跃 |
| `PD_HY2_HOP_RANGE=30000-30100` | 自定义 HY2 跳跃范围 |
| `PD_VLESS_DEST=host:443` | REALITY 目标域名或 IPv4 和端口 |
| `PD_VLESS_SNI=host` | 允许的域名，默认使用目标域名，首项用于客户端 |
| `PD_VLESS_FP=chrome` | 客户端指纹，可选 chrome、firefox、safari、ios、randomized |
| `PD_ANYTLS_SNI=host` | AnyTLS 客户端 SNI |
| `PD_*_PORT=端口` | 指定对应协议端口 |
| `PD_LISTEN_FAMILY=auto/ipv4/ipv6/dual` | 监听地址族 |
| `PD_PUBLIC_HOST=host` | 双栈监听均确认后可使用的公网域名 |
| `PD_PUBLIC_IPV4` / `PD_PUBLIC_IPV6` | 手动指定对应地址族的公网 IP，仍需检查监听 |
| `PD_STRICT_CHECKSUM=1` | 缺少所需摘要时拒绝继续 |
| `PD_SCRIPT_SHA256=...` | 固定管理脚本 SHA-256 |
| `PD_BBR_BANDWIDTH=2000` | 指定带宽 Mbps |
| `PD_BBR_REGION=asia/overseas` | BBR 地区策略 |

更多选项请运行 `pd --help`。

</details>

<details>
<summary><strong>安全与卸载边界</strong></summary>

- 状态、导出和凭据文件使用受限权限与原子写入。
- 下载限制为 HTTPS，可启用 SHA-256 严格校验。
- AnyTLS 与 ShadowTLS 上游仍需通过 argv 传递密码；脚本通过 unit 权限和 systemd 沙箱降低暴露范围，但 root 仍可能读取。
- `pd --remove-all` 只删除所有权能够确认的资源；用户原有、旧状态未记录或已被修改的资源会保留。
- XanMod 内核不会自动删除，避免误删当前启动内核。

</details>

## 系统要求

- Debian / Ubuntu
- amd64 / arm64
- Bash 4.0+
- VLESS 安装和修改需要 jq、支持 TLS 1.3 的 OpenSSL 和 timeout。完整回归测试需要 jq。
- systemd
- 使用端口转发时需要 nftables、iproute2 及对应地址族的 iptables / ip6tables 和 restore 工具
- 安装与变更操作需要 Root

主要目录：`/opt/pd/`、`/opt/pd/forward/`、`/opt/snell/`、`/opt/hysteria2/`、`/opt/xray/`、`/opt/anytls/`。


## AnyTLS 稳定模式：sing-box 后端

AnyTLS 默认后端已改为 `sing-box`，适合 Surge 长期使用；旧的 `anytls-go` 参考实现保留为 legacy/快速测试模式。

### 推荐安装

```bash
sudo env \
  PD_ANYTLS_BACKEND=sing-box \
  PD_ANYTLS_DOMAIN=node.example.com \
  PD_PUBLIC_HOST=node.example.com \
  PD_ANYTLS_PORT=443 \
  PD_ANYTLS_CERT_MODE=auto \
  bash install.sh --install anytls
```

要求：

- `node.example.com` 已经 A/AAAA 解析到当前 VPS；
- Cloudflare 使用 DNS only，不要橙云代理；
- `80/TCP` 可临时用于 Let's Encrypt standalone 申请证书；
- `443/TCP` 用于 AnyTLS 服务。

### 使用已有证书

```bash
sudo env \
  PD_ANYTLS_BACKEND=sing-box \
  PD_ANYTLS_DOMAIN=node.example.com \
  PD_ANYTLS_CERT_MODE=existing \
  PD_ANYTLS_CERT_PATH=/etc/letsencrypt/live/node.example.com/fullchain.pem \
  PD_ANYTLS_KEY_PATH=/etc/letsencrypt/live/node.example.com/privkey.pem \
  PD_ANYTLS_PORT=443 \
  bash install.sh --install anytls
```

### 保留旧 anytls-go 模式

```bash
sudo env PD_ANYTLS_BACKEND=anytls-go bash install.sh --install anytls
```

### 新增环境变量

| 变量 | 默认值 | 说明 |
|---|---:|---|
| `PD_ANYTLS_BACKEND` | `sing-box` | `sing-box` 稳定模式；`anytls-go` legacy 模式 |
| `PD_ANYTLS_DOMAIN` | `PD_PUBLIC_HOST` | AnyTLS 证书域名与默认输出地址 |
| `PD_ANYTLS_CERT_MODE` | `auto` | `auto` / `existing` / `acme` / `self-signed` |
| `PD_ANYTLS_CERT_PATH` | 空 | 现有证书 fullchain 路径 |
| `PD_ANYTLS_KEY_PATH` | 空 | 现有私钥路径 |
| `PD_ANYTLS_SNI` | 域名 | Surge/客户端 SNI |
| `PD_ANYTLS_REUSE` | `auto` | `auto` / `true` / `false` |
| `PD_ANYTLS_PADDING` | `standard` | `standard` 默认；`none` 关闭 sing-box padding_scheme |
| `PD_ANYTLS_SINGBOX_VERSION` | 空 | 固定 sing-box 版本，例如 `v1.13.14` |


## 真实客户端验收

安装、启动、升级的服务及监听检查不能代替真实代理验收。仓库提供独立的 `tests/accept-proxy.sh`，由操作者在已授权的客户端环境中手动执行，不会被安装、更新或回归测试自动调用。

1. 使用支持待验协议的真实客户端，将一个本机 SOCKS5 入口固定到单个待验节点。关闭 DIRECT 回退、自动切换和会绕过该节点的分流规则；Snell + ShadowTLS 必须启用与服务端匹配的两层配置。
2. 准备一个你控制的 HTTPS 静态测试地址，以及事先通过可信渠道确定的响应正文 SHA-256。不要使用会动态变化的页面，不要把凭据放入 URL。
3. 在客户端执行（替换入口端口、测试地址和摘要）：

```bash
bash tests/accept-proxy.sh socks5h://127.0.0.1:1080 \
  https://probe.example.com/check.txt '替换为响应正文的64位SHA256'
```

工具强制使用指定 SOCKS 入口，禁用 curlrc 和 NO_PROXY 绕过，验证目标 HTTPS 证书，不跟随重定向。三次独立请求均须返回 HTTP 200 且正文摘要匹配；输出真实通过/失败数，任一次失败即返回非零。正文只保存在私有临时目录，退出时删除，不输出响应内容或客户端凭据。

双栈验收须将客户端的**代理服务器地址**分别固定为 VPS 的 IPv4 和 IPv6，各跑一轮；改变目标网站的地址族不能证明 VPS 的两个入口都可用。记录客户端版本、协议/模式、入口地址族和每轮结果。脚本只能证明请求经过指定 SOCKS 入口，不能自动证明客户端没有使用 DIRECT 或其他节点；验收前必须核对客户端路由，并通过客户端连接记录确认选中的节点。

本工具验证 HTTPS 代理请求，不替代 HY2 跳跃端口、UDP 业务或长连接稳定性专项测试。真实 VPS 操作必须另行明确机器、影响范围、回滚方法和验证方法并获得批准。
