# fast-vless

VLESS / Trojan Reality / SS2022 / Snell 一键安装脚本，适合在 VPS 或 LXC 环境中快速部署代理节点。

当前脚本版本：`V6.4 正式版 by L.H.X`

## 功能

- 自动检测系统并安装基础依赖
- 创建节点前自动安装 Chrony、同步系统时间并启用开机自启
- 自动安装 Xray Core
- 一键生成 `VLESS Reality Vision` 节点
- 一键生成 `VLESS + enc + Vision flow` 节点
- 一键生成 `Trojan Reality` 节点
- 一键安装 `SS2022` 节点（基于 shadowsocks-rust）
- 一键安装官方 `Snell Server v5.0.1` 节点
- 按服务器地区自动选择 Reality 伪装 CDN 域名
- 使用 `xray tls ping` 探测证书链长度，避免超过 Reality 可用上限
- 支持手动输入 Reality 域名 / SNI，并在使用前先探测可用性
- 支持粘贴 `https://example.com/path`，脚本会自动提取真实域名
- 自动生成客户端导入链接
- 自动保存历史节点链接，方便后续查询
- 生成 VLESS 中转链接
- 开启 BBR 加速
- 检查 IP 纯净度和流媒体解锁
- 运行 Ookla Speedtest 测速
- 卸载 Xray
- 卸载 SS2022
- 卸载 Snell v5
- 从主菜单手动执行 Chrony 时间同步
- 一键更新已安装的 Xray、shadowsocks-rust、Snell v5 和 Chrony

## 支持系统

- Debian / Ubuntu
- Oracle Linux Server 9.x（包括 9.8）
- Red Hat Enterprise Linux（RHEL）/ CentOS / Rocky Linux / AlmaLinux
- Alpine Linux

Alpine 安装 Xray 时会按实际 CPU 架构选择官方内核（包括 ARM64/aarch64），下载后先执行 `xray version` 验证，再替换安装。首次安装尚无节点配置时只安装内核、注册 OpenRC 服务，配置通过校验后才启动；已有内核无法运行时会直接报错，避免误报所有 Reality 域名握手失败。节点配置和回滚备份的临时文件名兼容 Alpine 的 BusyBox mktemp。

Oracle Linux 和 RHEL 系统会使用 dnf（旧系统回退到 yum）安装依赖，复用已经安装的 curl/curl-minimal，通过 systemd 管理服务。基础依赖使用系统自带的 BaseOS/AppStream 软件源，不自动添加 EPEL；RHEL 需要先配置可用的订阅软件源或镜像源。

SS2022 会按系统和架构自动选择 shadowsocks-rust 的 Linux gnu / musl 版本。Alpine 使用 musl 版本，其他系统默认使用 gnu 版本。

Snell 使用 Surge 官方发布的 `v5.0.1` 内核，支持 `amd64`、`i386`、`aarch64` 和 `armv7l`。官方文件带有 UPX 自解包外壳，外层 ELF 虽会被 `file` 识别为静态链接，实际运行时仍会加载 glibc。Alpine 会自动补齐 OpenRC，并安装官方仓库中的 `gcompat`、`libstdc++`、`libgcc`、`libcap-utils` 和临时安装 `upx`，在服务器本机无损解包后运行原版内核，不需要源码、musl 重编译或额外二进制仓库。脚本会先校验官方压缩包的固定 SHA-256。

Chrony 会按系统自动选择安装和服务管理方式：Debian / Ubuntu 使用 `apt` 与 `chrony.service`，Oracle Linux / RHEL / CentOS / Rocky Linux / AlmaLinux 使用 `dnf` 或 `yum` 与 `chronyd.service`，Alpine 使用 `apk` 安装 `chrony`（新版会补装 `chrony-openrc`）并启用 OpenRC 的 `chronyd` 服务。

请使用 `root` 权限运行脚本。如果当前用户不是 root，可以先执行：

```bash
sudo -s
```

或：

```bash
su root
```

## 快速开始

```bash
bash <(curl -L https://raw.githubusercontent.com/Gavin-LHX/fast-vless/main/xrayvless.sh)
```

## 主菜单

```text
1) 安装并配置 VLESS Reality Vision节点
2) 生成Trojan Reality节点
3) 生成 VLESS 中转链接
4) 开启 BBR 加速
5) 检查 IP 纯净度 & 流媒体解锁
6) Ookla Speedtest 测试
7) 卸载 Xray
8) 查看历史节点链接
9) 安装并配置 SS2022 节点
10) 安装并配置 VLESS + enc + Vision flow 节点
11) 卸载 SS2022
12) 安装 Chrony 并同步系统时间
13) 安装并配置 Snell v5 节点
14) 卸载 Snell v5
15) 一键更新 Xray / SS-rust / Snell / Chrony
16) 回退 Xray 到 v26.6.27（保留现有节点）
0) 退出
```

## Xray 版本选择与回退

主菜单 `1` 安装 VLESS Reality Vision 时，可以选择 `1) 最新版本（官方稳定版）` 或 `2) v26.6.27（兼容版）`。兼容版不强制 REALITY 客户端发送 X25519MLKEM768，适用于不发送该密钥份额的 sing-box 客户端。参考 [v26.6.27 官方发布](https://github.com/XTLS/Xray-core/releases/tag/v26.6.27)和 [REALITY 上游变更](https://github.com/XTLS/REALITY/commit/8cdf7bf9c7f0)。

已有节点请选择主菜单 `16`：只切换 Xray 内核，保留 UUID、密钥、端口和节点链接。切换前校验下载包与现有配置；若新内核无法启动，恢复原内核。原本停止的服务不会被自动启动。菜单 `15` 跳过已安装的兼容版；需要切回最新版并保留现有节点时，运行 `bash xrayvless.sh --xray-latest`，也可在菜单 `1` 安装新节点时选择最新版。

## 一键更新程序

在主菜单选择 `15) 一键更新 Xray / SS-rust / Snell / Chrony`，按顺序检查并更新本脚本安装的程序。未安装的程序自动跳过，某一项失败后仍继续检查其他程序，最后显示成功、跳过和失败数量。

- Xray、shadowsocks-rust：从官方 GitHub 获取最新稳定版，按 CPU 架构下载；SS-rust 在 Alpine 使用 musl，其他系统使用 gnu。当前版本相同或更新时跳过，避免降级。
- GitHub API 不可用或触发限流时，改用官方 latest 页面和发布附件中的校验文件，不回退安装旧版本。
- Snell：从 [官方发行说明](https://kb.nssurge.com/surge-knowledge-base/release-notes/snell) 检查最新 v5 版本，保留 `version: 5`、`udp: true`、`reuse: false` 的兼容性，不自动跨到 v6 或测试版本。已知 v5.0.1 包使用脚本内固定 SHA-256，后续 v5 包通过官方 HTTPS 下载并核对可执行文件版本。
- Chrony：Debian / Ubuntu 使用 apt，Oracle Linux / RHEL 系使用 dnf 或 yum，Alpine 使用 apk，仅更新 Chrony 及其必要依赖，版本由发行版软件源决定。

更新保留节点配置、UUID、密码、密钥、监听端口、历史链接以及服务文件；配置备份保存在 `/root/fast-vless-backups/update.XXXXXX/`，目录权限为 `0700`。更新不会启动原本停止的服务，也不会改变其开机自启设置。

Xray 和 SS-rust 下载后校验官方 SHA-256，三个代理核心均先执行版本检查，Xray 还会使用新核心验证当前配置。仅在需要替换核心时短暂停止运行中的服务，启动失败会恢复旧核心；SS-rust 的 ssserver 和 sslocal 一起替换或回滚，Alpine 的 Snell 同时保留低端口 capability。

Chrony 由系统包管理器升级并保留已有配置；升级或服务检查失败会报告失败，不承诺自动回滚系统软件包。更新前应确保系统软件源可用，RHEL 需要可用的订阅源或镜像源。

## Chrony 时间同步

创建以下节点前，脚本会自动安装并运行 Chrony：

- `1) VLESS Reality Vision`
- `2) Trojan Reality`
- `9) SS2022`
- `10) VLESS + enc + Vision flow`
- `13) Snell v5`

脚本会保留发行版自带的 Chrony 配置和 NTP 源，启用服务开机自启，并使用 `chronyc` 触发快速采样和校时。也可以在主菜单选择：

```text
12) 安装 Chrony 并同步系统时间
```

单独安装或重新执行时间同步。同步完成后会显示当前系统时间和 Chrony 跟踪状态。

部分未授权调整系统时间的 LXC 容器会由宿主机统一维护时钟。遇到这种情况时，脚本会给出警告并继续创建节点，不会因为 Chrony 权限不足中断部署。

## 节点端口与配置校验

VLESS Reality、Trojan Reality 和 VLESS + enc 的监听端口回车默认为 443，仅接受 1-65535 的整数。配置先通过 Xray 自带的配置检查，再替换旧配置并重启服务；验证失败会保留旧配置，启动失败会撤回新配置。只有服务启动成功才输出并保存节点链接。

## Mihomo / Koipy 客户端兼容性

较新的 Xray REALITY 服务端要求客户端握手携带 X25519MLKEM768。部分 Mihomo 版本默认关闭此能力，会出现 `REALITY authentication failed`，表现为 Koipy 延迟和速度均为 0，而使用 Xray 内核的客户端正常。

创建 VLESS Reality Vision 节点时，脚本会同时导出 `/root/xray_reality_client.yaml`（权限 `0600`）。最新版生成的 YAML 包含以下设置；兼容版生成的 YAML 不包含 ML-KEM 开关：

```yaml
client-fingerprint: chrome
reality-opts:
  public-key: "节点公钥"
  short-id: "节点 ShortId"
  support-x25519mlkem768: true
```

普通 `vless://` 分享链接无法携带这一 Mihomo 专用开关，单纯重新导入链接不能解决此问题。使用 Xray 内核的 v2rayN 可继续导入原链接。NAT 服务器的公网入口可能与出口 IP 不同，需要将链接地址和 YAML 中的 `server` 改为服务商提供的公网入口，并核对映射端口。

参考：[Mihomo TLS 配置](https://wiki.metacubex.one/config/proxies/tls/#reality-optssupport-x25519mlkem768)、[上游兼容性说明](https://github.com/MetaCubeX/mihomo/issues/3193)。

## Reality 域名选择

安装 VLESS 或 Trojan 节点时，脚本会提示：

```text
Reality 域名/SNI（回车自动按地区选择，手动输入则先探测）:
```

直接回车时，脚本会：

1. 通过 `curl ipinfo.io` 检测服务器地区
2. 按地区选择游戏 / 软件 / CDN 类候选域名
3. 合并地区和全局候选并去重。使用 Python 3 和 ping 并发测量同一 IP 的 TCP 443 建连、ICMP 和 UDP 443（QUIC 版本协商），每项测 3 次，至少 2 次有效才取中位数。
4. TCP 必须有效，按 TCP、ICMP、UDP 的 8:1:1 权重计算加权平均，缺失项不计入分母。按得分从低到高用 `xray tls ping -ip` 验证实测 IP，选第一个 SNI 握手成功且证书链长度小于 `8192` 的域名。
5. 把选中的域名写入 Xray 配置和最终链接的 `sni` 参数

评分只反映部署时服务器到 CDN 的延迟，不代表客户端到节点的延迟。配置保留域名，后续 DNS 解析可能变化。

手动输入域名时，脚本也会先执行 `xray tls ping`。如果探测失败或证书链长度不合格，会要求重新输入。

手动输入支持方向键编辑；如果粘贴完整 URL，例如：

```text
https://www.alibabagroup.com/
```

脚本会自动识别为：

```text
www.alibabagroup.com
```

## 候选域名策略

自动候选优先使用 HoYoPlay 国际服的游戏更新 CDN，例如《原神》《崩坏：星穹铁道》《绝区零》和《崩坏 3》。其中 `autopatchhk.yuanshen.com` 是 HoYoPlay 国际服清单中的《原神》下载域名。

日本和韩国分别使用《崩坏 3》对应区域的下载域名，新加坡和东南亚优先测试亚洲服下载域名。其他地区仍按地区池、全局池和最后兜底的顺序探测。

脚本不会把以下类型放入自动候选池：

- `.cn` 域名和面向中国大陆业务的下载域名
- 政治相关网站
- NSFW 网站
- 政府网站
- 银行网站
- 苹果网站
- 已知证书链超过 Reality 上限的域名

`www.microsoft.com` 不再作为默认域名，仅作为所有 CDN 候选都失败后的最后兜底，并且使用前同样必须通过 `xray tls ping` 探测。

## VLESS + enc + Vision flow

菜单 `10` 会生成启用 VLESS Encryption 的 VLESS 节点，并使用 `xtls-rprx-vision` 流控。

脚本会调用 Xray 官方命令：

```bash
xray vlessenc
```

并默认使用 `Authentication: ML-KEM-768` 这一组后量子字段：

- 服务端配置写入 `decryption`
- 客户端链接写入 `encryption`
- 流控为 `flow=xtls-rprx-vision`
- 传输安全为 `security=none`
- 不生成 `sni`、`pbk`、`sid`、`fp` 等 Reality 参数

生成的链接会比较长，这是 ML-KEM-768 方案的正常现象。

## SS2022

菜单 `9` 会安装 shadowsocks-rust 并生成 SS2022 节点。

默认配置：

- method：`2022-blake3-aes-128-gcm`
- 默认端口：`8388`
- 密码：自动执行 `openssl rand -base64 16` 生成
- 模式：`tcp_and_udp`
- 配置文件：`/etc/shadowsocks/config.json`

服务路径：

- systemd：`/etc/systemd/system/shadowsocks.service`
- Alpine / OpenRC：`/etc/init.d/shadowsocks`

菜单 `11` 可卸载 SS2022，会停止服务、取消开机启动，并删除 shadowsocks-rust 二进制和 `/etc/shadowsocks` 配置目录。

## Snell v5

菜单 `13` 会从 Surge 官方地址下载并安装 `Snell Server v5.0.1`。脚本不会重新打包或托管 Snell 内核，也不会使用第三方兼容实现。

Debian / Ubuntu / RHEL 系直接运行官方内核。Alpine 会安装 `gcompat`、`libstdc++`、`libgcc` 和 `libcap-utils`，并使用 Alpine 官方 `upx` 在本机去除官方文件的自解包外壳，再通过 musl 的 glibc 兼容层运行；安装结束后会删除临时 UPX 安装依赖。脚本会尝试授予专用 `snell` 用户绑定低端口的最小 capability；如果容器文件系统不支持，则提示改用 `1024-65535` 端口。

默认配置：

- 官方内核版本：`v5.0.1`
- 默认端口：`6160`，安装时可以修改
- PSK：自动执行 `openssl rand -hex 24` 生成
- 协议版本：`version: 5`
- UDP：`udp: true`，v5 自动支持 UDP 转发
- 连接复用：`reuse: false`
- TLS：关闭
- obfs：关闭，服务端配置中不写入 `obfs` 或 `obfs-host`
- 配置文件：`/etc/snell/snell-server.conf`

Snell v5 的普通 UDP 会通过 UDP-over-TCP 转发；Surge 的 QUIC Proxy Mode 会使用服务器相同端口的 UDP，因此脚本会在已启用的 UFW 或 firewalld 中同时放行 TCP 和 UDP。

服务路径：

- systemd：`/etc/systemd/system/snell.service`
- Alpine / OpenRC：`/etc/init.d/snell`
- 官方内核：`/usr/local/bin/snell-server`

脚本会输出两种客户端配置：

- Surge 行格式：显式包含 `version=5, reuse=false`；UDP 在 v5 中自动启用，不需要额外参数
- YAML 格式：显式包含 `version: 5`、`udp: true`、`reuse: false`

Snell 没有统一的标准 URI，因此脚本保存的是客户端配置块，不会伪造 `snell://` 链接。官方说明和内核下载地址见 [Surge Snell Knowledge Base](https://kb.nssurge.com/surge-knowledge-base/release-notes/snell)。

菜单 `14` 可停止并卸载 Snell v5，同时删除服务、配置、官方内核、由脚本创建的专用 `snell` 系统账户，以及脚本自行添加的 UFW/firewalld 端口规则。

## 历史链接

每次成功生成 VLESS、Trojan、SS2022 或 Snell 节点后，脚本会自动把链接或客户端配置保存到：

```bash
/root/xray_link_history.txt
```

可以在主菜单中选择：

```text
8) 查看历史节点链接
```

查看之前生成过的节点链接。

## 文件说明

- `xrayvless.sh`：主菜单脚本，负责安装、配置、生成链接和常用检测功能
- `xrayinstall.sh`：systemd 系统使用的 Xray 安装脚本
- `xrayinstall-alpine.sh`：Alpine / OpenRC 系统使用的 Xray 安装脚本
- `Readme.md`：项目说明文档
- `Readme.cn.md`：简体中文说明文档

## 注意事项

- 脚本会写入 `/usr/local/etc/xray/config.json`
- 每次重新生成 VLESS 或 Trojan 节点都会覆盖当前 Xray 配置
- 开启 BBR 功能会重写 `/etc/sysctl.conf`，如服务器已有自定义内核参数，请先自行备份
- 卸载 Xray 会删除 `/usr/local/etc/xray` 和 `/usr/local/bin/xray`
- 卸载 SS2022 会删除 `/etc/shadowsocks`、`/usr/local/bin/ssserver` 和 `/usr/local/bin/sslocal`
- 卸载 Snell 会删除 `/etc/snell`、`/usr/local/bin/snell-server` 和对应服务文件
- 历史链接文件不会在卸载 Xray 时自动删除
- Chrony 使用系统自带的默认 NTP 源，脚本不会覆盖已有 `/etc/chrony.conf` 或 `/etc/chrony/chrony.conf`
- 自动候选采用保守域名池，不等同于从大陆网络做实时 GFW 可达性检测

## 卸载

运行脚本后，在主菜单选择：

```text
7) 卸载 Xray
```

即可停止并禁用 Xray 服务，同时删除 Xray 配置和二进制文件。

如需卸载 SS2022，在主菜单选择：

```text
11) 卸载 SS2022
```

如需卸载 Snell v5，在主菜单选择：

```text
14) 卸载 Snell v5
```
