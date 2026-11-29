# vps_init

模块化开发、单文件构建分发的 Linux VPS 初始化与日常运维脚本，同时提供**交互式管理面板**与**非交互式 CLI 模式**。

- **多发行版兼容**：适配 Debian 10+、Ubuntu 18.04+、CentOS 7+ / RHEL / Rocky / AlmaLinux / Fedora、Alpine Linux、Arch Linux 等，自动识别包管理器（`apt` / `dnf` / `yum` / `apk` / `pacman` / `zypper` / `opkg` / `pkg`）。
- **双 Init 系统适配**：服务管理统一封装，同时兼容 `systemd` 与 `OpenRC`（Alpine）。
- **国内外环境自适应**：自动检测主机所在地区，在 Docker、镜像源、测速及重装脚本下载时按需切换国内镜像或官方源。
- **模块化构建**：源码按功能拆分在 `lib/` 与 `modules/` 中，构建脚本自动合并、统一 LF 换行并执行 `bash -n` 语法校验，产出单文件 `build/init.sh` 便于分发运行。

---

## 目录

- [快速开始](#快速开始)
- [命令行参数（非交互模式）](#命令行参数非交互模式)
- [环境变量](#环境变量)
- [功能一览](#功能一览)
  - [系统信息与基础运维](#系统信息与基础运维)
  - [性能与网络调优](#性能与网络调优)
  - [安全、测速与重装](#安全测速与重装)
  - [容器与常用服务管理](#容器与常用服务管理)
- [项目结构与构建](#项目结构与构建)
- [脚本生成的系统文件清单](#脚本生成的系统文件清单)
- [注意事项](#注意事项)

---

## 快速开始

脚本需要 `root` 或 `sudo` 权限运行。将构建好的单文件 `build/init.sh` 上传至服务器后执行：

```bash
chmod +x build/init.sh
sudo ./build/init.sh
```

无参数运行时将进入**交互式主菜单**，顶部实时展示系统版本、架构、内核、内存、Swap、磁盘、时区与 BBR 状态。

---

## 命令行参数（非交互模式）

传入 CLI 参数时，脚本会按参数顺序非交互执行，适合批量初始化与自动化编排：

```bash
sudo ./build/init.sh [选项...]
```

| 参数 | 说明 |
| --- | --- |
| `-h`, `--help` | 显示帮助信息并退出 |
| `--info` | 查看系统详情（IP / 系统 / 硬件 / 流量） |
| `--tz <时区>` | 设置系统时区（如 `Asia/Shanghai`） |
| `--update` | 更新系统软件包 |
| `--tools` | 安装常用运维工具 |
| `--bbr` | 开启 BBR 拥塞控制并切换网卡队列为 `fq` |
| `--bbr-off` | 关闭 BBR 并恢复 `cubic` + `fq_codel` |
| `--swap <MB> [swp]` | 创建/重建 `/swapfile`（`swp` 为 1-100 的 swappiness，默认 `60`） |
| `--optimize` | 执行智能内核网络参数与文件句柄优化 |
| `--kernel-status` | 分组查看当前生效的内核参数 |
| `--docker` | 自动安装并配置 Docker（若已安装则跳过） |
| `--cleanup-services` | 停止并禁用常见不必要服务 |
| `--clean` | 清理包缓存、孤立依赖及系统/journald 日志 |
| `--auto` | 执行一键自动优化流程 |

**使用示例：**

```bash
# 进入交互式面板
sudo ./build/init.sh

# 组合执行：设置时区 + 开启 BBR + 安装常用工具
sudo ./build/init.sh --tz Asia/Shanghai --bbr --tools

# 指定带宽 (Mbps) 与延迟 (ms) 执行 BDP 自适应内核调优
BW_MBPS=1000 RTT_MS=120 sudo ./build/init.sh --optimize

# 创建 2GB Swap 且设置 swappiness=20
sudo ./build/init.sh --swap 2048 20
```

> **说明**：`--auto`（以及主菜单中的 `[A] 一键自动优化`）按顺序执行：`时区 (Asia/Shanghai)` → `系统更新` → `常用工具安装` → `开启 BBR` → `自动安装 Docker` → `服务精简` → `系统清理`。Swap 创建与内核调优默认未包含在自动流程中，可按需通过菜单或 `--swap` / `--optimize` 单独执行。

---

## 环境变量

| 环境变量 | 默认值 | 说明 |
| --- | --- | --- |
| `BW_MBPS` | 自动探测（上限兜底 `1000` / 缺省 `300`） | 内核调优时显式指定公网带宽上限（Mbps，有效范围 `10–100000`） |
| `RTT_MS` | `150` | 内核调优时显式指定目标网络 RTT（ms，有效范围 `1–1000`） |
| `EDITOR` | 依次回退 `vim` / `nano` / `vi` | 编辑配置文件时优先调用的文本编辑器 |
| `INIT_SH_NO_MAIN` | `0` | 设为 `1` 时仅加载函数定义而不执行 `main`，便于 `source` 复用或测试 |

---

## 功能一览

交互式主菜单共包含 **20 项功能模块**及 **一键自动优化 (`[A]`)**：

### 系统信息与基础运维

| 菜单项 | 功能 | 主要特性 |
| --- | --- | --- |
| `[1]` | **查看系统详情** | 展示 IPv4/IPv6、运营商与地理位置（`ipinfo.io` / `ip-api.com` 自动回退）、系统/内核版本、运行时长、拥塞与队列算法、DNS、TCP/UDP 连接数、CPU 型号/核心/频率/实时使用率、内存/Swap/磁盘及物理网卡累计流量 |
| `[2]` | **时区设置** | 内置 15 个常用时区并支持自定义输入；优先 `timedatectl`，无 systemd 时回落 `/etc/localtime`，缺失 `tzdata` 自动安装 |
| `[3]` | **系统更新** | 适配 `apt` / `dnf` / `yum` / `apk` / `pacman`；APT 环境下自动检测 `dpkg` 锁占用并支持安全恢复 |
| `[4]` | **安装常用工具** | 批量检测并安装 `curl`、`wget`、`sudo`、`jq`、`htop`、`vim`、`unzip`、`tar`、`tree`、`git`、`bash`、`ca-certificates`、`rsync`、`tmux`（Debian/Ubuntu 附加 `apt-transport-https`，Alpine 按需补装 `openrc`） |
| `[9]` | **服务精简** | 停止并禁用常见非必要服务（`avahi-daemon`、`cups`、`cupsd`、`exim4`、`getty@tty1`、`serial-getty@ttyS0`） |
| `[10]` | **系统垃圾清理** | 清理包管理器缓存与孤立依赖、清理 `/var/log` 历史归档日志，并立即压缩且持久化限制 `systemd-journald`（上限 `10M` / 最长保留 `3天`） |
| `[14]` | **更换软件源** | 支持 CentOS（Classic EOL Vault / Stream）、Debian、Ubuntu（兼容传统 `sources.list`、deb822 `.sources` 与 `mirror+file://`）及 Alpine；内置 9 个国内镜像源（阿里云、清华、中科大、腾讯云、华为云、网易、火山引擎、上海交大、南京大学），换源前自动时间戳备份并支持多次重复换源 |
| `[19]` | **自定义 DNS 设置** | 内置 9 组常用 DNS64 服务器（nat64.net、Trex、level66、go6Labs、Cloudflare、Google、Christian Dresel、IPng、Tuxis），支持自定义 IPv4/IPv6 格式校验写入与一键还原备份 |

### 性能与网络调优

| 菜单项 | 功能 | 主要特性 |
| --- | --- | --- |
| `[5]` | **BBR 管理** | 开启/关闭 BBR（校验内核 ≥ 4.9，持久化模块加载与 sysctl 配置，并经 `tc` 立即切换物理网卡 `qdisc`）；支持在 Debian/Ubuntu `x86_64` 上自动识别 CPU `x86-64-v1~v4` 指令集等级并安全安装 XanMod 内核（内置 BBRv3） |
| `[6]` | **Swap 配置** | 创建/重建 `/swapfile`（自动校验可用空间及旧 Swap 可回收空间，优先 `fallocate` 失败自动回退 `dd`），写入 `/etc/fstab` 与 `swappiness` 持久化配置；支持一键关闭并清理 |
| `[8]` | **智能内核调优** | 基于物理内存、带宽与 RTT 自动计算 BDP 收发缓冲（阶梯内存安全红线，保底 4MB、封顶 64MB）及 `file-max` / `conntrack` / 队列参数；包含低时延抗缓冲膨胀、Dual-Stack 转发与 IPv6 SLAAC 保护（`accept_ra=2`）、CIS 安全防欺骗、VM 脏页策略、Panic 自动重启、Conntrack 哈希桶持久化及文件句柄 drop-in 优化；首次优化前自动保存参数快照，支持**分组查看**与**无重启即时回滚** |

### 安全、测速与重装

| 菜单项 | 功能 | 主要特性 |
| --- | --- | --- |
| `[11]` | **NodeQuality 测试** | 调用 `run.NodeQuality.com` 进行节点综合质量检测 |
| `[12]` | **TcpQuality 测试** | 按地区自动分流国内源 / GitHub 源运行 `TcpQuality` 测试 |
| `[13]` | **SSH 管理** | 生成 `ed25519` / `rsa` / `ecdsa` 密钥对、推送公钥至远程服务器（`ssh-copy-id` 与手动回退）、查看本地公钥与 `authorized_keys`、安全切换 `PasswordAuthentication`（支持 `sshd_config.d` drop-in、不破坏 `Match` 块、空授权文件预警、`sshd -t` 校验失败自动原子回滚） |
| `[20]` | **重装系统 (危险)** | 集成 `bin456789/reinstall`（自动拦截不支持的 OpenVZ / LXC，国内外下载源自动回退），支持 16 种 Linux 发行版（Debian、Ubuntu、Alpine、Rocky、AlmaLinux、CentOS Stream、Fedora、openSUSE、NixOS、Kali、openEuler、Anolis、OpenCloudOS、Arch、Gentoo、安同 OS）、Windows（官方 ISO 自动查找 / 手动指定链接）与自定义 DD 镜像，可配置 root 密码、SSH 公钥与 SSH 端口 |

### 容器与常用服务管理

| 菜单项 | 功能 | 主要特性 |
| --- | --- | --- |
| `[7]` | **Docker 管理** | 支持系统存储库（官方推荐）、`get.docker.com`、`linuxmirrors` 三种安装方式；自动配置日志轮转（`2m` × `3`）与国内镜像加速，提供容器/镜像日常操作、全局状态、无用资源清理、换源、`daemon.json` 编辑、IPv6 开关及卸载 |
| `[15]` | **sing-box 管理** | 自动按发行版安装（Alpine `apk` + OpenRC 服务脚本 / 官方安装脚本），首次安装写入默认配置模板，提供服务启停/自启、配置编辑、`sing-box check` 校验、日志查看与卸载 |
| `[16]` | **mihomo 管理** | 自动识别架构从 GitHub 下载稳定版或 Alpha 测试版，自动配置 `systemd` / `OpenRC` 服务与默认配置，提供服务管理、配置编辑、日志查看与卸载 |
| `[17]` | **komari-agent 管理** | 支持选择 Go 版（`komari-agent`）或 Zig 版（`komari-zig-agent`），支持配置上报地址、发现密钥、自定义 IPv4/IPv6 及写入已有 agent 凭证（`auto-discovery.json`），提供服务管理、日志查看与卸载 |
| `[18]` | **ddns-go 管理** | 自动识别架构（`x86_64` / `i386` / `arm64` / `armv5-7` / `riscv64`）安装最新版，支持自定义监听地址（默认 `:9876`）与同步间隔（默认 `300s`），提供服务管理、配置编辑、日志查看及保留配置的卸载 |

---

## 项目结构与构建

```text
vps_init/
├── build.sh                  # Linux / macOS / Git Bash 单文件打包脚本
├── build.ps1                 # Windows PowerShell 单文件打包脚本
├── build/
│   └── init.sh               # [自动生成] 合并后的单文件可执行脚本
├── lib/
│   ├── 00-header.sh          # Shebang、日志函数、CLI 帮助、权限/临时文件/系统检测
│   └── 10-common.sh          # 交互组件、版本比较、服务管理(systemd/OpenRC)、包管理器封装
└── modules/
    ├── 01-swap.sh            # Swap 创建、重建与删除
    ├── 02-bbr.sh             # BBR 开关与 XanMod (BBRv3) 安装
    ├── 03-kernel.sh          # BDP 自适应内核调优、状态查看与快照回滚
    ├── 04-timezone-dns.sh    # 时区设置与自定义 DNS / DNS64
    ├── 05-system.sh          # 服务清理、系统更新、journald 限制、系统清理、常用工具、系统详情
    ├── 06-docker.sh          # Docker 安装、daemon.json 配置与容器/镜像管理
    ├── 07-ssh.sh             # SSH 密钥与密码认证安全切换
    ├── 08-singbox.sh         # sing-box 安装与管理
    ├── 09-komari.sh          # komari-agent (Go / Zig) 安装与管理
    ├── 10-mihomo.sh          # mihomo 安装与管理
    ├── 11-mirror.sh          # CentOS / Debian / Ubuntu / Alpine 软件源更换
    ├── 12-reinstall.sh       # bin456789/reinstall 系统重装集成
    ├── 13-ddns-go.sh         # ddns-go 安装与管理
    └── 99-main.sh            # 自动模式、CLI 参数分发与交互式主菜单入口
```

### 本地开发与重新构建

修改源码时请编辑 `lib/` 或 `modules/` 下的文件（不要直接修改 `build/init.sh`），完成后执行构建：

- **Linux / macOS / Git Bash：**

  ```bash
  bash build.sh
  # 或指定输出路径
  bash build.sh ./dist/init.sh
  ```

- **Windows PowerShell：**

  ```powershell
  .\build.ps1
  # 或指定输出路径
  .\build.ps1 -OutFile .\dist\init.sh
  ```

构建流程会按字典序合并 `lib/*.sh` 与 `modules/*.sh`，自动去除非首文件 shebang、统一转换为 UTF-8 (无 BOM) `LF` 换行，并调用 `bash -n` 校验语法（Windows 下如检测到 Git Bash 也会自动校验）。

---

## 脚本生成的系统文件清单

为便于审计与回滚，脚本采用 drop-in 文件优先策略，尽量不直接破坏系统原生配置：

| 文件路径 | 所属模块 | 说明 |
| --- | --- | --- |
| `/swapfile`、`/etc/sysctl.d/99-swap.conf` | Swap | Swap 文件及 `vm.swappiness` 持久化配置 |
| `/etc/sysctl.d/99-bbr.conf`、`/etc/modules-load.d/bbr.conf` | BBR | BBR 拥塞控制与内核模块开机加载配置 |
| `/etc/sysctl.d/99-optimize.conf` | 内核调优 | BDP 自适应内核优化参数 |
| `/var/lib/vps-init/sysctl-snapshot.conf` | 内核调优 | 首次优化前可写 sysctl 快照（回滚后自动删除） |
| `/etc/modprobe.d/99-vps-init-conntrack.conf` | 内核调优 | `nf_conntrack` 哈希桶持久化配置 |
| `/etc/security/limits.d/99-vps-init.conf`、`/etc/systemd/system.conf.d/99-vps-init.conf` | 内核调优 | 文件句柄与进程数限制 drop-in 配置 |
| `/etc/systemd/journald.conf.d/99-vps-init.conf` | 系统清理 | journald 空间与保留时间限制 |
| `/etc/ssh/sshd_config.d/00-vps-init.conf`、`/etc/ssh/sshd_config.bak` | SSH 管理 | SSH 密码认证 drop-in 配置及首次修改备份 |
| `/etc/repo-backup-<时间戳>/` | 软件源更换 | 换源前自动备份的原始仓库配置文件 |
| `/etc/docker/daemon.json`（及 `.bak`） | Docker | Docker 镜像加速、IPv6 与日志轮转配置 |
| `/etc/sing-box/config.json`、`/var/log/sing-box/` | sing-box | sing-box 配置文件与日志目录 |
| `/etc/mihomo/config.yaml`、`/usr/local/bin/mihomo` | mihomo | mihomo 配置文件与二进制文件 |
| `/opt/komari/auto-discovery.json` | komari-agent | 已有 agent 凭证文件（可选） |
| `/etc/ddns-go/config.yaml`、`/usr/local/bin/ddns-go` | ddns-go | ddns-go 配置文件与二进制文件 |

---

## 注意事项

1. **示例配置安全提醒**：首次安装 `sing-box`（`/etc/sing-box/config.json`）或 `mihomo`（`/etc/mihomo/config.yaml`）时，若本地尚无配置文件，脚本会生成包含占位密码、密钥及证书路径的示例模板。**上线使用前请务必通过管理菜单修改为自定义的随机密码、密钥与有效证书路径。**
2. **重装系统风险**：`[20] 重装系统` 会清空整块磁盘上的所有数据且不可恢复，且不支持 OpenVZ / LXC 虚拟化环境；写入重装引导后、重启之前仍可通过 `bash /tmp/reinstall-bin456789/reinstall.sh reset` 取消。
3. **第三方脚本调用**：测速（NodeQuality / TcpQuality）、Docker（`get.docker.com` / `linuxmirrors`）、sing-box 官方安装、komari-agent 安装及系统重装（`bin456789/reinstall`）会通过 HTTPS 拉取对应上游项目脚本执行，请确保服务器具备相应网络连通性。
4. **DNS 持久化提示**：自定义 DNS 会直接修改 `/etc/resolv.conf`（或其符号链接目标），若主机由 `systemd-resolved`、NetworkManager 或 DHCP 接管，重启或租约刷新后可能会被覆盖。
