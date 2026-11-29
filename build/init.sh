#!/bin/bash
# [AUTO-GENERATED] Built by vps_init/build.ps1 - edit source files under vps_init/lib/ or vps_init/modules/
# =============================================================================
# VPS 初始化配置脚本 (交互式)
# 功能：Swap / BBR / 智能内核调优 / 时区 / Docker管理 / 服务清理 / 系统信息
#       软件源更换 (CentOS/Debian/Ubuntu/Alpine, 兼容 deb822) / 重装系统
# 特性：带宽自动探测 / BDP 自适应缓冲 / 文件句柄优化
#       Docker源更换 / daemon.json编辑 / IPv6开关 / 镜像加速
#       IP信息(IPv4/6/运营商/归属地) / CPU/内存/磁盘/网络流量
# 适用：Debian 10+ / Ubuntu 18.04+ / CentOS 7+
# 用法：chmod +x init.sh && sudo ./init.sh
# =============================================================================

# ----------------------------- 颜色输出 --------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; BOLD='\033[1m'; NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step()  { echo -e "\n${CYAN}>>> $1 <<<${NC}"; }

# ----------------------------- 帮助信息 --------------------------------------
show_usage() {
    cat <<'USAGE_EOF'
用法: sudo ./init.sh [选项...]

无参数运行时进入交互式管理面板；传入以下选项可非交互顺序执行：
  -h, --help                 显示此帮助信息
      --info                 查看系统详情
      --tz <时区>            设置时区 (如 Asia/Shanghai)
      --update               更新系统软件包
      --tools                安装常用工具
      --bbr                  开启 BBR 拥塞控制
      --bbr-off              关闭 BBR 拥塞控制
      --swap <MB> [swp]      创建/重建 Swap (默认 swappiness=60)
      --optimize             执行内核与文件句柄优化 (支持环境变量 BW_MBPS / RTT_MS)
      --kernel-status        查看当前内核参数
      --docker               自动安装并配置 Docker
      --cleanup-services     停止并禁用不必要服务
      --clean                清理系统垃圾与日志
      --auto                 执行一键自动优化流程

示例:
  sudo ./init.sh
  sudo ./init.sh --tz Asia/Shanghai --bbr --tools
  BW_MBPS=1000 RTT_MS=120 sudo ./init.sh --optimize
USAGE_EOF
}

case "${1:-}" in
    -h|--help) show_usage; exit 0 ;;
esac

# ----------------------------- 权限检查 --------------------------------------
if [[ $EUID -ne 0 ]]; then
    log_error "请使用 root 或 sudo 运行此脚本"
    exit 1
fi

# ----------------------------- 临时文件清理 ----------------------------------
TEMP_ITEMS=()
cleanup_temp_items() {
    local item
    for item in "${TEMP_ITEMS[@]}"; do
        [[ -n "$item" && -e "$item" ]] && rm -rf "$item" 2>/dev/null || true
    done
    TEMP_ITEMS=()
}
trap cleanup_temp_items EXIT INT TERM

register_temp() {
    [[ -n "${1:-}" ]] && TEMP_ITEMS+=("$1")
}

# ----------------------------- 系统检测 --------------------------------------
OS=""
if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS=$ID
elif [[ -f /etc/redhat-release ]]; then
    OS="centos"
fi

# =============================================================================
# 交互式工具函数
# =============================================================================

# 读取 y/n，默认值可选 (default: y 或 n)
confirm() {
    local prompt="$1"
    local default="${2:-y}"
    local yn

    if [[ "$default" == "y" ]]; then
        read -rp "$(echo -e "${BOLD}${prompt}${NC} [${GREEN}Y${NC}/n]: ")" yn
        yn=${yn:-y}
    else
        read -rp "$(echo -e "${BOLD}${prompt}${NC} [y/${RED}N${NC}]: ")" yn
        yn=${yn:-n}
    fi

    [[ "$yn" =~ ^[Yy]$ ]] && return 0 || return 1
}

# 获取内核主版本号
kernel_version() {
    uname -r | cut -d. -f1,2
}

# 比较版本号: version_ge 5.4 4.9 → true
version_ge() {
    awk -v v1="$1" -v v2="$2" 'BEGIN{
        split(v1, a, "."); split(v2, b, ".")
        for (i=1; i<=length(a) || i<=length(b); i++) {
            if (a[i]+0 > b[i]+0) exit 0
            if (a[i]+0 < b[i]+0) exit 1
        }
        exit 0
    }'
}

# 安全读取 sysctl 值 (优先直读 /proc/sys 避免高频 fork sysctl 进程)
sysctl_get() {
    local key="$1"
    local proc_path="/proc/sys/${key//./\/}"
    if [[ -r "$proc_path" ]]; then
        local val
        val=$(<"$proc_path")
        printf '%s\n' "${val//$'\t'/ }"
        return 0
    fi
    sysctl -n "$key" 2>/dev/null || echo "N/A"
}

# ── 通用 UI / 输入 / 编辑 / 服务辅助函数 ──
MENU_LINE="━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━"

menu_header() {
    local title="$1"
    clear 2>/dev/null || true
    echo ""
    echo -e "  ${CYAN}${MENU_LINE}${NC}"
    echo -e "  ${MAGENTA}${title}${NC}"
    echo ""
}

menu_footer() {
    local back_label="${1:-返回主菜单}"
    echo -e "  ${CYAN}${MENU_LINE}${NC}"
    echo -e "  ${RED}[0]${NC} ${back_label}"
    echo ""
}

prompt_choice() {
    local __var_name="$1"
    local __prompt_text="${2:-▸ 请输入选项: }"
    local __input
    read -rp "$(echo -e "  ${BOLD}${__prompt_text}${NC}")" __input
    printf -v "$__var_name" '%s' "$__input"
}

pause_enter() {
    local msg="${1:-按回车继续...}"
    echo ""
    read -rp "$msg"
}

read_int() {
    local __var_name="$1" __prompt="$2" __default="$3" __min="${4:-1}" __max="${5:-}"
    local __val
    while true; do
        read -rp "$(echo -e "${BOLD}${__prompt}${NC} [${CYAN}${__default}${NC}]: ")" __val
        __val=${__val:-$__default}
        if [[ "$__val" =~ ^[0-9]+$ ]] && (( __val >= __min )) && { [[ -z "$__max" ]] || (( __val <= __max )); }; then
            printf -v "$__var_name" '%s' "$__val"
            return 0
        fi
        if [[ -n "$__max" ]]; then
            log_warn "请输入 ${__min}-${__max} 之间的整数"
        else
            log_warn "请输入 >= ${__min} 的整数"
        fi
    done
}

# 通用配置文件编辑 (优先 $EDITOR，依次回退 vim/nano/vi)
# 返回 0 表示已通过编辑器编辑；返回 1 表示无可用编辑器 (已打印文件内容)
edit_config_file() {
    local file="$1"
    local default_content="${2:-}"
    local dir
    dir=$(dirname "$file")
    mkdir -p "$dir"
    if [[ ! -f "$file" && -n "$default_content" ]]; then
        printf '%s\n' "$default_content" > "$file"
    fi

    local editor="" cand
    for cand in "${EDITOR:-}" vim nano vi; do
        if [[ -n "$cand" ]] && command -v "$cand" &>/dev/null; then
            editor="$cand"
            break
        fi
    done

    if [[ -z "$editor" ]]; then
        log_warn "未找到可用编辑器 (vim/nano/vi)，当前配置内容如下："
        cat "$file" 2>/dev/null || true
        log_info "请手动编辑: $file"
        return 1
    fi

    "$editor" "$file"
    return 0
}

# 通用服务基础菜单 (1-5: 启动/停止/重启/开启自启/关闭自启)
print_service_base_menu() {
    echo -e "  ${GREEN}[1]${NC} 启动服务"
    echo -e "  ${RED}[2]${NC} 停止服务"
    echo -e "  ${CYAN}[3]${NC} 重启服务"
    echo -e "  ${GREEN}[4]${NC} 开启自启"
    echo -e "  ${RED}[5]${NC} 关闭自启"
}

handle_service_base_action() {
    local svc="$1" choice="$2" pre_restart_hook="${3:-}"
    case "$choice" in
        1) manage_service start "$svc";   log_info "${svc} 已启动" ;;
        2) manage_service stop "$svc";    log_info "${svc} 已停止" ;;
        3)
            [[ -n "$pre_restart_hook" ]] && "$pre_restart_hook"
            manage_service restart "$svc"
            log_info "${svc} 已重启"
            ;;
        4) manage_service enable "$svc";  log_info "已开启 ${svc} 自启" ;;
        5) manage_service disable "$svc"; log_info "已关闭 ${svc} 自启" ;;
        *) return 1 ;;
    esac
    return 0
}

# 按组打印 sysctl 参数
print_sysctl_group() {
    local title="$1"; shift
    local p
    echo ""
    echo -e "  ${CYAN}── ${title} ──${NC}"
    for p in "$@"; do
        printf "  %-45s = %s\n" "$p" "$(sysctl_get "$p")"
    done
}

# 通用服务管理封装函数 (适配 Systemd / OpenRC)
manage_service() {
    local action="$1"
    local service="$2"

    if command -v systemctl &>/dev/null; then
        case "$action" in
            start)   systemctl start "$service" 2>/dev/null || true ;;
            stop)    systemctl stop "$service" 2>/dev/null || true ;;
            restart) systemctl restart "$service" 2>/dev/null || true ;;
            enable)  systemctl enable "$service" 2>/dev/null || true ;;
            disable) systemctl disable "$service" 2>/dev/null || true ;;
            status)  systemctl is-active --quiet "$service" 2>/dev/null ;;
        esac
    elif command -v rc-service &>/dev/null; then
        case "$action" in
            start)   rc-service "$service" start 2>/dev/null || true ;;
            stop)    rc-service "$service" stop 2>/dev/null || true ;;
            restart) rc-service "$service" restart 2>/dev/null || true ;;
            enable)  rc-update add "$service" default 2>/dev/null || true ;;
            disable) rc-update del "$service" default 2>/dev/null || true ;;
            status)  rc-service "$service" status 2>/dev/null | grep -q "started" ;;
        esac
    fi
}

# 判断服务是否存在 (适配 Systemd / OpenRC)
service_exists() {
    local svc="$1"
    if command -v systemctl &>/dev/null; then
        systemctl cat "$svc.service" &>/dev/null
    elif command -v rc-service &>/dev/null; then
        [[ -f "/etc/init.d/$svc" ]]
    else
        return 1
    fi
}

# ── 检测国家/地区（单次缓存，避免重复请求） ──
COUNTRY_CACHE=""
detect_country() {
    if [[ -z "$COUNTRY_CACHE" ]]; then
        COUNTRY_CACHE=$(curl -s --max-time 3 ipinfo.io/country 2>/dev/null || echo "")
    fi
}

# ── 判断包是否已安装 (适配各包管理器，避免 command -v 对无可执行文件的包误判) ──
pkg_installed() {
    local pkg="$1"
    if command -v dpkg &>/dev/null; then
        dpkg -s "$pkg" &>/dev/null
    elif command -v rpm &>/dev/null; then
        rpm -q "$pkg" &>/dev/null
    elif command -v apk &>/dev/null; then
        apk info -e "$pkg" &>/dev/null
    elif command -v pacman &>/dev/null; then
        pacman -Qi "$pkg" &>/dev/null
    elif command -v opkg &>/dev/null; then
        opkg status "$pkg" 2>/dev/null | grep -q '^Status: install ok installed'
    elif command -v pkg &>/dev/null; then
        pkg info -e "$pkg" &>/dev/null
    else
        return 1
    fi
}

# ── 通用包安装函数（适配多种包管理器） ──
# 索引刷新 / epel-release 只做一次，待装包合并为单次安装
APT_UPDATED=0
install_pkg() {
    if [[ $# -eq 0 ]]; then
        log_error "未提供软件包参数!"
        return 1
    fi

    local need=() p
    for p in "$@"; do
        pkg_installed "$p" || need+=("$p")
    done
    if [[ ${#need[@]} -eq 0 ]]; then
        return 0
    fi

    log_info "待安装: ${need[*]}"
    if command -v dnf &>/dev/null; then
        dnf install -y epel-release || true
        dnf install -y "${need[@]}"
    elif command -v yum &>/dev/null; then
        yum install -y epel-release || true
        yum install -y "${need[@]}"
    elif command -v apt &>/dev/null; then
        if [[ "$APT_UPDATED" -eq 0 ]]; then
            DEBIAN_FRONTEND=noninteractive apt update -y && APT_UPDATED=1
        fi
        DEBIAN_FRONTEND=noninteractive apt install -y "${need[@]}"
    elif command -v apk &>/dev/null; then
        apk add --no-cache "${need[@]}"
    elif command -v pacman &>/dev/null; then
        pacman -Syu --noconfirm
        pacman -S --noconfirm --needed "${need[@]}"
    elif command -v zypper &>/dev/null; then
        zypper refresh
        zypper install -y "${need[@]}"
    elif command -v opkg &>/dev/null; then
        opkg update
        opkg install "${need[@]}"
    elif command -v pkg &>/dev/null; then
        pkg update
        pkg install -y "${need[@]}"
    else
        log_error "未知的包管理器!"
        return 1
    fi
}

# ── 列出已启用 swap (busybox swapon 无 --show, 回退 /proc/swaps) ──
swap_list() {
    if swapon --show 2>/dev/null; then
        return 0
    fi
    awk 'NR>1 {printf "%-24s %-8s %s KB\n", $1, $2, $3}' /proc/swaps 2>/dev/null
}

# ── free -h 兜底 (busybox free 可能不支持 -h) ──
free_h() {
    free -h 2>/dev/null || free -m 2>/dev/null || free 2>/dev/null
}

# ── 列出物理网卡名 (去除 @ifX 后缀, 排除常见虚拟接口) ──
list_physical_ifaces() {
    ip -o link show 2>/dev/null | awk -F': ' '{
        iface = $2
        sub(/@.*/, "", iface)
        if (iface !~ /^(lo|docker|veth|br-|virbr|tun|tap|wg|tailscale|zt|cilium|flannel|cni|cali|podman)/ && iface !~ /ovs/) {
            print iface
        }
    }'
}

# =============================================================================
# 1. Swap 创建
# =============================================================================
create_swap() {
    local size_mb="$1"
    local swappiness_val="$2"

    log_step "创建 Swap"

    local available_mb
    available_mb=$(df -mP / | awk '$NF=="/"{print $(NF-2)}')

    # 检查是否已存在 swap
    if swap_list | grep -q .; then
        # 估算删除旧文件型 swap 后可释放的空间 (MB)
        local reclaimable_mb
        reclaimable_mb=$(awk 'NR>1 && $2=="file" {sum += int($3/1024)} END{print sum+0}' /proc/swaps 2>/dev/null)
        log_warn "系统已存在 Swap:"
        swap_list
        log_info "磁盘可用: ${available_mb}MB (旧 Swap 文件约可释放: ${reclaimable_mb}MB)"
        if (( available_mb + reclaimable_mb < size_mb )); then
            log_error "即使删除旧 Swap，磁盘空间仍不足！可用: $((available_mb + reclaimable_mb))MB, 需要: ${size_mb}MB"
            return 1
        fi
        if ! confirm "是否需要重新创建 Swap (会先删除旧的)?" "n"; then
            log_info "跳过 Swap 创建"
            return 0
        fi

        # 关闭所有旧 swap 并清理 fstab
        log_info "正在删除旧的 Swap..."

        # 从 /proc/swaps 读取实际的 swap 文件路径
        local old_swaps=() old_swap
        while IFS= read -r old_swap; do
            [[ -n "$old_swap" ]] && old_swaps+=("$old_swap")
        done < <(awk 'NR>1 && $1 ~ /^\// {print $1}' /proc/swaps)
        swapoff -a 2>/dev/null || true

        # 移除 fstab 中所有 swap 条目
        sed -i '/[[:space:]]swap[[:space:]]/d' /etc/fstab

        # 删除实际的 swap 文件
        for old_swap in "${old_swaps[@]}"; do
            if [[ -f "$old_swap" ]]; then
                rm -f "$old_swap" && log_info "  已删除: $old_swap"
            fi
        done

        # 删除旧 Swap 后重新检测可用空间
        available_mb=$(df -mP / | awk '$NF=="/"{print $(NF-2)}')
    fi

    if [[ $available_mb -lt $size_mb ]]; then
        log_error "磁盘空间不足！可用: ${available_mb}MB, 需要: ${size_mb}MB"
        return 1
    fi

    local swap_file="/swapfile"
    log_info "创建 ${size_mb}MB Swap 文件: ${swap_file}"

    # GNU dd 才支持 status=progress (Alpine BusyBox dd 不支持)
    local dd_extra=()
    dd --version 2>&1 | grep -qi gnu && dd_extra=(status=progress)

    # fallocate 更快；若文件系统 (如 Btrfs) 导致 swapon 失败则自动回退 dd，失败时清理残留文件
    local created_ok=false
    if command -v fallocate &>/dev/null && fallocate -l "${size_mb}M" "$swap_file" 2>/dev/null; then
        chmod 600 "$swap_file"
        if mkswap "$swap_file" && swapon "$swap_file" 2>/dev/null; then
            created_ok=true
        else
            log_warn "fallocate 创建的 Swap 无法启用 (可能不支持当前文件系统)，改用 dd 重建..."
            rm -f "$swap_file"
        fi
    fi

    if ! $created_ok; then
        if ! dd if=/dev/zero of="$swap_file" bs=1M count="$size_mb" "${dd_extra[@]}"; then
            rm -f "$swap_file"
            log_error "dd 创建 Swap 文件失败，已清理残留文件"
            return 1
        fi
        chmod 600 "$swap_file"
        if ! mkswap "$swap_file" || ! swapon "$swap_file"; then
            rm -f "$swap_file"
            log_error "Swap 格式化或启用失败，已清理残留文件"
            return 1
        fi
    fi

    # 写入 fstab (精确匹配行首路径，避免误命中注释或相似路径)
    if ! grep -Eq "^[[:space:]]*${swap_file}[[:space:]]" /etc/fstab 2>/dev/null; then
        echo "$swap_file none swap sw 0 0" >> /etc/fstab
    fi

    # Alpine: 确保 OpenRC swap 服务开机启用 (swapon -a 依赖它)
    command -v rc-update &>/dev/null && rc-update add swap boot 2>/dev/null || true

    # 持久化 swappiness → 99-swap.conf (字典序晚于 99-optimize.conf，后执行者生效)
    local swap_conf="/etc/sysctl.d/99-swap.conf"
    cat > "$swap_conf" <<EOF
# Swap 配置 (由 VPS 初始化脚本生成)
vm.swappiness = ${swappiness_val}
EOF
    sysctl -w "vm.swappiness=${swappiness_val}" 2>/dev/null || true

    log_info "Swap 创建完成!"
    swap_list
    free_h
}

# ── 关闭并删除 Swap ──
disable_swap() {
    log_step "关闭 Swap"

    if ! swap_list | grep -q .; then
        log_info "Swap 未启用，无需关闭"
        return 0
    fi

    log_warn "当前 Swap:"
    swap_list
    free_h

    if ! confirm "确认关闭并删除 Swap?" "n"; then
        log_info "已取消"
        return 0
    fi

    # 先记录 swap 文件路径 (swapoff 后 /proc/swaps 即清空，后读会漏删)
    local old_swaps=() old_swap
    while IFS= read -r old_swap; do
        [[ -n "$old_swap" ]] && old_swaps+=("$old_swap")
    done < <(awk 'NR>1 && $1 ~ /^\// {print $1}' /proc/swaps)

    # 关闭所有 swap
    log_info "关闭 Swap..."
    swapoff -a 2>/dev/null || true

    # 删除 fstab 中所有 swap 条目
    sed -i '/[[:space:]]swap[[:space:]]/d' /etc/fstab

    # 删除实际的 swap 文件
    for old_swap in "${old_swaps[@]}"; do
        if [[ -f "$old_swap" ]]; then
            rm -f "$old_swap" && log_info "  已删除: $old_swap"
        fi
    done

    # 清理 swappiness 持久化配置；若存在内核优化配置则恢复其 swappiness
    rm -f /etc/sysctl.d/99-swap.conf
    local opt_swp=""
    if [[ -f /etc/sysctl.d/99-optimize.conf ]]; then
        opt_swp=$(awk -F'=' '/^[[:space:]]*vm\.swappiness[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/sysctl.d/99-optimize.conf)
    fi
    sysctl -w "vm.swappiness=${opt_swp:-60}" 2>/dev/null || true

    log_info "Swap 已关闭并删除"
    free_h
}

# ── Swap 配置菜单 ──
swap_manage() {
    while true; do
        menu_header "Swap 配置"
        echo -e "  ${GREEN}[1]${NC} 创建/重建 Swap"
        echo -e "  ${GREEN}[2]${NC} 关闭并删除 Swap"
        menu_footer
        local sw_choice
        prompt_choice sw_choice
        case $sw_choice in
            1)
                local size swp
                read_int size "Swap 大小 (MB)" 2048 1
                read_int swp "Swappiness 值 (1-100)" 60 1 100
                create_swap "$size" "$swp"
                ;;
            2) disable_swap ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-2" ;;
        esac
        pause_enter
    done
}

# =============================================================================
# 2. BBR 拥塞控制
# =============================================================================
BBR_CONF="/etc/sysctl.d/99-bbr.conf"

enable_bbr() {
    log_step "开启 BBR 拥塞控制"

    local kernel_ver
    kernel_ver=$(kernel_version)

    # BBR 需要内核 >= 4.9
    if ! version_ge "$kernel_ver" "4.9"; then
        log_warn "内核版本 ($(uname -r)) < 4.9，不支持 BBR，请升级内核后重试"
        return 1
    fi

    local current_cc
    current_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)

    if [[ "$current_cc" == "bbr" ]]; then
        log_info "BBR 已启用 (当前: bbr)"
        lsmod 2>/dev/null | grep -q bbr && log_info "bbr 模块已加载" || log_warn "bbr 模块未加载，请重启"
        return 0
    fi

    log_info "当前拥塞控制: ${current_cc}"
    log_info "可用算法: $(sysctl net.ipv4.tcp_available_congestion_control 2>/dev/null)"

    # 加载 tcp_bbr 模块 (内核编译为模块时必须先加载，否则 sysctl 设置无效)
    modprobe tcp_bbr 2>/dev/null || true

    # 开机自动加载模块 (关闭 BBR 时会被 disable_bbr 清理)
    mkdir -p /etc/modules-load.d
    echo 'tcp_bbr' > /etc/modules-load.d/bbr.conf

    # 写入配置
    cat > "$BBR_CONF" <<EOF
net.core.default_qdisc = fq
# net.core.default_qdisc = fq_pie
net.ipv4.tcp_congestion_control = bbr
EOF

    # 应用配置
    sysctl -p "$BBR_CONF" 2>/dev/null || true

    # default_qdisc 仅对新网卡生效，立即切换现有物理网卡 qdisc → fq
    if command -v tc &>/dev/null; then
        local qiface
        while IFS= read -r qiface; do
            [[ -n "$qiface" ]] && tc qdisc replace dev "$qiface" root fq 2>/dev/null || true
        done < <(list_physical_ifaces)
    fi

    # 验证
    sleep 1
    local new_cc
    new_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
    if [[ "$new_cc" == "bbr" ]]; then
        log_info "BBR 开启成功!"
        local qiface
        while IFS= read -r qiface; do
            [[ -n "$qiface" ]] && log_info "  网卡 ${qiface} qdisc: $(tc qdisc show dev "$qiface" 2>/dev/null | awk '$1=="qdisc" {print $2; exit}')"
        done < <(list_physical_ifaces)
        lsmod 2>/dev/null | grep bbr || true
    else
        log_warn "BBR 配置已写入，当前: ${new_cc}，重启后生效"
    fi
}

disable_bbr() {
    log_step "关闭 BBR 拥塞控制"

    local current_cc
    current_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)

    if [[ "$current_cc" != "bbr" ]]; then
        log_info "BBR 未启用，无需关闭 (当前: ${current_cc})"
        return 0
    fi

    rm -f "$BBR_CONF"
    cat > "$BBR_CONF" <<EOF
net.core.default_qdisc = fq_codel
net.ipv4.tcp_congestion_control = cubic
EOF

    # 应用配置
    sysctl -p "$BBR_CONF" 2>/dev/null || true
    sleep 1

    # default_qdisc 仅对新网卡生效，立即切换现有物理网卡 qdisc → fq_codel
    if command -v tc &>/dev/null; then
        local qiface
        while IFS= read -r qiface; do
            [[ -n "$qiface" ]] && tc qdisc replace dev "$qiface" root fq_codel 2>/dev/null || true
        done < <(list_physical_ifaces)
    fi

    # 取消开机自动加载，并尝试卸载模块 (仍被占用时忽略)
    rm -f /etc/modules-load.d/bbr.conf
    modprobe -r tcp_bbr 2>/dev/null || true

    local new_cc
    new_cc=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
    log_info "当前拥塞控制: ${new_cc}"
}

# ── 检测 x86_64 CPU psABI 等级 (1/2/3/4, 0=不满足基线) ──
detect_x86_64_abi_level() {
    awk '
    BEGIN { level = 0 }
    /^flags[[:space:]]*:/ {
        n = split($0, arr, /[[:space:]]+/)
        for (i = 1; i <= n; i++) f[arr[i]] = 1
        if (f["lm"] && f["cmov"] && f["cx8"] && f["fpu"] && f["fxsr"] && f["mmx"] && f["syscall"] && f["sse2"]) {
            level = 1
        }
        if (level == 1 && f["cx16"] && f["lahf_lm"] && f["popcnt"] && f["sse4_1"] && f["sse4_2"] && f["ssse3"]) {
            level = 2
        }
        if (level == 2 && f["avx"] && f["avx2"] && f["bmi1"] && f["bmi2"] && f["f16c"] && f["fma"] && f["abm"] && f["movbe"] && f["xsave"]) {
            level = 3
        }
        if (level == 3 && f["avx512f"] && f["avx512bw"] && f["avx512cd"] && f["avx512dq"] && f["avx512vl"]) {
            level = 4
        }
        exit
    }
    END { print level }
    ' /proc/cpuinfo 2>/dev/null || echo 0
}

# ── 安装 BBRv3 (XanMod 内核, 内置 BBRv3) ──
install_bbr3() {
    log_step "安装 BBRv3 (XanMod 内核)"

    # 仅支持 Debian/Ubuntu (apt)
    if ! command -v apt &>/dev/null; then
        log_error "BBRv3 安装仅支持 Debian/Ubuntu (apt 系统)"
        return 1
    fi

    # 仅支持 x86_64，并根据 CPU 指令集等级匹配对应 XanMod 包，避免装错导致无法开机
    if [[ "$(uname -m)" != "x86_64" ]]; then
        log_error "XanMod 内核仅支持 x86_64 架构 (当前: $(uname -m))"
        return 1
    fi

    local abi_level
    abi_level=$(detect_x86_64_abi_level)
    if ! [[ "$abi_level" =~ ^[1-4]$ ]]; then
        log_error "无法检测 CPU x86-64 指令集等级，已中止安装以防无法开机"
        return 1
    fi
    log_info "检测到 CPU 指令集等级: x86-64-v${abi_level}"

    local codename
    codename=$(lsb_release -sc 2>/dev/null || (. /etc/os-release 2>/dev/null && echo "${VERSION_CODENAME:-}"))
    if [[ -z "$codename" ]]; then
        log_error "无法识别系统发行版代号 (VERSION_CODENAME)，中止安装"
        return 1
    fi

    # 已安装则提示
    if dpkg -l 2>/dev/null | grep -qE '^ii\s+linux-xanmod'; then
        log_info "XanMod 内核已安装:"
        dpkg -l 2>/dev/null | grep -E '^ii\s+linux-xanmod' || true
        if ! confirm "是否重新安装/升级?" "n"; then
            return 0
        fi
    fi

    log_info "当前内核: $(uname -r)"

    log_info "安装依赖..."
    DEBIAN_FRONTEND=noninteractive apt update -y || {
        log_error "apt update 失败，请检查网络和软件源"
        return 1
    }
    DEBIAN_FRONTEND=noninteractive apt install -y gnupg ca-certificates apt-transport-https wget curl || {
        log_error "依赖安装失败"
        return 1
    }

    log_info "添加 XanMod GPG 密钥..."
    install -d -m 0755 /etc/apt/keyrings
    local tmp_key
    tmp_key=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
    register_temp "$tmp_key"
    if ! curl -fsSL --connect-timeout 15 --max-time 60 https://dl.xanmod.org/archive.key -o "$tmp_key" || [[ ! -s "$tmp_key" ]]; then
        rm -f "$tmp_key"
        log_error "下载 XanMod GPG 密钥失败"
        return 1
    fi
    if ! gpg --dearmor -o /etc/apt/keyrings/xanmod-archive-keyring.gpg --yes "$tmp_key"; then
        rm -f "$tmp_key"
        log_error "导入 XanMod GPG 密钥失败"
        return 1
    fi
    rm -f "$tmp_key"

    log_info "添加 XanMod APT 源 (${codename})..."
    rm -f /etc/apt/sources.list.d/xanmod-release.list
    echo "deb [signed-by=/etc/apt/keyrings/xanmod-archive-keyring.gpg] http://deb.xanmod.org ${codename} main" \
        > /etc/apt/sources.list.d/xanmod-release.list

    if ! DEBIAN_FRONTEND=noninteractive apt update -y; then
        log_error "XanMod APT 源更新失败，请检查系统代号 (${codename}) 与网络连接"
        return 1
    fi

    # 仅选择 <= 当前 CPU 指令集等级的可用包，绝不向上兼容安装
    local target_pkg="" cand lv
    for (( lv = abi_level; lv >= 1; lv-- )); do
        for cand in "linux-xanmod-x64v${lv}" "linux-xanmod-lts-x64v${lv}"; do
            if apt-cache show "$cand" &>/dev/null; then
                target_pkg="$cand"
                break 2
            fi
        done
    done

    if [[ -z "$target_pkg" ]]; then
        log_error "XanMod 仓库中未找到适配 x86-64-v${abi_level} 的内核包，已中止安装以防无法开机"
        return 1
    fi

    log_info "安装 ${target_pkg} ..."
    if ! DEBIAN_FRONTEND=noninteractive apt install -y "$target_pkg"; then
        log_error "XanMod 内核安装失败，请检查上方错误信息"
        return 1
    fi

    # 确保 BBR 配置生效 (XanMod 默认已启用 bbr)
    mkdir -p /etc/modules-load.d
    echo 'tcp_bbr' > /etc/modules-load.d/bbr.conf
    cat > "$BBR_CONF" <<EOF
net.core.default_qdisc = fq
net.ipv4.tcp_congestion_control = bbr
EOF

    log_info "XanMod 内核安装完成! (BBRv3)"
    log_info "新内核: $(dpkg -l 2>/dev/null | grep -E '^ii\s+linux-xanmod' | awk '{print $2}' | head -1)"

    if confirm "是否立即重启以启用新内核?" "n"; then
        log_info "3 秒后重启..."
        sleep 3
        reboot
    else
        log_info "稍后请手动重启: reboot"
    fi
}

# ── BBR 管理菜单 ──
bbr_manage() {
    while true; do
        menu_header "BBR 管理"
        echo -e "  ${GREEN}[1]${NC} 开启 BBR"
        echo -e "  ${GREEN}[2]${NC} 关闭 BBR"
        echo -e "  ${MAGENTA}[3]${NC} 安装 BBRv3 (XanMod 内核)"
        menu_footer
        local bb_choice
        prompt_choice bb_choice
        case $bb_choice in
            1) enable_bbr ;;
            2) disable_bbr ;;
            3) install_bbr3 ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-3" ;;
        esac
        pause_enter
    done
}

# =============================================================================
# 3. 系统优化 (自动检测 + 内核网络 + 文件句柄 + VM)
# =============================================================================
auto_kernel_optimize() {
    local enable_network="$1"
    local enable_limits="$2"

    log_step "系统优化"

    # --- 自动检测系统环境 (总物理内存 MB) ---
    local MEM_MB
    MEM_MB=$(awk '/MemTotal/{printf "%d", $2/1024}' /proc/meminfo)

    if [[ "$enable_network" == "true" ]]; then
        log_info "自动检测系统环境..."

        # ── 位宽 (仅用于信息显示) ──
        local ARCH_BIT
        ARCH_BIT=$(getconf LONG_BIT 2>/dev/null || echo 64)

        # ── 目标带宽 (环境变量 BW_MBPS > 自动探测 > 交互输入) ──
        # 1) 从默认路由网卡探测链路速率 (去除 @ifX 后缀, 排除虚拟网卡)
        local MAIN_IFACE DETECTED_SPEED
        MAIN_IFACE=$(ip route show default 2>/dev/null | awk '/default/ {print $5; exit}')
        MAIN_IFACE="${MAIN_IFACE%%@*}"
        [[ -z "$MAIN_IFACE" ]] && MAIN_IFACE=$(list_physical_ifaces | head -n1)

        DETECTED_SPEED=""
        if [[ -n "$MAIN_IFACE" && -f "/sys/class/net/${MAIN_IFACE}/speed" ]]; then
            DETECTED_SPEED=$(cat "/sys/class/net/${MAIN_IFACE}/speed" 2>/dev/null || true)
        fi
        # 虚拟网卡常报 -1/4294967295 (未知)，视为探测失败
        if ! [[ "$DETECTED_SPEED" =~ ^[0-9]+$ ]] || [[ "$DETECTED_SPEED" -lt 10 ]] || [[ "$DETECTED_SPEED" -gt 100000 ]]; then
            DETECTED_SPEED=""
        fi

        # 2) 环境变量 BW_MBPS (自动化场景的显式覆盖，优先级最高)
        local TARGET_SPEED_MBPS="${BW_MBPS:-}"

        # 3) 交互输入: 默认值为探测值 (虚拟网卡常报 10G/25G，默认值封顶 1000 Mbps，可手动覆盖)
        if [[ -z "$TARGET_SPEED_MBPS" ]]; then
            local speed_default=300
            if [[ -n "$DETECTED_SPEED" ]]; then
                if [[ "$DETECTED_SPEED" -gt 1000 ]]; then
                    speed_default=1000
                    log_info "探测到 ${MAIN_IFACE} 链路速率: ${DETECTED_SPEED} Mbps (虚拟口常高于公网带宽，默认值封顶 1000 Mbps，可输入覆盖)"
                else
                    speed_default=$DETECTED_SPEED
                    log_info "探测到 ${MAIN_IFACE} 链路速率: ${DETECTED_SPEED} Mbps，已设为默认值 (可输入覆盖)"
                fi
            fi
            if [[ "${NON_INTERACTIVE:-false}" == "true" || ! -t 0 ]]; then
                TARGET_SPEED_MBPS=$speed_default
                log_info "非交互模式使用带宽默认值: ${TARGET_SPEED_MBPS} Mbps"
            else
                read -rp "$(echo -e "${BOLD}请输入实际公网带宽上限 [Mbps]${NC} [${CYAN}${speed_default}${NC}]: ")" TARGET_SPEED_MBPS
                TARGET_SPEED_MBPS=${TARGET_SPEED_MBPS:-$speed_default}
            fi
        else
            log_info "使用环境变量 BW_MBPS: ${TARGET_SPEED_MBPS} Mbps"
        fi
        if ! [[ "$TARGET_SPEED_MBPS" =~ ^[0-9]+$ ]] || [[ "$TARGET_SPEED_MBPS" -lt 10 ]] || [[ "$TARGET_SPEED_MBPS" -gt 100000 ]]; then
            log_warn "带宽数值无效 (${TARGET_SPEED_MBPS})，使用默认 300"
            TARGET_SPEED_MBPS=300
        fi

        # ── RTT 输入 (环境变量 RTT_MS > 交互输入, 默认 150ms 典型跨域) ──
        local TARGET_RTT_MS="${RTT_MS:-}"
        if [[ -z "$TARGET_RTT_MS" ]]; then
            if [[ "${NON_INTERACTIVE:-false}" == "true" || ! -t 0 ]]; then
                TARGET_RTT_MS=150
                log_info "非交互模式使用 RTT 默认值: ${TARGET_RTT_MS} ms"
            else
                read -rp "$(echo -e "${BOLD}请输入 RTT [ms]${NC} [${CYAN}150${NC}]: ")" TARGET_RTT_MS
                TARGET_RTT_MS=${TARGET_RTT_MS:-150}
            fi
        fi
        if ! [[ "$TARGET_RTT_MS" =~ ^[0-9]+$ ]] || [[ "$TARGET_RTT_MS" -lt 1 ]] || [[ "$TARGET_RTT_MS" -gt 1000 ]]; then
            log_warn "延迟数值无效 (${TARGET_RTT_MS})，使用默认 150"
            TARGET_RTT_MS=150
        fi

        # ── 按内存动态计算 ──
        local FS_FILE_MAX CONNTRACK_MAX RMEM_MAX WMEM_MAX NETDEV_BACKLOG SOMAXCONN TCP_SYN_BACKLOG TW_BUCKETS
        FS_FILE_MAX=$((MEM_MB * 256))
        CONNTRACK_MAX=$((MEM_MB * 64))
        NETDEV_BACKLOG=$((MEM_MB * 8))
        SOMAXCONN=$((MEM_MB * 8))
        TCP_SYN_BACKLOG=$((MEM_MB * 8))
        TW_BUCKETS=$((MEM_MB * 64))

        # ── 自适应 BDP 缓冲 ──
        # BDP(字节) = 带宽Mbps × 125 × RTTms；因 tcp_adv_win_scale=1 会保留一半缓冲作 skb 元数据开销，×2 保证有效通告窗口达到 ~1×BDP
        local DYNAMIC_BUFFER=$(( TARGET_SPEED_MBPS * 125 * TARGET_RTT_MS * 2 ))

        # 动态计算内存安全红线 (阶梯式比例)
        local DIVISOR
        if [[ "$MEM_MB" -le 512 ]]; then
            DIVISOR=8  # <=512M: 单连接最大 12.5%
        elif [[ "$MEM_MB" -le 2048 ]]; then
            DIVISOR=10 # <=2G: 单连接最大 10%
        else
            DIVISOR=20 # >2G: 单连接最大 5%
        fi

        local MEM_CAP=$(( MEM_MB * 1048576 / DIVISOR ))

        # 应用限制 (封顶 64MB，兼顾高带宽与防慢速大窗连接 OOM)
        [[ "$DYNAMIC_BUFFER" -gt 67108864 ]]  && DYNAMIC_BUFFER=67108864   # 绝对封顶 64MB
        [[ "$DYNAMIC_BUFFER" -gt "$MEM_CAP" ]] && DYNAMIC_BUFFER=$MEM_CAP  # 内存红线
        [[ "$DYNAMIC_BUFFER" -lt 4194304 ]]   && DYNAMIC_BUFFER=4194304    # 保底 4MB (最后生效，不被红线打穿)

        RMEM_MAX=$DYNAMIC_BUFFER
        WMEM_MAX=$DYNAMIC_BUFFER

        # ── 新连接默认缓冲 (小内存进一步收敛，依赖 tcp_moderate_rcvbuf=1 按需自动扩窗) ──
        local RMEM_DEFAULT=262144 WMEM_DEFAULT=262144
        local TCP_RMEM_DEFAULT=262144 TCP_WMEM_DEFAULT=131072
        if [[ "$MEM_MB" -le 512 ]]; then
            RMEM_DEFAULT=131072
            WMEM_DEFAULT=131072
            TCP_RMEM_DEFAULT=131072
            TCP_WMEM_DEFAULT=65536
        fi

        # 设定保底下限（适配 512MB ~ 1GB 小内存机器）
        [[ "$CONNTRACK_MAX" -lt 65536 ]]     && CONNTRACK_MAX=65536
        [[ "$TW_BUCKETS" -lt 65536 ]]        && TW_BUCKETS=65536
        [[ "$SOMAXCONN" -lt 8192 ]]          && SOMAXCONN=8192
        [[ "$TCP_SYN_BACKLOG" -lt 8192 ]]    && TCP_SYN_BACKLOG=8192
        [[ "$NETDEV_BACKLOG" -lt 16384 ]]    && NETDEV_BACKLOG=16384

        # ── 安全上限 (防止极端值) ──
        [[ "$FS_FILE_MAX" -lt 1048576 ]]     && FS_FILE_MAX=1048576
        [[ "$FS_FILE_MAX" -gt 16777216 ]]    && FS_FILE_MAX=16777216
        [[ "$CONNTRACK_MAX" -gt 4194304 ]]   && CONNTRACK_MAX=4194304
        [[ "$TW_BUCKETS" -gt 2097152 ]]      && TW_BUCKETS=2097152
        [[ "$SOMAXCONN" -gt 65536 ]]         && SOMAXCONN=65536      # 主流服务 backlog 标准上限
        [[ "$TCP_SYN_BACKLOG" -gt 65536 ]]   && TCP_SYN_BACKLOG=65536
        [[ "$NETDEV_BACKLOG" -gt 65536 ]]    && NETDEV_BACKLOG=65536 # 避免积压造成排队延迟

        # ── conntrack 哈希桶 (内核官方推荐 max / 4，经 /sys/module 写入) ──
        local CONNTRACK_BUCKETS=$((CONNTRACK_MAX / 4))
        [[ "$CONNTRACK_BUCKETS" -lt 1024 ]] && CONNTRACK_BUCKETS=1024
        [[ "$CONNTRACK_BUCKETS" -gt 262144 ]] && CONNTRACK_BUCKETS=262144

        log_info "内存: ${MEM_MB}MB (${ARCH_BIT}bit) | 带宽: ${TARGET_SPEED_MBPS}Mbps | RTT: ${TARGET_RTT_MS}ms | file-max: ${FS_FILE_MAX} | conntrack: ${CONNTRACK_MAX}"
        log_info "缓冲(BDP): ${RMEM_MAX}/${WMEM_MAX} ($((RMEM_MAX/1024/1024))MB) | 默认缓冲: ${TCP_RMEM_DEFAULT}/${TCP_WMEM_DEFAULT} | backlog: ${NETDEV_BACKLOG} | somaxconn: ${SOMAXCONN}"

        # ── 优化配置文件 (生成文件，无需备份) ──
        local CONF="/etc/sysctl.d/99-optimize.conf"

        # ── 根据内存设定 VM 参数 ──
        local SWAPPINESS DIRTY_RATIO DIRTY_BG_RATIO
        if [[ "$MEM_MB" -ge 16384 ]]; then
            SWAPPINESS=5
        elif [[ "$MEM_MB" -ge 4096 ]]; then
            SWAPPINESS=10
        elif [[ "$MEM_MB" -ge 1024 ]]; then
            SWAPPINESS=20
        else
            SWAPPINESS=30
        fi
        if [[ "$MEM_MB" -ge 8192 ]]; then
            DIRTY_RATIO=10
            DIRTY_BG_RATIO=3
        else
            DIRTY_RATIO=15
            DIRTY_BG_RATIO=5
        fi

        # ── 收集已存在物理网卡的 IPv6 accept_ra 配置 (防止开启 forwarding 瞬间掉 SLAAC 路由) ──
        local ipv6_ra_lines="" ra_iface ra_key
        while IFS= read -r ra_iface; do
            [[ -n "$ra_iface" ]] || continue
            if [[ -w "/proc/sys/net/ipv6/conf/${ra_iface}/accept_ra" ]]; then
                ra_key="${ra_iface//./\/}"
                ipv6_ra_lines+="net.ipv6.conf.${ra_key}.accept_ra = 2"$'\n'
            fi
        done < <(list_physical_ifaces)

        log_info "写入优化配置 → ${CONF}"
        cat > "$CONF" <<SYSCTL_EOF
# =============================================================================
# 系统内核优化配置
# 生成时间: $(date '+%Y-%m-%d %H:%M:%S')
# 内存: ${MEM_MB}MB | 带宽: ${TARGET_SPEED_MBPS}Mbps | RTT: ${TARGET_RTT_MS}ms | 架构: $(uname -m) (${ARCH_BIT}bit)
# 内核: $(uname -r)
# =============================================================================

# ── 低时延与丢包快速恢复 (Anti-Bufferbloat & Fast Recovery) ──
# net.ipv4.tcp_notsent_lowat = 262144
net.ipv4.tcp_autocorking = 1
net.ipv4.tcp_slow_start_after_idle = 0
net.ipv4.tcp_timestamps = 1
net.ipv4.tcp_sack = 1
net.ipv4.tcp_frto = 2
net.ipv4.tcp_recovery = 1
net.ipv4.tcp_mtu_probing = 1
net.ipv4.tcp_adv_win_scale = 1
net.ipv4.tcp_window_scaling = 1
net.ipv4.tcp_moderate_rcvbuf = 1

# ── 连接生命周期与队列管理 (Handshake, Keepalive, Queues) ──
net.core.somaxconn = ${SOMAXCONN}
net.core.netdev_max_backlog = ${NETDEV_BACKLOG}
net.ipv4.tcp_max_syn_backlog = ${TCP_SYN_BACKLOG}
net.ipv4.tcp_max_tw_buckets = ${TW_BUCKETS}
net.ipv4.tcp_fastopen = 3
net.ipv4.tcp_tw_reuse = 1
net.ipv4.tcp_fin_timeout = 15
net.ipv4.tcp_syn_retries = 4
net.ipv4.tcp_synack_retries = 3
net.ipv4.tcp_keepalive_time = 300
net.ipv4.tcp_keepalive_intvl = 15
net.ipv4.tcp_keepalive_probes = 5
net.ipv4.tcp_abort_on_overflow = 0
net.ipv4.ip_local_port_range = 15000 65535

# ── 套接字收发缓冲区调优 (Socket Buffers) ──
net.core.rmem_max = ${RMEM_MAX}
net.core.wmem_max = ${WMEM_MAX}
net.core.rmem_default = ${RMEM_DEFAULT}
net.core.wmem_default = ${WMEM_DEFAULT}
net.core.optmem_max = 65536
net.ipv4.tcp_rmem = 4096 ${TCP_RMEM_DEFAULT} ${RMEM_MAX}
net.ipv4.tcp_wmem = 4096 ${TCP_WMEM_DEFAULT} ${WMEM_MAX}
net.ipv4.udp_rmem_min = 8192
net.ipv4.udp_wmem_min = 8192
net.ipv4.tcp_no_metrics_save = 1

# ── 数据包转发与网关支持 (Dual-Stack & SLAAC Fix) ──
# 先设置 accept_ra=2 (含已存在物理网卡)，再启用 forwarding，防止 SLAAC 丢默认路由
net.ipv6.conf.all.accept_ra = 2
net.ipv6.conf.default.accept_ra = 2
${ipv6_ra_lines}net.ipv4.ip_forward = 1
net.ipv6.conf.all.forwarding = 1
net.ipv6.conf.default.forwarding = 1

# ── 网络安全与防欺骗加固 (CIS Benchmark) ──
net.ipv4.tcp_syncookies = 1
net.ipv4.conf.all.rp_filter = 2
net.ipv4.conf.default.rp_filter = 2
net.ipv4.conf.all.accept_source_route = 0
net.ipv4.conf.default.accept_source_route = 0
net.ipv4.conf.all.accept_redirects = 0
net.ipv4.conf.default.accept_redirects = 0
net.ipv6.conf.all.accept_redirects = 0
net.ipv6.conf.default.accept_redirects = 0
net.ipv4.conf.all.send_redirects = 0
net.ipv4.conf.default.send_redirects = 0
net.ipv4.icmp_echo_ignore_broadcasts = 1
net.ipv4.icmp_ignore_bogus_error_responses = 1

# ── 文件系统与虚拟内存 (FS & VM) ──
fs.file-max = ${FS_FILE_MAX}
fs.nr_open = 1048576
vm.swappiness = ${SWAPPINESS}
vm.dirty_ratio = ${DIRTY_RATIO}
vm.dirty_background_ratio = ${DIRTY_BG_RATIO}
vm.overcommit_memory = 0
vm.vfs_cache_pressure = 100

# ── 内核崩溃恢复 (Panic Auto-Reboot) ──
kernel.panic = 10
kernel.panic_on_oops = 0
kernel.hung_task_panic = 0
kernel.softlockup_panic = 0
vm.panic_on_oom = 0

# ── CPU 调度与 NUMA 平衡 ──
kernel.sched_autogroup_enabled = 0
$(if [[ -f /proc/sys/kernel/numa_balancing ]]; then
    echo "kernel.numa_balancing = 0"
else
    echo "# numa_balancing 不支持，已跳过"
fi)

# ── 连接跟踪调优 (Netfilter Conntrack) ──
$(if [[ -f /proc/sys/net/netfilter/nf_conntrack_max ]]; then
    echo "net.netfilter.nf_conntrack_max = ${CONNTRACK_MAX}"
    echo "net.netfilter.nf_conntrack_generic_timeout = 60"
    echo "net.netfilter.nf_conntrack_icmp_timeout = 3"
    echo "net.netfilter.nf_conntrack_tcp_timeout_syn_sent = 15"
    echo "net.netfilter.nf_conntrack_tcp_timeout_syn_recv = 15"
    echo "net.netfilter.nf_conntrack_tcp_timeout_max_retrans = 60"
    echo "net.netfilter.nf_conntrack_tcp_max_retrans = 3"
    echo "net.netfilter.nf_conntrack_tcp_timeout_unacknowledged = 30"
    echo "net.netfilter.nf_conntrack_tcp_timeout_established = 1800"
    echo "net.netfilter.nf_conntrack_tcp_timeout_fin_wait = 15"
    echo "net.netfilter.nf_conntrack_tcp_timeout_close_wait = 15"
    echo "net.netfilter.nf_conntrack_tcp_timeout_last_ack = 15"
    echo "net.netfilter.nf_conntrack_tcp_timeout_close = 5"
    echo "net.netfilter.nf_conntrack_tcp_timeout_time_wait = 30"
    echo "net.netfilter.nf_conntrack_udp_timeout = 10"
    echo "net.netfilter.nf_conntrack_udp_timeout_stream = 120"
else
    echo "# conntrack 未启用，跳过"
fi)
SYSCTL_EOF

        # ── 首次优化前快照当前可写参数值 (供无重启回滚，跳过只读键) ──
        local SNAP="/var/lib/vps-init/sysctl-snapshot.conf"
        if [[ ! -f "$SNAP" ]]; then
            mkdir -p /var/lib/vps-init
            log_info "生成优化前快照 → ${SNAP}"
            local snap_key snap_val snap_proc
            {
                echo "# 首次优化前的 sysctl 参数快照 (由脚本生成，回滚后自动删除)"
                while read -r snap_key; do
                    snap_proc="/proc/sys/${snap_key//./\/}"
                    if [[ -w "$snap_proc" ]]; then
                        snap_val=$(sysctl_get "$snap_key")
                        [[ "$snap_val" != "N/A" ]] && echo "$snap_key = $snap_val"
                    fi
                done < <(grep -oE '^[a-zA-Z0-9._/-]+' "$CONF")
            } > "$SNAP"
        fi

        # ── conntrack 哈希桶需通过 /sys/module 写入并持久化到 modprobe.d (sysctl 键为只读) ──
        if [[ -w /sys/module/nf_conntrack/parameters/hashsize ]]; then
            echo "$CONNTRACK_BUCKETS" > /sys/module/nf_conntrack/parameters/hashsize 2>/dev/null || true
            mkdir -p /etc/modprobe.d
            cat > /etc/modprobe.d/99-vps-init-conntrack.conf <<CT_EOF
# Conntrack 哈希桶持久化配置 (由 VPS 初始化脚本生成)
options nf_conntrack hashsize=${CONNTRACK_BUCKETS}
CT_EOF
        fi

        # 避免旧的 99-swap.conf 在重启后按字典序覆盖 99-optimize.conf 的 vm.swappiness
        if [[ -f /etc/sysctl.d/99-swap.conf ]]; then
            rm -f /etc/sysctl.d/99-swap.conf
            log_info "已移除旧的 99-swap.conf，由 99-optimize.conf 统一管理 vm.swappiness=${SWAPPINESS}"
        fi

        # 应用配置 (逐个应用，跳过不支持的)
        log_info "应用 sysctl 配置..."
        local apply_errors
        apply_errors=$(sysctl -p "$CONF" 2>&1 >/dev/null || true)
        if [[ -n "$apply_errors" ]]; then
            log_warn "检测到部分参数当前内核不支持，已自动跳过："
            echo "$apply_errors" | sed 's/^/    /'
        fi

        log_info "内核网络优化完成!"
    else
        log_warn "跳过内核网络优化"
    fi

    # --- 文件句柄 (使用 drop-in 目录，不改动系统原文件，升级无冲突) ---
    if [[ "$enable_limits" == "true" ]]; then
        log_info "优化文件句柄限制..."

        if [[ -d /etc/security ]]; then
            mkdir -p /etc/security/limits.d
            cat > /etc/security/limits.d/99-vps-init.conf <<'LIMITS_EOF'
# 文件句柄优化 (由 VPS 初始化脚本生成)
* soft nofile 512000
* hard nofile 512000
* soft nproc 65535
* hard nproc 65535
root soft nofile 512000
root hard nofile 512000
root soft nproc 65535
root hard nproc 65535
LIMITS_EOF
            log_info "已写入: /etc/security/limits.d/99-vps-init.conf"
        fi

        if command -v systemctl &>/dev/null || [[ -d /etc/systemd ]]; then
            mkdir -p /etc/systemd/system.conf.d
            cat > /etc/systemd/system.conf.d/99-vps-init.conf <<'SYSTEMD_EOF'
[Manager]
DefaultLimitNOFILE=1048576
SYSTEMD_EOF
            command -v systemctl &>/dev/null && systemctl daemon-reload 2>/dev/null || true
            log_info "已写入: /etc/systemd/system.conf.d/99-vps-init.conf (重启或执行 systemctl daemon-reexec 后对所有服务生效)"
        fi
    else
        log_warn "跳过文件句柄优化"
    fi

    log_info "系统优化完成!"
}

# ── 内核调优子菜单 ──
kernel_tuning_manage() {
    while true; do
        menu_header "内核调优"
        echo -e "  ${CYAN}[1]${NC} 自动检测并优化"
        echo -e "  ${CYAN}[2]${NC} 当前内核参数"
        echo -e "  ${CYAN}[3]${NC} 回滚优化设置"
        menu_footer
        local sub
        prompt_choice sub
        case $sub in
            1) auto_kernel_optimize "true" "true" ;;
            2) show_kernel_status ;;
            3)
                if confirm "确认回滚优化配置?" "n"; then
                    restore_network_defaults
                fi
                ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-3" ;;
        esac
        pause_enter
    done
}

# =============================================================================
# 10. 查看当前内核优化状态
# =============================================================================
show_kernel_status() {
    log_step "当前内核参数"

    # 分组与 /etc/sysctl.d/99-optimize.conf 保持一致
    print_sysctl_group "低时延与丢包快速恢复" \
        net.ipv4.tcp_notsent_lowat net.ipv4.tcp_autocorking \
        net.ipv4.tcp_slow_start_after_idle net.ipv4.tcp_timestamps \
        net.ipv4.tcp_sack net.ipv4.tcp_frto net.ipv4.tcp_recovery \
        net.ipv4.tcp_mtu_probing net.ipv4.tcp_adv_win_scale \
        net.ipv4.tcp_window_scaling net.ipv4.tcp_moderate_rcvbuf

    print_sysctl_group "连接生命周期与队列" \
        net.core.somaxconn net.core.netdev_max_backlog \
        net.ipv4.tcp_max_syn_backlog net.ipv4.tcp_max_tw_buckets \
        net.ipv4.tcp_fastopen net.ipv4.tcp_tw_reuse net.ipv4.tcp_fin_timeout \
        net.ipv4.tcp_syn_retries net.ipv4.tcp_synack_retries \
        net.ipv4.tcp_keepalive_time net.ipv4.tcp_keepalive_intvl \
        net.ipv4.tcp_keepalive_probes net.ipv4.tcp_abort_on_overflow \
        net.ipv4.ip_local_port_range net.ipv4.tcp_congestion_control \
        net.core.default_qdisc

    print_sysctl_group "套接字缓冲区" \
        net.core.rmem_max net.core.wmem_max net.core.rmem_default \
        net.core.wmem_default net.core.optmem_max net.ipv4.tcp_rmem \
        net.ipv4.tcp_wmem net.ipv4.udp_rmem_min net.ipv4.udp_wmem_min \
        net.ipv4.tcp_no_metrics_save

    print_sysctl_group "转发与 IPv6 (SLAAC)" \
        net.ipv4.ip_forward net.ipv6.conf.all.forwarding \
        net.ipv6.conf.default.forwarding net.ipv6.conf.all.accept_ra \
        net.ipv6.conf.default.accept_ra

    print_sysctl_group "安全防护 (CIS)" \
        net.ipv4.tcp_syncookies net.ipv4.conf.all.rp_filter \
        net.ipv4.conf.default.rp_filter net.ipv4.conf.all.accept_source_route \
        net.ipv4.conf.default.accept_source_route net.ipv4.conf.all.accept_redirects \
        net.ipv4.conf.default.accept_redirects net.ipv6.conf.all.accept_redirects \
        net.ipv6.conf.default.accept_redirects net.ipv4.conf.all.send_redirects \
        net.ipv4.conf.default.send_redirects net.ipv4.icmp_echo_ignore_broadcasts \
        net.ipv4.icmp_ignore_bogus_error_responses

    print_sysctl_group "文件系统与虚拟内存" \
        fs.file-max fs.nr_open vm.swappiness vm.dirty_ratio \
        vm.dirty_background_ratio vm.overcommit_memory vm.vfs_cache_pressure

    print_sysctl_group "内核崩溃恢复" \
        kernel.panic kernel.panic_on_oops kernel.hung_task_panic \
        kernel.softlockup_panic vm.panic_on_oom

    print_sysctl_group "CPU 调度与 NUMA" \
        kernel.sched_autogroup_enabled kernel.numa_balancing

    print_sysctl_group "连接跟踪 (Netfilter)" \
        net.netfilter.nf_conntrack_max net.netfilter.nf_conntrack_buckets \
        net.netfilter.nf_conntrack_generic_timeout net.netfilter.nf_conntrack_icmp_timeout \
        net.netfilter.nf_conntrack_tcp_max_retrans net.netfilter.nf_conntrack_tcp_timeout_close \
        net.netfilter.nf_conntrack_tcp_timeout_close_wait net.netfilter.nf_conntrack_tcp_timeout_established \
        net.netfilter.nf_conntrack_tcp_timeout_fin_wait net.netfilter.nf_conntrack_tcp_timeout_last_ack \
        net.netfilter.nf_conntrack_tcp_timeout_max_retrans net.netfilter.nf_conntrack_tcp_timeout_syn_recv \
        net.netfilter.nf_conntrack_tcp_timeout_syn_sent net.netfilter.nf_conntrack_tcp_timeout_time_wait \
        net.netfilter.nf_conntrack_tcp_timeout_unacknowledged net.netfilter.nf_conntrack_udp_timeout \
        net.netfilter.nf_conntrack_udp_timeout_stream
    echo ""

    if [[ -f /etc/sysctl.d/99-optimize.conf ]]; then
        log_info "优化配置已安装: /etc/sysctl.d/99-optimize.conf"
    else
        log_warn "未检测到优化配置文件"
    fi
}

# =============================================================================
# 11. 回滚网络优化配置
# =============================================================================
restore_network_defaults() {
    log_step "回滚优化配置"

    local CONF="/etc/sysctl.d/99-optimize.conf"
    local SNAP="/var/lib/vps-init/sysctl-snapshot.conf"
    if [[ -f "$CONF" ]] || [[ -f "$SNAP" ]]; then
        # 有快照 → 先按优化前快照即时还原参数 (无需重启)
        # CONF 即使已被手动删除，只要快照还在也能还原
        if [[ -f "$SNAP" ]]; then
            sysctl -p "$SNAP" 2>/dev/null || true
            log_info "已按优化前快照即时还原内核参数"
        else
            log_warn "未找到优化前快照，参数将在重启后回到内核默认"
        fi
        rm -f "$CONF" "$SNAP"
        sysctl --system 2>/dev/null || true
        log_info "已删除优化配置，恢复系统默认"
    else
        log_warn "没有优化配置需要回滚"
    fi

    # 清理 conntrack 哈希桶 modprobe 持久化配置
    if [[ -f /etc/modprobe.d/99-vps-init-conntrack.conf ]]; then
        rm -f /etc/modprobe.d/99-vps-init-conntrack.conf
        log_info "已删除: /etc/modprobe.d/99-vps-init-conntrack.conf"
    fi

    # 删除 drop-in 配置 (兼容回滚旧版 .bak 备份)
    if [[ -f /etc/security/limits.d/99-vps-init.conf ]]; then
        rm -f /etc/security/limits.d/99-vps-init.conf
        log_info "已删除: /etc/security/limits.d/99-vps-init.conf"
    fi
    if [[ -f /etc/security/limits.conf.bak ]]; then
        cp -a /etc/security/limits.conf.bak /etc/security/limits.conf
        rm -f /etc/security/limits.conf.bak
        log_info "已从备份恢复: /etc/security/limits.conf"
    fi

    if [[ -f /etc/systemd/system.conf.d/99-vps-init.conf ]]; then
        rm -f /etc/systemd/system.conf.d/99-vps-init.conf
        command -v systemctl &>/dev/null && systemctl daemon-reload 2>/dev/null || true
        log_info "已删除: /etc/systemd/system.conf.d/99-vps-init.conf"
    fi
    if [[ -f /etc/systemd/system.conf.bak ]]; then
        cp -a /etc/systemd/system.conf.bak /etc/systemd/system.conf
        rm -f /etc/systemd/system.conf.bak
        log_info "已从备份恢复: /etc/systemd/system.conf"
    fi

    log_info "优化配置已回滚完毕"
}

# =============================================================================
# 4. 时区设置
# =============================================================================
set_timezone() {
    # 常用时区列表
    local TZ_LIST=(
        "Asia/Shanghai" "Asia/Hong_Kong" "Asia/Taipei" "Asia/Singapore" "Asia/Tokyo"
        "Asia/Seoul" "Asia/Kolkata" "Asia/Dubai" "Europe/London" "Europe/Berlin"
        "Europe/Moscow" "America/New_York" "America/Chicago" "America/Los_Angeles" "UTC"
    )

    # 设置时区: timedatectl 优先, 无 systemd 回落 localtime 链接
    tz_apply() {
        local tz="$1"
        if ! [[ "$tz" =~ ^[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*$ ]]; then
            log_error "时区格式无效: $tz"
            return 1
        fi
        if [[ ! -f "/usr/share/zoneinfo/$tz" ]]; then
            # Alpine 等系统默认无 tzdata, 自动安装后重试
            install_pkg tzdata
        fi
        if [[ ! -f "/usr/share/zoneinfo/$tz" ]]; then
            log_error "时区不存在 (tzdata 安装失败?): $tz"
            return 1
        fi
        if command -v timedatectl &>/dev/null && timedatectl set-timezone "$tz" 2>/dev/null; then
            return 0
        fi
        ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime 2>/dev/null || \
            cp -f "/usr/share/zoneinfo/$tz" /etc/localtime
        return 0
    }

    tz_show() {
        local cur
        cur=$( (timedatectl 2>/dev/null || true) | awk '/Time zone/{print $3}')
        [[ -z "$cur" ]] && cur=$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||')
        [[ -z "$cur" ]] && cur=$(date +"%Z")
        echo "$cur"
    }

    # 传参时直接设置 (自动模式无交互), 否则进入选择菜单
    if [[ -n "$1" ]]; then
        tz_apply "$1"
        log_info "当前时间: $(date '+%Y-%m-%d %H:%M:%S %Z')"
        return
    fi

    while true; do
        menu_header "时区设置"
        echo -e "  当前时区: ${GREEN}$(tz_show)${NC}   当前时间: ${GREEN}$(date '+%Y-%m-%d %H:%M:%S')${NC}"
        echo ""

        local i
        for i in "${!TZ_LIST[@]}"; do
            echo -e "  ${CYAN}[$((i + 1))]${NC} ${TZ_LIST[$i]}"
        done
        echo -e "  ${CYAN}[c]${NC} 自定义时区 (如 Europe/Paris)"
        menu_footer
        local choice tz=""
        prompt_choice choice

        case $choice in
            0) break ;;
            c)
                local tz_input
                read -rp "$(echo -e "${BOLD}请输入时区${NC} (如 Europe/Paris): ")" tz_input
                tz="$tz_input"
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#TZ_LIST[@]} )); then
                    tz="${TZ_LIST[$((choice - 1))]}"
                else
                    log_warn "无效选项，请输入 0-${#TZ_LIST[@]} 或 c"
                fi
                ;;
        esac

        if [[ -n "$tz" ]]; then
            if tz_apply "$tz"; then
                log_info "时区已设置为 ${tz} (当前: $(tz_show) $(date '+%Y-%m-%d %H:%M:%S %Z'))"
            fi
        fi
        pause_enter
    done
}

# =============================================================================
# 4.5 自定义 DNS 设置 (先备份再写入, 支持 DNS64 服务器选择)
# =============================================================================
set_dns() {
    # 目标 resolv.conf (符号链接解析到真实文件)
    local RESOLV="/etc/resolv.conf"
    local RESOLV_REAL="$RESOLV"
    if [[ -L "$RESOLV" ]]; then
        RESOLV_REAL=$(readlink -f "$RESOLV" 2>/dev/null || echo "$RESOLV")
        log_warn "${RESOLV} 是符号链接，实际写入: ${RESOLV_REAL}"
    fi
    [[ -f "$RESOLV_REAL" ]] || touch "$RESOLV_REAL"

    # DNS64 提供商 (名称 + 空格分隔的 nameserver 列表, 新增只需加数组元素)
    local DNS_NAMES=("nat64.net" "Trex" "level66" "go6Labs" "Cloudflare" "Google" "Christian Dresel" "IPng" "Tuxis")
    local DNS_SERVERS=(
        "2a00:1098:2b::1 2a00:1098:2c::1 2a01:4ff:f0:9876::1 2a01:4f8:c2c:123f::1 2a01:4f9:c010:3f02::1"
        "2001:67c:2b0::4 2001:67c:2b0::6"
        "2001:67c:2960::64 2001:67c:2960::6464 2001:67c:2960:5353:5353:5353:5353:5353 2001:67c:2960:6464:6464:6464:6464:6464"
        "2001:67c:27e4::60 2001:67c:27e4::64 2001:67c:27e4:15::64 2001:67c:27e4:15::6411"
        "2606:4700:4700::64 2606:4700:4700::6400"
        "2001:4860:4860::64 2001:4860:4860::6464"
        "2a0b:f4c0:4d:53::1 2a01:4f8:221:2d08::213"
        "2a02:898::146:1"
        "2a03:7900:2:0:31:3:104:161"
    )

    # 首次修改前备份 (与脚本其他备份逻辑一致)
    dns_backup() {
        if [[ ! -f "${RESOLV_REAL}.bak" ]]; then
            cp -a "$RESOLV_REAL" "${RESOLV_REAL}.bak"
            log_info "已备份: ${RESOLV_REAL} → ${RESOLV_REAL}.bak"
        else
            log_info "已有备份 ${RESOLV_REAL}.bak，跳过备份"
        fi
    }

    # 校验单个 IPv4 / IPv6 地址格式，防止通配符或非法内容写坏 resolv.conf
    is_valid_ipv4() {
        local ip="$1" o
        [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
        local octets=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}")
        for o in "${octets[@]}"; do
            [[ "$o" =~ ^0[0-9] ]] && return 1
            (( 10#$o <= 255 )) || return 1
        done
        return 0
    }

    is_valid_ipv6() {
        local ip="$1"
        [[ "$ip" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
        [[ "$ip" == *:* ]] || return 1
        [[ "$ip" == *:::* ]] && return 1
        local without_dc="${ip/::/}"
        [[ "$without_dc" == *::* ]] && return 1

        local has_dc=false
        [[ "$ip" == *::* ]] && has_dc=true
        if ! $has_dc; then
            [[ "$ip" == :* || "$ip" == *: ]] && return 1
        else
            [[ "$ip" == :[^:]* || "$ip" == *[^:]: ]] && return 1
        fi

        local IFS=':' groups=() g count=0
        read -ra groups <<< "$ip"
        for g in "${groups[@]}"; do
            [[ -z "$g" ]] && continue
            [[ "$g" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
            count=$((count + 1))
        done
        if $has_dc; then
            (( count <= 7 )) || return 1
        else
            (( count == 8 )) || return 1
        fi
        return 0
    }

    is_valid_ip() {
        is_valid_ipv4 "$1" || is_valid_ipv6 "$1"
    }

    # 按数组逐行安全写入 nameserver (避免未引号分词与通配符展开)
    dns_write() {
        local tmp_resolv addr
        tmp_resolv=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
        register_temp "$tmp_resolv"
        for addr in "$@"; do
            printf 'nameserver %s\n' "$addr" >> "$tmp_resolv"
        done
        cat "$tmp_resolv" > "$RESOLV_REAL"
        rm -f "$tmp_resolv"
    }

    dns_show() {
        while IFS= read -r dns_line; do
            [[ -n "$dns_line" ]] || continue
            printf "  ${GREEN}%s${NC}\n" "$dns_line"
        done < "$RESOLV_REAL"
    }

    while true; do
        menu_header "自定义 DNS 设置"
        echo -e "  ${CYAN}当前 DNS:${NC}"
        dns_show
        echo ""

        local i ncount
        for i in "${!DNS_NAMES[@]}"; do
            ncount=$(wc -w <<< "${DNS_SERVERS[$i]}")
            echo -e "  ${CYAN}[$((i + 1))]${NC} ${DNS_NAMES[$i]} (${ncount})"
        done
        echo -e "  ${CYAN}[c]${NC} 自定义 DNS 服务器"
        echo -e "  ${CYAN}[r]${NC} 还原默认 DNS"
        menu_footer
        local choice servers=""
        prompt_choice choice

        case $choice in
            0) break ;;
            r)
                if [[ -f "${RESOLV_REAL}.bak" ]]; then
                    cp -a "${RESOLV_REAL}.bak" "$RESOLV_REAL"
                    rm -f "${RESOLV_REAL}.bak"
                    log_info "已还原默认 DNS"
                else
                    log_warn "未找到备份 ${RESOLV_REAL}.bak，无法还原"
                fi
                ;;
            c)
                local dns_input
                read -rp "$(echo -e "${BOLD}请输入 DNS 服务器 (空格分隔)${NC}: ")" dns_input
                if [[ -n "$dns_input" ]]; then
                    servers="$dns_input"
                else
                    log_warn "未输入任何 DNS，已取消"
                fi
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#DNS_NAMES[@]} )); then
                    servers="${DNS_SERVERS[$((choice - 1))]}"
                else
                    log_warn "无效选项，请输入 0-${#DNS_NAMES[@]}、c 或 r"
                fi
                ;;
        esac

        # 统一校验 → 备份 → 写入 → 展示
        if [[ -n "$servers" ]]; then
            local addr_list=() addr valid=true
            read -ra addr_list <<< "$servers"
            if [[ ${#addr_list[@]} -eq 0 ]]; then
                log_warn "未输入有效 DNS，已取消"
                valid=false
            else
                for addr in "${addr_list[@]}"; do
                    if ! is_valid_ip "$addr"; then
                        log_error "无效的 DNS IP 地址: $addr"
                        valid=false
                    fi
                done
            fi
            if $valid; then
                dns_backup
                if dns_write "${addr_list[@]}"; then
                    log_info "DNS 已设置:"
                    dns_show
                    log_warn "若系统由 systemd-resolved/NetworkManager/DHCP 管理，重启或续租后可能被覆盖 (可 chattr +i 或配置对应服务)"
                fi
            else
                log_warn "校验未通过，保留现有 DNS 配置"
            fi
        fi
        echo ""
        read -rp "按回车继续..."
    done
}

# =============================================================================
# 5. 服务清理
# =============================================================================
cleanup_services() {
    log_step "服务清理"
    log_info "清理不必要的服务..."

    local services=("avahi-daemon" "cups" "cupsd" "exim4" "getty@tty1" "serial-getty@ttyS0")
    local svc
    for svc in "${services[@]}"; do
        if service_exists "$svc"; then
            log_info "停止并禁用: $svc ..."
            manage_service stop "$svc"
            manage_service disable "$svc"
        fi
    done
    log_info "服务清理完成!"
}

# =============================================================================
# 6. 系统更新
# =============================================================================
fix_dpkg() {
    local locks=(/var/lib/dpkg/lock-frontend /var/lib/dpkg/lock /var/cache/apt/archives/lock)
    local busy=false lock

    if command -v fuser &>/dev/null; then
        for lock in "${locks[@]}"; do
            if [[ -e "$lock" ]] && fuser "$lock" &>/dev/null; then
                busy=true
                break
            fi
        done
    elif pgrep -x 'apt|apt-get|dpkg|aptitude|unattended-upgr' &>/dev/null; then
        busy=true
    fi

    if [[ "$busy" = "true" ]]; then
        log_warn "检测到 apt/dpkg 进程正在占用包锁，强杀可能导致包数据库损坏"
        if ! confirm "是否强制终止正在运行的 apt/dpkg 进程并清理锁文件?" "n"; then
            log_warn "已取消，请等待现有 apt/dpkg 任务完成后重试"
            return 1
        fi
        # 使用精确进程名匹配 (-x)，先 TERM 后 KILL，避免误杀无关进程
        pkill -TERM -x 'apt|apt-get|dpkg|aptitude' 2>/dev/null || true
        sleep 2
        pkill -KILL -x 'apt|apt-get|dpkg|aptitude' 2>/dev/null || true
        rm -f "${locks[@]}"
    fi

    DEBIAN_FRONTEND=noninteractive dpkg --configure -a 2>/dev/null || true
}

linux_update() {
    log_step "系统更新"

    if command -v dnf &>/dev/null; then
        dnf -y update
    elif command -v yum &>/dev/null; then
        yum -y update
    elif command -v apt &>/dev/null; then
        fix_dpkg || return 1
        DEBIAN_FRONTEND=noninteractive apt update -y && APT_UPDATED=1
        DEBIAN_FRONTEND=noninteractive apt full-upgrade -y
    elif command -v apk &>/dev/null; then
        apk update && apk upgrade
    elif command -v pacman &>/dev/null; then
        pacman -Syu --noconfirm
    else
        log_error "不支持的包管理器"
        return 1
    fi

    log_info "系统更新完成!"
}

# =============================================================================
# 7. journald 日志限制 (立即清理 + 持久化，重启不失效)
# =============================================================================
# ── journald 持久化限制配置 (使用 drop-in 目录，确保 [Journal] 段完整) ──
persist_journald_limits() {
    if command -v journalctl &>/dev/null || [[ -d /etc/systemd ]]; then
        local dropin_dir="/etc/systemd/journald.conf.d"
        local dropin_conf="${dropin_dir}/99-vps-init.conf"
        mkdir -p "$dropin_dir"
        cat > "$dropin_conf" <<'JOURNALD_EOF'
[Journal]
SystemMaxUse=10M
MaxRetentionSec=3day
JOURNALD_EOF
        manage_service restart systemd-journald
        log_info "journald 持久化配置完成 (${dropin_conf}): 最大 10M / 最长 3 天"
    else
        log_warn "未检测到 systemd/journald，跳过持久化配置"
    fi
}

setup_journald() {
    # 无 systemd/journalctl 的系统如 Alpine 整体静默跳过
    if command -v journalctl &>/dev/null; then
        log_info "清理并限制 journald 日志 (10M / 3天)"

        # 立即清理现有日志
        journalctl --rotate || true
        journalctl --vacuum-time=3d || true
        journalctl --vacuum-size=10M || true

        persist_journald_limits
    fi
}

# =============================================================================
# 8. 系统清理
# =============================================================================
linux_clean() {
    log_step "系统清理"

    if command -v dnf &>/dev/null; then
        rpm --rebuilddb
        dnf autoremove -y
        dnf clean all
        dnf makecache
    elif command -v yum &>/dev/null; then
        rpm --rebuilddb
        yum autoremove -y
        yum clean all
        yum makecache
    elif command -v apt &>/dev/null; then
        fix_dpkg || return 1
        apt autoremove --purge -y
        apt clean -y
        apt autoclean -y
    elif command -v apk &>/dev/null; then
        apk update
        apk cache clean
        rm -rf /var/cache/apk/* 2>/dev/null || true
    elif command -v pacman &>/dev/null; then
        local orphans
        orphans=$(pacman -Qdtq 2>/dev/null)
        [[ -n "$orphans" ]] && pacman -Rns "$orphans" --noconfirm 2>&1 || true
        pacman -Scc --noconfirm
    else
        log_error "不支持的包管理器"
        return 1
    fi

    # 清理所有历史归档日志 (保留目录结构与活跃日志，复用 setup_journald)
    log_info "清理系统日志..."
    find /var/log -type f \( -name '*.gz' -o -name '*.old' -o -name '*.1' \) -delete 2>/dev/null || true
    setup_journald

    log_info "系统清理完成!"
}

# =============================================================================
# 8. 常用工具安装
# =============================================================================
linux_tools() {
    log_step "常用工具安装"
    local tools=("curl" "wget" "sudo" "jq" "htop" "vim" "unzip" "tar" "tree" "git" "bash" "ca-certificates" "rsync" "tmux")

    # apt-transport-https 仅 Debian/Ubuntu 需要
    if command -v apt &>/dev/null; then
        tools+=("apt-transport-https")
    fi
    # openrc 仅 Alpine 需要
    if command -v apk &>/dev/null && ! command -v rc-service &>/dev/null; then
        tools+=("openrc")
    fi
    local to_install=()
    local t

    # 用包管理器查询判断, 避免 command -v 对 ca-certificates 这类无可执行文件的包误判
    for t in "${tools[@]}"; do
        if pkg_installed "$t"; then
            log_info "$t 已安装，跳过"
        else
            to_install+=("$t")
        fi
    done

    if [[ ${#to_install[@]} -eq 0 ]]; then
        log_info "全部工具已安装!"
        return 0
    fi

    log_info "待安装: ${to_install[*]}"
    install_pkg "${to_install[@]}"
    log_info "常用工具安装完成!"
}

# =============================================================================
# 12. 系统信息展示 (IP / 系统 / 硬件)
# =============================================================================
show_system_info() {
    clear 2>/dev/null || true

    echo -e "  ${CYAN}━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━${NC}"
    echo -e "  ${MAGENTA}VPS 系统信息${NC}"
    echo ""

    # ── IP 信息 ──
    log_step "IP 信息"
    local ipv4="" ipv6="" country="" city="" isp_info=""

    # ipinfo 失败时用 ip-api 兜底, 再失败用纯文本 IP 源; curl 未装则自动安装
    if ! command -v curl &>/dev/null; then
        log_info "未安装 curl，正在自动安装..."
        install_pkg curl || true
    fi

    if command -v curl &>/dev/null; then
        local ipinfo_json
        ipinfo_json=$(curl -s --max-time 3 ipinfo.io 2>/dev/null || echo "")
        [[ -z "$ipinfo_json" ]] && ipinfo_json=$(curl -s --max-time 3 "http://ip-api.com/json?lang=zh-CN" 2>/dev/null || echo "")

        # ipinfo 字段: ip/city/country/org; ip-api 字段: query/city/country/isp
        ipv4=$(echo "$ipinfo_json" | awk -F'"' '/"ip"|"query"/{print $4; exit}')
        country=$(echo "$ipinfo_json" | awk -F'"' '/"country"/{print $4; exit}')
        city=$(echo "$ipinfo_json" | awk -F'"' '/"city"/{print $4; exit}')
        isp_info=$(echo "$ipinfo_json" | awk -F'"' '/"org"|"isp"/{print $4; exit}')

        if [[ -z "$ipv4" ]]; then
            ipv4=$(curl -s --max-time 3 ip.sb 2>/dev/null || curl -s --max-time 3 ifconfig.me 2>/dev/null || echo "")
        fi

        ipv6=$(curl -s --max-time 2 v6.ipinfo.io/ip 2>/dev/null || curl -s --max-time 2 ipv6.icanhazip.com 2>/dev/null || echo "")
    else
        log_warn "curl 安装失败，IP 信息获取跳过 (可手动安装 curl 后重试)"
    fi
    [[ -z "$ipv4" ]] && ipv4="获取失败"
    [[ -z "$ipv6" ]] && ipv6="无/获取失败"

    echo -e "  IPv4 地址:     ${GREEN}${ipv4}${NC}"
    echo -e "  IPv6 地址:     ${GREEN}${ipv6}${NC}"
    echo -e "  运营商:        ${GREEN}${isp_info:-未知}${NC}"
    echo -e "  地理位置:      ${GREEN}${country:-未知} ${city:-}${NC}"

    # ── 系统信息 ──
    log_step "系统信息"
    local hostname os_info kernel_ver runtime dns_info timezone
    local congestion_alg queue_alg

    hostname=$(uname -n)
    os_info=$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d '=' -f2 | tr -d '"')
    [[ -z "$os_info" ]] && os_info="$(grep '^ID=' /etc/os-release 2>/dev/null | cut -d= -f2) $(grep 'VERSION_ID=' /etc/os-release 2>/dev/null | cut -d= -f2 | tr -d '"')"
    kernel_ver=$(uname -r)
    congestion_alg=$(sysctl -n net.ipv4.tcp_congestion_control 2>/dev/null)
    queue_alg=$(sysctl -n net.core.default_qdisc 2>/dev/null || echo "N/A")
    dns_info=$(awk '/^nameserver/{printf "%s ", $2} END {print ""}' /etc/resolv.conf)

    runtime=$(awk -F. '{d=int($1/86400);h=int(($1%86400)/3600);m=int(($1%3600)/60);
        if(d>0) printf "%d天 ",d; if(h>0) printf "%d时 ",h; printf "%d分",m}' /proc/uptime)

    timezone=$( (timedatectl 2>/dev/null || true) | awk '/Time zone/{print $3}')
    [[ -z "$timezone" ]] && timezone=$(date +"%Z")

    local tcp_count udp_count
    if command -v ss &>/dev/null; then
        tcp_count=$(ss -tH 2>/dev/null | wc -l || echo "0")
        udp_count=$(ss -uH 2>/dev/null | wc -l || echo "0")
    else
        # Alpine busybox 无 ss, 回退 netstat (跳过 2 行表头与 LISTEN 项)
        tcp_count=$(netstat -tan 2>/dev/null | grep -v LISTEN | tail -n +3 | wc -l)
        udp_count=$(netstat -uan 2>/dev/null | tail -n +3 | wc -l)
    fi

    echo -e "  主机名:        ${GREEN}${hostname}${NC}"
    echo -e "  系统版本:      ${GREEN}${os_info}${NC}"
    echo -e "  内核版本:      ${GREEN}${kernel_ver}${NC}"
    echo -e "  运行时长:      ${GREEN}${runtime}${NC}"
    echo -e "  时区:          ${GREEN}${timezone}${NC}"
    echo -e "  拥塞算法:      ${GREEN}${congestion_alg} ${queue_alg}${NC}"
    echo -e "  DNS 地址:      ${GREEN}${dns_info}${NC}"
    echo -e "  TCP连接数:     ${GREEN}${tcp_count}${NC}"
    echo -e "  UDP连接数:     ${GREEN}${udp_count}${NC}"

    # ── 硬件信息 ──
    log_step "硬件信息"
    local cpu_model cpu_cores cpu_freq cpu_usage mem_info swap_info disk_info

    cpu_model=$(lscpu 2>/dev/null | awk -F': +' '/Model name:/ {print $2; exit}')
    [[ -z "$cpu_model" ]] && cpu_model=$(awk -F': ' '/model name/{print $2; exit}' /proc/cpuinfo 2>/dev/null)

    cpu_cores=$(nproc)

    cpu_freq=$(awk '/cpu MHz/{printf "%.1f GHz", $4/1000; exit}' /proc/cpuinfo 2>/dev/null)

    # CPU 使用率 (计入 nice/iowait/irq/softirq/steal 全部分量)
    local stat1 stat2 idle1 total1 idle2 total2 v
    read -ra stat1 < <(awk '/^cpu /{for(i=2;i<=NF;i++) printf "%s ", $i; print ""}' /proc/stat)
    idle1=$(( ${stat1[3]:-0} + ${stat1[4]:-0} ))
    total1=0; for v in "${stat1[@]}"; do total1=$((total1 + v)); done
    sleep 1
    read -ra stat2 < <(awk '/^cpu /{for(i=2;i<=NF;i++) printf "%s ", $i; print ""}' /proc/stat)
    idle2=$(( ${stat2[3]:-0} + ${stat2[4]:-0} ))
    total2=0; for v in "${stat2[@]}"; do total2=$((total2 + v)); done
    cpu_usage=$(awk -v t1="$total1" -v t2="$total2" -v i1="$idle1" -v i2="$idle2" 'BEGIN{
        dt = t2 - t1; di = i2 - i1
        if (dt > 0) printf "%.1f", (dt - di) * 100 / dt
        else print "0.0"
    }' 2>/dev/null || echo "N/A")

    mem_info=$(free -m | awk 'NR==2{printf "%s/%sMiB (%.0f%%)", $3, $2, $3*100/$2}')
    swap_info=$(free -m | awk 'NR==3{if($2+0==0) print "无"; else printf "%s/%sMiB (%.0f%%)", $3, $2, $3*100/$2}')
    disk_info=$(df -hP / | awk '$NF=="/"{printf "%s/%s (%s)", $(NF-3), $(NF-4), $(NF-1)}')

    # 网络总流量 (排除回环与常见虚拟接口，兼容大字节数无空格紧贴冒号格式)
    local rx_total tx_total
    IFS=$'\t' read -r rx_total tx_total < <(awk '
    NR > 2 {
        gsub(/:/, " ", $0)
        if ($1 !~ /^(lo|docker|veth|br-|virbr|tun|tap|wg|tailscale|zt|cilium|flannel|cni|cali|podman)/ && $1 !~ /ovs/) {
            rx += $2; tx += $10
        }
    }
    function fmt(b) {
        if (b >= 1073741824) return sprintf("%.2f GB", b / 1073741824)
        if (b >= 1048576)    return sprintf("%.2f MB", b / 1048576)
        return sprintf("%.2f KB", b / 1024)
    }
    END { printf "%s\t%s\n", fmt(rx + 0), fmt(tx + 0) }' /proc/net/dev)

    echo -e "  CPU 型号:      ${GREEN}${cpu_model:-未知}${NC}"
    echo -e "  CPU 核心:      ${GREEN}${cpu_cores} 核${NC}"
    echo -e "  CPU 频率:      ${GREEN}${cpu_freq:-未知}${NC}"
    echo -e "  CPU 使用:      ${GREEN}${cpu_usage}%${NC}"
    echo -e "  物理内存:      ${GREEN}${mem_info}${NC}"
    echo -e "  Swap:          ${GREEN}${swap_info}${NC}"
    echo -e "  磁盘占用:      ${GREEN}${disk_info}${NC}"
    echo -e "  总接收:        ${GREEN}${rx_total:-0}${NC}"
    echo -e "  总发送:        ${GREEN}${tx_total:-0}${NC}"

    echo ""
}

# ── 卸载 Docker ──
uninstall_docker() {
    log_info "卸载 Docker..."

    manage_service stop docker
    manage_service disable docker

    if command -v apt &>/dev/null; then
        apt remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
        apt autoremove -y 2>/dev/null || true
    elif command -v dnf &>/dev/null; then
        dnf remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
    elif command -v yum &>/dev/null; then
        yum remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
    elif command -v apk &>/dev/null; then
        apk del docker docker-cli-compose containerd 2>/dev/null || true
    fi

    rm -rf /var/lib/docker /var/lib/containerd /etc/docker 2>/dev/null
    log_info "Docker 已卸载"
}

# =============================================================================
# 9. 安装 Docker
# =============================================================================
install_docker() {
    local mode="${1:-interactive}"
    [[ "$mode" != "auto" ]] && clear 2>/dev/null || true
    log_step "安装 Docker"

    if command -v docker &>/dev/null; then
        log_info "Docker 已安装: $(docker --version 2>/dev/null)"
        if [[ "$mode" = "auto" ]]; then
            log_info "自动模式跳过重复安装 Docker"
            return 0
        fi
        if confirm "Docker 已存在，是否重新安装?" "n"; then
            uninstall_docker
        else
            return 0
        fi
    fi

    install_pkg curl

    local docker_choice=1
    if [[ "$mode" != "auto" ]]; then
        echo -e "\n${MAGENTA}请选择 Docker 安装方式:${NC}"
        echo -e "  ${CYAN}[1]${NC} 系统存储库安装 (官方推荐)"
        echo -e "  ${CYAN}[2]${NC} 官方脚本 (get.docker.com)"
        echo -e "  ${CYAN}[3]${NC} linuxmirrors 一键脚本"
        echo -e "  ${RED}[0]${NC} 返回"
        while true; do
            read -rp "$(echo -e "${BOLD}请选择 (0-3)${NC} [${CYAN}1${NC}]: ")" docker_choice
            docker_choice=${docker_choice:-1}
            [[ "$docker_choice" =~ ^[0-3]$ ]] && break
            log_warn "请输入 0-3"
        done

        [[ "$docker_choice" == "0" ]] && return 0
    fi

    # Alpine: get.docker.com 与 linuxmirrors 均不支持, 自动回落 apk 系统仓库
    if command -v apk &>/dev/null && [[ "$docker_choice" != "1" ]]; then
        log_warn "该安装方式不支持 Alpine, 已自动改用系统存储库 (apk) 安装"
        docker_choice=1
    fi

    detect_country

    if [[ "$docker_choice" = "1" ]]; then
        install_docker_repo || return 1
    elif [[ "$docker_choice" = "2" ]]; then
        log_info "使用 Docker 官方脚本安装..."
        if [[ "$COUNTRY_CACHE" = "CN" ]]; then
            curl -fsSL https://get.docker.com | sh -s -- --mirror Aliyun
        else
            curl -fsSL https://get.docker.com | sh
        fi
    else
        log_info "使用 linuxmirrors 脚本安装..."
        if [[ "$COUNTRY_CACHE" = "CN" ]]; then
            bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) \
                --source mirrors.huaweicloud.com/docker-ce \
                --source-registry docker.1ms.run \
                --protocol https \
                --use-intranet-source false \
                --install-latest true \
                --close-firewall false \
                --ignore-backup-tips
        else
            bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) \
                --source download.docker.com \
                --source-registry registry.hub.docker.com \
                --protocol https \
                --use-intranet-source false \
                --install-latest true \
                --close-firewall false \
                --ignore-backup-tips
        fi
    fi

    if ! command -v docker &>/dev/null; then
        log_error "Docker 安装未成功，请检查上方错误信息"
        return 1
    fi

    # ── 配置 daemon.json（linuxmirrors 已自带配置，不盲目覆盖） ──
    if [[ "$docker_choice" = "3" ]]; then
        if confirm "linuxmirrors 已配置 Docker 镜像源，是否仍使用脚本默认模板覆盖 daemon.json?" "n"; then
            log_info "配置 Docker daemon..."
            configure_docker_daemon
        else
            log_info "保留 linuxmirrors 生成的 daemon.json"
        fi
    else
        log_info "配置 Docker daemon..."
        configure_docker_daemon
    fi

    log_info "Docker 状态: $(manage_service status docker && echo 'started' || echo 'inactive')"
    docker --version 2>/dev/null || true
    docker compose version 2>/dev/null || true
}

# ── 系统存储库安装 Docker（官方推荐方式，支持 Debian/Ubuntu/CentOS/RHEL/Fedora） ──
install_docker_repo() {
    log_info "使用系统存储库安装 Docker..."

    # ── 卸载冲突软件包 ──
    local pkg
    if command -v apt &>/dev/null; then
        for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
            apt remove -y "$pkg" 2>/dev/null || true
        done
    elif command -v dnf &>/dev/null; then
        dnf remove -y docker docker-client docker-client-latest docker-common \
            docker-latest docker-latest-logrotate docker-logrotate docker-engine \
            podman runc 2>/dev/null || true
    elif command -v yum &>/dev/null; then
        yum remove -y docker docker-client docker-client-latest docker-common \
            docker-latest docker-latest-logrotate docker-logrotate docker-engine \
            podman runc 2>/dev/null || true
    fi

    install_pkg ca-certificates curl
    detect_country

    local docker_host="https://download.docker.com"
    [[ "$COUNTRY_CACHE" = "CN" ]] && docker_host="https://mirrors.aliyun.com/docker-ce"

    if command -v apt &>/dev/null; then
        # ── Debian/Ubuntu ──
        local docker_os="$ID"
        case "$ID" in
            linuxmint|pop|elementary|zorin) docker_os="ubuntu" ;;
            raspbian|kali)                  docker_os="debian" ;;
        esac
        log_info "添加 Docker GPG 密钥..."
        install -m 0755 -d /etc/apt/keyrings
        local gpg_url="${docker_host}/linux/${docker_os}/gpg"
        curl -fsSL "$gpg_url" -o /etc/apt/keyrings/docker.asc 2>/dev/null || {
            curl -fsSL "https://download.docker.com/linux/${docker_os}/gpg" -o /etc/apt/keyrings/docker.asc
        }
        chmod a+r /etc/apt/keyrings/docker.asc

        log_info "添加 Docker APT 源..."
        local codename
        codename=$( (. /etc/os-release && echo "${VERSION_CODENAME:-}") 2>/dev/null || echo "")
        if [[ "$ID" = "kali" ]] || [[ "$codename" = "kali-rolling" ]]; then
            codename="bookworm"
            log_info "Kali Linux 使用 Debian (${codename}) Docker 存储库"
        fi
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] ${docker_host}/linux/${docker_os} ${codename} stable" \
            > /etc/apt/sources.list.d/docker.list
        apt update -y && APT_UPDATED=1
        apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    elif command -v dnf &>/dev/null; then
        # ── Fedora / CentOS 8+ / RHEL 8+ ──
        dnf install -y dnf-plugins-core
        local docker_distro="fedora"
        case "$ID" in
            centos|rhel|almalinux|rocky|ol|amzn) docker_distro="centos" ;;
        esac
        dnf config-manager --add-repo "${docker_host}/linux/${docker_distro}/docker-ce.repo"
        sed -i "s|https://download.docker.com|${docker_host}|g" /etc/yum.repos.d/docker-ce.repo 2>/dev/null || true
        dnf install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    elif command -v yum &>/dev/null; then
        # ── CentOS 7 / RHEL 7 ──
        yum install -y yum-utils
        yum-config-manager --add-repo "${docker_host}/linux/centos/docker-ce.repo"
        sed -i "s|https://download.docker.com|${docker_host}|g" /etc/yum.repos.d/docker-ce.repo 2>/dev/null || true
        yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    elif command -v apk &>/dev/null; then
        # ── Alpine ──
        log_info "启用 Alpine community 仓库..."
        sed -i 's|^#\(.*/community\)$|\1|' /etc/apk/repositories 2>/dev/null || true
        apk update
        # 确保 OpenRC 已安装
        if ! command -v rc-service &>/dev/null; then
            log_info "安装 OpenRC..."
            apk add --no-cache openrc
        fi
        apk add --no-cache docker docker-cli-compose
        manage_service enable docker
        manage_service start docker
    else
        log_error "不支持的包管理器，请选择其他安装方式"
        return 1
    fi
}

# ── 重启 Docker (兼容 systemd / OpenRC) ──
docker_restart() {
    manage_service restart docker
}

# ── 配置 Docker daemon.json（镜像加速 + 日志驱动） ──
configure_docker_daemon() {
    detect_country
    mkdir -p /etc/docker
    # 覆盖前备份既有配置 (已有 .bak 则跳过，保留最初原版)
    if [[ -f /etc/docker/daemon.json ]] && [[ ! -f /etc/docker/daemon.json.bak ]]; then
        cp -a /etc/docker/daemon.json /etc/docker/daemon.json.bak
        log_info "已备份: /etc/docker/daemon.json → daemon.json.bak"
    fi
    if [[ "$COUNTRY_CACHE" = "CN" ]]; then
        cat > /etc/docker/daemon.json <<'DOCKEREOF'
{
  "registry-mirrors": [
    "https://docker.1ms.run",
    "https://docker.m.ixdev.cn",
    "https://hub.rat.dev",
    "https://dockerproxy.net",
    "https://docker.m.daocloud.io",
    "https://docker.kejilion.pro",
    "https://hub.1panel.dev",
    "https://dockerproxy.cool",
    "https://docker.apiba.cn",
    "https://proxy.vvvv.ee"
  ],
  "ipv6": false,
  "fixed-cidr-v6": "2001:db8:1::/64",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "2m",
    "max-file": "3"
  }
}
DOCKEREOF
        log_info "已配置国内 Docker 镜像加速 + IPv6(禁用) + 日志驱动"
    else
        cat > /etc/docker/daemon.json <<'DOCKEREOF'
{
  "ipv6": false,
  "fixed-cidr-v6": "2001:db8:1::/64",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "2m",
    "max-file": "3"
  }
}
DOCKEREOF
        log_info "已配置 Docker IPv6(禁用) + 日志驱动"
    fi
    docker_restart
}

# ── 更换 Docker 镜像源（调用 linuxmirrors 脚本） ──
docker_change_mirror() {
    log_step "更换 Docker 源"
    log_info "正在调用 linuxmirrors 一键换源脚本..."
    bash <(curl -sSL https://linuxmirrors.cn/docker.sh) || true
    docker_restart
    log_info "Docker 源更换完成"
}

# ── 编辑 daemon.json ──
docker_edit_daemon() {
    log_step "编辑 daemon.json"
    if edit_config_file "/etc/docker/daemon.json" "{}"; then
        log_info "配置已保存，重启 Docker..."
        docker_restart
        log_info "Docker 已重启"
    fi
}

# ── 开启 Docker IPv6 ──
docker_ipv6_on() {
    log_step "开启 Docker IPv6 访问"

    # 确保 jq 已安装
    install_pkg jq || {
        log_error "无法安装 jq，请手动安装后重试"
        return 1
    }

    local CONFIG_FILE="/etc/docker/daemon.json"
    mkdir -p /etc/docker

    # 如果配置文件不存在，创建默认配置
    if [[ ! -f "$CONFIG_FILE" ]]; then
        cat > "$CONFIG_FILE" <<'EOF'
{
  "ipv6": true,
  "fixed-cidr-v6": "2001:db8:1::/64",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "2m",
    "max-file": "3"
  }
}
EOF
        log_info "已创建 daemon.json 并开启 IPv6"
        docker_restart
        return 0
    fi

    # 检查当前是否已开启 IPv6
    local current_ipv6
    current_ipv6=$(jq -r '.ipv6 // false' "$CONFIG_FILE" 2>/dev/null)
    if [[ "$current_ipv6" == "true" ]]; then
        log_info "Docker IPv6 已经开启，无需重复操作"
        return 0
    fi

    # 使用 jq 更新配置
    local tmp_file
    tmp_file=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
    register_temp "$tmp_file"
    jq '. + {"ipv6": true, "fixed-cidr-v6": "2001:db8:1::/64"}' "$CONFIG_FILE" > "$tmp_file" 2>/dev/null
    if [[ -s "$tmp_file" ]]; then
        mv "$tmp_file" "$CONFIG_FILE"
        log_info "已开启 Docker IPv6"
    else
        rm -f "$tmp_file"
        log_warn "jq 处理失败"
        return 1
    fi

    docker_restart
    log_info "Docker 已重启，IPv6 已开启"
}

# ── 关闭 Docker IPv6 ──
docker_ipv6_off() {
    log_step "关闭 Docker IPv6 访问"

    # 确保 jq 已安装
    install_pkg jq || {
        log_error "无法安装 jq，请手动安装后重试"
        return 1
    }

    local CONFIG_FILE="/etc/docker/daemon.json"

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_info "配置文件不存在，无需操作"
        return 0
    fi

    local current_ipv6
    current_ipv6=$(jq -r '.ipv6 // false' "$CONFIG_FILE" 2>/dev/null)
    if [[ "$current_ipv6" != "true" ]]; then
        log_info "Docker IPv6 已经关闭，无需重复操作"
        return 0
    fi

    local tmp_file
    tmp_file=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
    register_temp "$tmp_file"
    jq '.ipv6 = false' "$CONFIG_FILE" > "$tmp_file" 2>/dev/null
    if [[ -s "$tmp_file" ]]; then
        mv "$tmp_file" "$CONFIG_FILE"
        log_info "已关闭 Docker IPv6"
    else
        rm -f "$tmp_file"
        log_warn "jq 处理失败"
        return 1
    fi

    docker_restart
    log_info "Docker 已重启，IPv6 已关闭"
}

# =============================================================================
# 13. Docker 管理
# =============================================================================
# ── 检测 Docker 守护进程是否在运行 ──
docker_daemon_running() {
    docker info &>/dev/null && return 0 || return 1
}

docker_manage() {
    if ! command -v docker &>/dev/null; then
        log_warn "Docker 未安装"
        if confirm "是否现在安装 Docker?" "y"; then
            install_docker
            if ! command -v docker &>/dev/null; then
                echo ""
                read -rp "按回车返回..."
                return 0
            fi
            echo ""
            read -rp "按回车继续..."
        else
            return 0
        fi
    fi

    # 检查守护进程状态
    if ! docker_daemon_running; then
        log_warn "Docker 守护进程未运行，部分功能不可用"
        if confirm "是否尝试启动 Docker?" "y"; then
            docker_restart
            sleep 2
            if ! docker_daemon_running; then
                log_error "Docker 启动失败，请检查 systemctl status docker"
                read -rp "按回车返回..."
                return 0
            fi
            log_info "Docker 已启动"
        fi
    fi

    while true; do
        local c_count i_count n_count v_count
        c_count=$(docker ps -a -q 2>/dev/null | wc -l)
        i_count=$(docker images -q 2>/dev/null | wc -l)
        n_count=$(docker network ls -q 2>/dev/null | wc -l)
        v_count=$(docker volume ls -q 2>/dev/null | wc -l)

        menu_header "Docker 管理"
        echo -e "  容器:${c_count}  镜像:${i_count}  网络:${n_count}  卷:${v_count}"
        echo ""
        echo -e "  ${GREEN}[1]${NC} 容器列表"
        echo -e "  ${GREEN}[2]${NC} 镜像列表"
        echo -e "  ${GREEN}[3]${NC} 容器操作"
        echo -e "  ${GREEN}[4]${NC} 镜像操作"
        echo -e "  ${GREEN}[5]${NC} 全局状态"
        echo -e "  ${GREEN}[6]${NC} 清理无用资源"
        echo -e "  ${RED}[7]${NC} 卸载 Docker"
        echo -e "  ${GREEN}[8]${NC} 更换Docker源"
        echo -e "  ${GREEN}[9]${NC} 编辑daemon.json"
        echo -e "  ${GREEN}[10]${NC} 开启IPv6访问"
        echo -e "  ${GREEN}[11]${NC} 关闭IPv6访问"
        menu_footer
        local sub
        prompt_choice sub

        case $sub in
            1)
                echo ""
                docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" 2>/dev/null
                ;;
            2)
                echo ""
                docker images 2>/dev/null
                ;;
            3)
                echo ""
                local cname op
                read -rp "输入容器名: " cname
                [[ -z "$cname" ]] && continue
                echo -e "  ${GREEN}s${NC}tart  ${RED}x${NC} stop  ${CYAN}r${NC}estart  ${YELLOW}l${NC}ogs  ${MAGENTA}e${NC}xec  ${RED}rm${NC} remove"
                read -rp "操作: " op
                case $op in
                    s) docker start "$cname" 2>/dev/null || true ;;
                    x) docker stop "$cname" 2>/dev/null || true ;;
                    r) docker restart "$cname" 2>/dev/null || true ;;
                    l) docker logs --tail 50 "$cname" 2>/dev/null || true ;;
                    e) docker exec -it "$cname" /bin/sh 2>/dev/null || docker exec -it "$cname" /bin/bash 2>/dev/null || true ;;
                    rm) docker rm -f "$cname" 2>/dev/null || true ;;
                esac
                ;;
            4)
                echo ""
                local iname op
                read -rp "输入镜像名: " iname
                [[ -z "$iname" ]] && continue
                echo -e "  ${RED}rm${NC} 删除  ${YELLOW}p${NC}ull 拉取"
                read -rp "操作: " op
                case $op in
                    rm) docker rmi "$iname" 2>/dev/null || true ;;
                    p) docker pull "$iname" 2>/dev/null || true ;;
                esac
                ;;
            5)
                echo ""
                docker version 2>/dev/null || true
                echo ""
                docker info --format "容器: {{.Containers}}  镜像: {{.Images}}  CPU: {{.NCPU}}  内存: {{.MemTotal}}" 2>/dev/null || true
                echo ""
                docker network ls 2>/dev/null || true
                echo ""
                docker volume ls 2>/dev/null || true
                ;;
            6)
                echo ""
                log_info "清理无用容器..."
                docker container prune -f 2>/dev/null || true
                log_info "清理无用镜像..."
                docker image prune -f 2>/dev/null || true
                log_info "清理无用网络..."
                docker network prune -f 2>/dev/null || true
                log_info "清理未使用卷..."
                docker volume prune -f 2>/dev/null || true
                log_info "清理完成!"
                ;;
            7)
                echo ""
                if confirm "确认卸载 Docker? (不可逆)" "n"; then
                    uninstall_docker
                    echo ""
                    read -rp "按回车继续..."
                    return 0
                fi
                ;;
            8) docker_change_mirror ;;
            9) docker_edit_daemon ;;
            10) docker_ipv6_on ;;
            11) docker_ipv6_off ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-11" ;;
        esac
        pause_enter
    done
}

# =============================================================================
# 14. SSH 管理
# =============================================================================
ssh_manage() {
    while true; do
        local pw_action
        if [[ "$(get_sshd_password_auth)" == "yes" ]]; then
            pw_action="${RED}关闭密码认证${NC}"
        else
            pw_action="${GREEN}启用密码认证${NC}"
        fi
        menu_header "SSH 管理"
        echo -e "  ${GREEN}[1]${NC} 生成新的 SSH 密钥对"
        echo -e "  ${GREEN}[2]${NC} 复制公钥到远程服务器 (ssh-copy-id)"
        echo -e "  ${GREEN}[3]${NC} 查看本地公钥"
        echo -e "  ${GREEN}[4]${NC} 查看已授权公钥 (authorized_keys)"
        echo -e "  ${GREEN}[5]${NC} ${pw_action}"
        menu_footer
        local sub
        prompt_choice sub

        case $sub in
            1) ssh_keygen ;;
            2) ssh_copy_id ;;
            3) show_ssh_pubkey ;;
            4) show_authorized_keys ;;
            5) ssh_password_auth_toggle ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-5" ;;
        esac
        pause_enter
    done
}

# ── 生成 SSH 密钥 ──
ssh_keygen() {
    log_step "生成 SSH 密钥对"

    # 确保 .ssh 目录存在
    mkdir -p ~/.ssh
    chmod 700 ~/.ssh

    # 选择密钥类型
    echo -e "\n${MAGENTA}请选择密钥类型:${NC}"
    echo -e "  ${CYAN}[1]${NC} ed25519     ${GREEN}(推荐)${NC} — 安全、快速、短密钥"
    echo -e "  ${CYAN}[2]${NC} rsa 4096           — 兼容性最好"
    echo -e "  ${CYAN}[3]${NC} ecdsa              — 中等安全，较快"
    echo -e "  ${RED}[0]${NC} 返回上级"
    echo ""
    local key_type choice
    while true; do
        read -rp "$(echo -e "${BOLD}请选择 (0-3)${NC} [${CYAN}1${NC}]: ")" choice
        choice=${choice:-1}
        case $choice in
            0) log_info "已取消"; return 0 ;;
            1) key_type="ed25519"; break ;;
            2) key_type="rsa"; break ;;
            3) key_type="ecdsa"; break ;;
            *) log_warn "请输入 0-3 之间的数字" ;;
        esac
    done

    log_info "密钥类型: ${key_type}"

    # RSA 额外询问位数
    local bits_arg=""
    if [[ "$key_type" = "rsa" ]]; then
        local bits
        read -rp "$(echo -e "${BOLD}RSA 密钥位数${NC} [${CYAN}4096${NC}]: ")" bits
        bits=${bits:-4096}
        bits_arg="-b $bits"
    fi

    # 询问密钥注释
    local comment
    read -rp "$(echo -e "${BOLD}请输入密钥注释 (如邮箱或用途说明)${NC}: ")" comment
    comment=${comment:-"user@example.com"}

    # 询问密钥路径
    local key_path
    local default_path="$HOME/.ssh/id_${key_type}"
    read -rp "$(echo -e "${BOLD}密钥保存路径${NC} [${CYAN}${default_path}${NC}]: ")" key_path
    key_path=${key_path:-"$default_path"}

    # 展开路径中的 ~
    key_path="${key_path/#\~/$HOME}"

    # 检查是否已存在
    if [[ -f "$key_path" ]]; then
        log_warn "密钥文件已存在: ${key_path}"
        if ! confirm "是否覆盖?" "n"; then
            log_info "跳过密钥生成"
            return 0
        fi
    fi

    # 询问是否设置密码
    if confirm "是否设置密钥密码 (passphrase)?" "n"; then
        ssh-keygen -t "$key_type" $bits_arg -C "$comment" -f "$key_path"
    else
        ssh-keygen -t "$key_type" $bits_arg -C "$comment" -f "$key_path" -N ""
    fi

    chmod 600 "${key_path}"
    chmod 644 "${key_path}.pub"

    log_info "密钥生成成功!"
    echo ""
    echo -e "  ${CYAN}类型:${NC} ${key_type}"
    echo -e "  ${CYAN}私钥:${NC} ${key_path}"
    echo -e "  ${CYAN}公钥:${NC} ${key_path}.pub"
    echo ""
    echo -e "${GREEN}────── 公钥内容 ──────${NC}"
    cat "${key_path}.pub"
    echo -e "${GREEN}────────────────────────${NC}"
}

# ── 复制 SSH 公钥到远程服务器 ──
ssh_copy_id() {
    log_step "复制公钥到远程服务器"

    # 查找可用的公钥
    local pub_keys=()
    local default_key=""
    local f
    for f in ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub ~/.ssh/id_ecdsa.pub ~/.ssh/id_ecdsa_sk.pub; do
        if [[ -f "$f" ]]; then
            pub_keys+=("$f")
            [[ -z "$default_key" ]] && default_key="$f"
        fi
    done

    if [[ ${#pub_keys[@]} -eq 0 ]]; then
        log_error "未找到任何 SSH 公钥，请先生成密钥"
        return 1
    fi

    # 选择要使用的公钥
    local use_key="$default_key"
    if [[ ${#pub_keys[@]} -gt 1 ]]; then
        echo -e "\n${MAGENTA}找到以下公钥:${NC}"
        local i
        for i in "${!pub_keys[@]}"; do
            printf "  %b[%s]%b %s\n" "${CYAN}" "$((i + 1))" "${NC}" "${pub_keys[$i]}"
        done
        local choice
        read -rp "请选择 (1-${#pub_keys[@]}) [1]: " choice
        choice=${choice:-1}
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#pub_keys[@]} )); then
            use_key="${pub_keys[$((choice - 1))]}"
        fi
    fi

    log_info "使用公钥: ${use_key}"

    # 询问远程服务器信息
    local remote
    read -rp "$(echo -e "${BOLD}远程服务器地址 (user@host 或 user@ip)${NC}: ")" remote

    if [[ -z "$remote" ]]; then
        log_warn "未输入远程地址，已取消"
        return 0
    fi

    # 询问 SSH 端口
    local port
    read -rp "$(echo -e "${BOLD}SSH 端口${NC} [${CYAN}22${NC}]: ")" port
    port=${port:-22}

    # 安装 ssh-copy-id 如果不存在
    if ! command -v ssh-copy-id &>/dev/null; then
        log_info "安装 ssh-copy-id..."
        install_pkg openssh-client || true
    fi

    # 尝试使用 ssh-copy-id
    if command -v ssh-copy-id &>/dev/null; then
        if [[ "$port" = "22" ]]; then
            ssh-copy-id -i "$use_key" "$remote"
        else
            ssh-copy-id -i "$use_key" -p "$port" "$remote"
        fi
    else
        # 手动方式复制 (公钥经 stdin 传输，避免拼进远端命令)
        log_info "手动复制公钥..."
        local remote_cmd='mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
        if [[ "$port" = "22" ]]; then
            ssh "$remote" "$remote_cmd" < "$use_key"
        else
            ssh -p "$port" "$remote" "$remote_cmd" < "$use_key"
        fi
    fi

    log_info "公钥复制完成! 测试连接..."
    if [[ "$port" = "22" ]]; then
        ssh -o ConnectTimeout=5 "$remote" "echo 'SSH 密钥认证成功!'"
    else
        ssh -p "$port" -o ConnectTimeout=5 "$remote" "echo 'SSH 密钥认证成功!'"
    fi
}

# ── 查看本地公钥 ──
show_ssh_pubkey() {
    log_step "本地 SSH 公钥"
    local found=false
    local f
    for f in ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub ~/.ssh/id_ecdsa.pub ~/.ssh/id_ecdsa_sk.pub; do
        if [[ -f "$f" ]]; then
            echo ""
            echo -e "  ${CYAN}${f}${NC}"
            echo -e "  ${GREEN}$(cat "$f")${NC}"
            found=true
        fi
    done
    if ! $found; then
        log_warn "未找到任何 SSH 公钥"
        if confirm "是否现在生成?" "y"; then
            ssh_keygen
        fi
    fi
}

# ── 查看 authorized_keys ──
show_authorized_keys() {
    log_step "已授权公钥 (authorized_keys)"
    local auth_file="$HOME/.ssh/authorized_keys"
    if [[ -f "$auth_file" ]]; then
        local count
        count=$(grep -c . "$auth_file" 2>/dev/null || echo "0")
        echo -e "  文件: ${CYAN}${auth_file}${NC}"
        echo -e "  密钥数: ${GREEN}${count}${NC}"
        echo ""
        local i=1
        local line
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            local key_type comment
            key_type=$(echo "$line" | awk '{print $1}')
            comment=$(echo "$line" | awk '{print $NF}')
            echo -e "  ${CYAN}[${i}]${NC} ${key_type}  ${GREEN}${comment}${NC}"
            echo ""
            i=$((i + 1))
        done < "$auth_file"
    else
        log_warn "未找到 authorized_keys 文件"
    fi
}

# ── 获取密码登录当前生效状态 (sshd -T 有效配置) ──
get_sshd_password_auth() {
    sshd -T 2>/dev/null | awk 'tolower($1)=="passwordauthentication"{print tolower($2); exit}'
}

# ── 更新单个 sshd 配置文件全局段的 PasswordAuthentication (不破坏 Match 块) ──
sshd_set_global_pw_auth() {
    local file="$1" val="$2"
    local tmp_file
    tmp_file=$(mktemp) || return 1
    register_temp "$tmp_file"
    awk -v val="$val" '
    BEGIN { in_match = 0; done = 0 }
    {
        low = tolower($0)
        if (!in_match && low ~ /^[[:space:]]*match([[:space:]]|$)/) {
            if (!done) { print "PasswordAuthentication " val; done = 1 }
            in_match = 1
        }
        if (!in_match && low ~ /^[[:space:]]*#*[[:space:]]*passwordauthentication[[:space:]]+/) {
            if (!done) { print "PasswordAuthentication " val; done = 1 }
            next
        }
        print
    }
    END {
        if (!done) print "PasswordAuthentication " val
    }
    ' "$file" > "$tmp_file" && cat "$tmp_file" > "$file"
    local rc=$?
    rm -f "$tmp_file"
    return $rc
}

# ── 设置密码登录开关 (带备份与校验失败自动回滚，避免破坏 Match 块) ──
set_sshd_password_auth() {
    local enable="$1"
    local label="关闭"
    [[ "$enable" = "yes" ]] && label="启用"

    local conf="/etc/ssh/sshd_config"
    [[ -f "$conf" ]] || { log_error "未找到 $conf"; return 1; }

    # 首次修改前保留原始备份
    if [[ ! -f "${conf}.bak" ]]; then
        cp -a "$conf" "${conf}.bak"
        log_info "已备份: ${conf} → ${conf}.bak"
    fi

    # 本次修改前创建临时快照目录，用于 sshd -t 校验失败时原子回滚
    local bak_dir
    bak_dir=$(mktemp -d) || { log_error "创建临时备份目录失败"; return 1; }
    register_temp "$bak_dir"
    local dropin_dir="/etc/ssh/sshd_config.d"
    local dropin_file="${dropin_dir}/00-vps-init.conf"
    local dropin_existed=false
    [[ -f "$dropin_file" ]] && dropin_existed=true
    local touched_files=() f

    rollback_sshd_changes() {
        local idx
        for idx in "${!touched_files[@]}"; do
            [[ -f "${bak_dir}/${idx}" ]] && cp -a "${bak_dir}/${idx}" "${touched_files[$idx]}"
        done
        if ! $dropin_existed && [[ -f "$dropin_file" ]]; then
            rm -f "$dropin_file"
        fi
        rm -rf "$bak_dir"
    }

    backup_before_edit() {
        local target="$1"
        local idx=${#touched_files[@]}
        if [[ -f "$target" ]]; then
            cp -a "$target" "${bak_dir}/${idx}"
            touched_files+=("$target")
        fi
    }

    # 判断主配置头部是否启用了 Include /etc/ssh/sshd_config.d/*.conf (在首个活跃 PasswordAuthentication/Match 之前)
    local use_dropin=false
    if [[ -d "$dropin_dir" ]] && awk '
        BEGIN { ok = 0 }
        {
            low = tolower($0)
            if (low ~ /^[[:space:]]*(#|$)/) next
            if (low ~ /^[[:space:]]*include[[:space:]]+\/etc\/ssh\/sshd_config\.d\/\*\.conf/) { ok = 1; exit }
            if (low ~ /^[[:space:]]*(passwordauthentication|match)([[:space:]]|$)/) { ok = 0; exit }
        }
        END { exit (ok ? 0 : 1) }
    ' "$conf"; then
        use_dropin=true
    fi

    if $use_dropin; then
        backup_before_edit "$dropin_file"
        printf '# SSH 密码认证配置 (由 VPS 初始化脚本生成)\nPasswordAuthentication %s\n' "$enable" > "$dropin_file"
        chmod 600 "$dropin_file" 2>/dev/null || true
    fi

    # 若未启用 drop-in 或 drop-in 被字典序更早的文件覆盖，则安全更新主配置及 sshd_config.d 全局段
    local cur_eff=""
    command -v sshd &>/dev/null && cur_eff=$(get_sshd_password_auth)
    if ! $use_dropin || { [[ -n "$cur_eff" ]] && [[ "$cur_eff" != "$enable" ]]; }; then
        backup_before_edit "$conf"
        sshd_set_global_pw_auth "$conf" "$enable"
        for f in /etc/ssh/sshd_config.d/*.conf; do
            [[ -f "$f" ]] || continue
            [[ "$f" = "$dropin_file" ]] && continue
            if grep -qiE '^[[:space:]]*#*[[:space:]]*PasswordAuthentication[[:space:]]+' "$f"; then
                backup_before_edit "$f"
                sshd_set_global_pw_auth "$f" "$enable"
            fi
        done
    fi

    # 语法校验通过才重启；失败时自动回滚所有改动，避免锁死 SSH
    if command -v sshd &>/dev/null && ! sshd -t 2>/dev/null; then
        log_error "sshd 配置校验失败，已自动回滚修改，未重启服务"
        rollback_sshd_changes
        return 1
    fi
    rm -rf "$bak_dir"

    if service_exists ssh; then
        manage_service restart ssh
    elif service_exists sshd; then
        manage_service restart sshd
    else
        log_warn "未找到 ssh 服务单元，配置将在服务重启/开机后生效"
        return 0
    fi

    log_info "SSH 密码认证已${label} (当前生效: $(get_sshd_password_auth))"
}

# ── 切换密码认证 (按当前生效状态取反) ──
ssh_password_auth_toggle() {
    if [[ "$(get_sshd_password_auth)" = "yes" ]]; then
        log_step "关闭密码认证"
        if ! grep -q . "$HOME/.ssh/authorized_keys" 2>/dev/null; then
            log_warn "当前用户 authorized_keys 为空，关闭后可能无法再 SSH 登录!"
            if ! confirm "确认仍要关闭密码认证?" "n"; then
                log_info "已取消"
                return 0
            fi
        fi
        set_sshd_password_auth "no"
    else
        log_step "启用密码认证"
        set_sshd_password_auth "yes"
    fi
}

# =============================================================================
# 15. sing-box 管理
# =============================================================================

# ── sing-box 路径常量 ──
SINGBOX_DIR="/etc/sing-box"
SINGBOX_CONF="$SINGBOX_DIR/config.json"
SINGBOX_LOG="/var/log/sing-box"

# 确保日志目录存在并授权 (sing-box 用户可写)
ensure_singbox_log() {
    mkdir -p "$SINGBOX_LOG"
    if id sing-box &>/dev/null; then
        chown -R sing-box:sing-box "$SINGBOX_LOG"
    else
        chmod 777 "$SINGBOX_LOG"
    fi
}

# ── 安装 sing-box ──
install_singbox() {
    clear 2>/dev/null || true
    log_step "安装 sing-box"

    if command -v sing-box &>/dev/null; then
        log_info "sing-box 已安装: $(sing-box version 2>/dev/null | head -1)"
        if ! confirm "sing-box 已存在，是否重新安装?" "n"; then
            return 0
        fi
        # 先卸载旧的
        uninstall_singbox_silent
    fi

    echo -e "\n${MAGENTA}请选择安装方式:${NC}"
    echo -e "  ${CYAN}[1]${NC} 包管理器 / 官方脚本自动安装"
    echo -e "  ${RED}[0]${NC} 返回"
    local choice
    while true; do
        read -rp "$(echo -e "${BOLD}请选择${NC} [${CYAN}1${NC}]: ")" choice
        choice=${choice:-1}
        case $choice in
            1) break ;;
            0) return 0 ;;
            *) log_warn "请输入 0-1" ;;
        esac
    done

    # 安装前先写入默认配置 (已有自定义配置则保留)
    mkdir -p "$SINGBOX_DIR"
    if [[ ! -f "$SINGBOX_CONF" ]]; then
        cat > "$SINGBOX_CONF" <<SBOXCFG
{
    "log": {
        "disabled": false,
        "level": "error",
        "output": "$SINGBOX_LOG/sing-box.log",
        "timestamp": true
    },
    "dns": {
        "servers": [
            {
                "type": "local",
                "tag": "local"
            },
            {
                "type": "udp",
                "tag": "cloudflare",
                "server": "1.1.1.1"
            },
            {
                "type": "udp",
                "tag": "cloudflare-v6",
                "server": "2606:4700:4700::1111"
            }
        ],
        "strategy": "prefer_ipv4",
        "disable_cache": false
    },
    "inbounds": [
        // {
        //     "type": "anytls",
        //     "tag": "anytls-in",
        //     "listen": "::",
        //     "listen_port": 10806,
        //     "tcp_fast_open": true,
        //     "users": [
        //         {
        //             "name": "admin",
        //             "password": "J2PLd9sA4L9cEMZQwr5hU2PQh/LTwYv7zY8I2zHUvRs="
        //         }
        //     ],
        //     "padding_scheme": [
        //         "stop=12",
        //         "0=30-150",
        //         "1=150-550,c,200-800",
        //         "2=250-550,c,400-1150,c,350-1100,c,400-1200,c,300-950",
        //         "3=20-180,350-1100",
        //         "4=200-700,c,350-1150",
        //         "5=300-1250",
        //         "6=180-900,c,400-1100",
        //         "7=350-1200",
        //         "8=250-1050",
        //         "9=400-1250",
        //         "10=200-950",
        //         "11=300-1150"
        //     ],        
        //     "tls": {
        //         "enabled": true,
        //         "certificate_path": "/root/cert/fullchain.pem",
        //         "key_path": "/root/cert/privkey.pem"
        //     }
        // },
        {
            "type": "trojan",
            "tag": "trojan-in",
            "listen": "::",
            "listen_port": 10804,
            "tcp_fast_open": true,
            "users": [
                {
                    "name": "admin",
                    "password": "J2PLd9sA4L9cEMZQwr5hU2PQh/LTwYv7zY8I2zHUvRs="
                }
            ],
            "tls": {
                "enabled": true,
                "certificate_path": "/root/cert/fullchain.pem",
                "key_path": "/root/cert/privkey.pem"
            },
            "transport": {
                "type": "ws",
                "path": "/"
            },
            "multiplex": {
                "enabled": true,
                "padding": false,
                "brutal": {}
            }
        },
        {
            "type": "anytls",
            "tag": "anytls-in",
            "listen": "::",
            "listen_port": 10806,
            "tcp_fast_open": true,
            "users": [
                {
                    "name": "admin",
                    "password": "J2PLd9sA4L9cEMZQwr5hU2PQh/LTwYv7zY8I2zHUvRs="
                }
            ],
            "padding_scheme": [
                "stop=12",
                "0=30-150",
                "1=150-550,c,200-800",
                "2=250-550,c,400-1150,c,350-1100,c,400-1200,c,300-950",
                "3=20-180,350-1100",
                "4=200-700,c,350-1150",
                "5=300-1250",
                "6=180-900,c,400-1100",
                "7=350-1200",
                "8=250-1050",
                "9=400-1250",
                "10=200-950",
                "11=300-1150"
            ],
            "tls": {
                "enabled": true,
                "server_name": "aod.itunes.apple.com",
                "reality": {
                    "enabled": true,
                    "handshake": {
                        "server": "aod.itunes.apple.com",
                        "server_port": 443
                    },
                    "private_key": "8KcUpeC84s-h27w3zOXiVlT5VwEwmTsWwIR4hZbV3E4",
                    "short_id": [
                        "b0b314fed3dac02a"
                    ]
                }
            }
        }
    ],
    "outbounds": [
        {
            "type": "direct",
            "tag": "direct-out"
        }
    ],
    "route": {
        "rules": [
            {
                "action": "sniff"
            },
            {
                "protocol": "dns",
                "action": "hijack-dns"
            },
            {
                "action": "resolve",
                "server": "cloudflare"
            },
            {
                "inbound": [
                    "anytls-in",
                    "trojan-in"
                ],
                "action": "route",
                "outbound": "direct-out"
            }
        ],
        "final": "direct-out",
        "default_domain_resolver": "cloudflare",
        "auto_detect_interface": true
    }
}
SBOXCFG
        log_info "已创建默认配置文件 → $SINGBOX_CONF"
    fi

    if command -v apk &>/dev/null; then
        log_info "Alpine: apk add sing-box ..."
        if ! apk add --no-cache sing-box; then
            log_warn "稳定版仓库未找到 sing-box，尝试 edge/community ..."
            if ! apk add --no-cache --repository=http://dl-cdn.alpinelinux.org/alpine/edge/community sing-box; then
                log_error "Alpine 安装 sing-box 失败，请尝试其他安装方式或手动安装"
                return 1
            fi
        fi
        if [[ ! -f /etc/init.d/sing-box ]]; then
            cat > /etc/init.d/sing-box <<SBOXINIT
#!/sbin/openrc-run

name="sing-box"
description="sing-box proxy server"
command="/usr/bin/sing-box"
command_args="run -c $SINGBOX_CONF"
command_background=true
pidfile="/run/\${RC_SVCNAME}.pid"

depend() {
    need net
    after firewall
}
SBOXINIT
            chmod +x /etc/init.d/sing-box
        fi
    elif command -v apt &>/dev/null; then
        install_pkg curl
        bash <(curl -fsSL https://sing-box.app/deb-install.sh)
    elif command -v dnf &>/dev/null || command -v yum &>/dev/null; then
        install_pkg curl
        bash <(curl -fsSL https://sing-box.app/rpm-install.sh)
    else
        install_pkg curl
        bash <(curl -fsSL https://sing-box.app/install.sh)
    fi

    # 日志目录授权给 sing-box 用户，否则 777 兜底
    ensure_singbox_log

    log_info "sing-box 安装完成!"
    sing-box version 2>/dev/null | head -1 || true
    echo ""
    singbox_check_config
}

# ── 静默卸载 (给重装用) ──
uninstall_singbox_silent() {
    manage_service stop sing-box
    manage_service disable sing-box
    if command -v apk &>/dev/null; then
        apk del sing-box 2>/dev/null || true
        rm -f /etc/init.d/sing-box
    elif command -v apt &>/dev/null; then
        apt remove -y sing-box 2>/dev/null || true
    elif command -v dnf &>/dev/null; then
        dnf remove -y sing-box 2>/dev/null || true
    elif command -v yum &>/dev/null; then
        yum remove -y sing-box 2>/dev/null || true
    else
        rm -f /usr/bin/sing-box /usr/local/bin/sing-box
    fi
    # rm -rf "$SINGBOX_DIR" "$SINGBOX_LOG" 2>/dev/null
    rm -rf "$SINGBOX_LOG" 2>/dev/null
}

# ── 卸载 sing-box ──
uninstall_singbox() {
    log_step "卸载 sing-box"
    uninstall_singbox_silent
    log_info "sing-box 已卸载"
}

# ── 验证配置文件 ──
singbox_check_config() {
    local cfg="$SINGBOX_CONF"
    echo ""
    if [[ ! -f "$cfg" ]]; then
        log_error "配置文件不存在: $cfg"
        return 1
    fi
    log_info "正在验证配置文件: $cfg"
    if sing-box check -c "$cfg"; then
        log_info "配置文件验证通过 ✓"
        return 0
    else
        log_error "配置文件验证失败，请检查上面的错误信息"
        return 1
    fi
}

# ── sing-box 管理菜单 ──
singbox_manage() {
    if ! command -v sing-box &>/dev/null; then
        log_warn "sing-box 未安装"
        if confirm "是否现在安装 sing-box?" "y"; then
            install_singbox
            if ! command -v sing-box &>/dev/null; then
                pause_enter "按回车返回..."
                return 0
            fi
            pause_enter
        else
            return 0
        fi
    fi

    while true; do
        local sb_status
        sb_status=$(manage_service status sing-box && echo -e "${GREEN}运行中${NC}" || echo -e "${RED}未运行${NC}")

        menu_header "sing-box 管理"
        echo -e "  状态: ${sb_status}"
        echo -e "  版本: $(sing-box version 2>/dev/null | head -1)"
        echo -e "  配置: $SINGBOX_CONF"
        echo -e "  日志: $SINGBOX_LOG/sing-box.log"
        echo ""
        print_service_base_menu
        echo -e "  ${CYAN}[6]${NC} 编辑配置文件"
        echo -e "  ${YELLOW}[7]${NC} 验证配置文件"
        echo -e "  ${CYAN}[8]${NC} 查看日志"
        echo -e "  ${RED}[9]${NC} 卸载 sing-box"
        menu_footer
        local sub
        prompt_choice sub

        if handle_service_base_action "sing-box" "$sub" "ensure_singbox_log"; then
            :
        else
            case $sub in
                6)
                    if edit_config_file "$SINGBOX_CONF" "{}"; then
                        log_info "配置文件已保存"
                    fi
                    ;;
                7) singbox_check_config ;;
                8)
                    echo ""
                    if [[ -f "$SINGBOX_LOG/sing-box.log" ]]; then
                        tail -50 "$SINGBOX_LOG/sing-box.log"
                    else
                        log_warn "日志文件不存在"
                    fi
                    ;;
                9)
                    if confirm "确认卸载 sing-box?" "n"; then
                        uninstall_singbox
                        pause_enter
                        return 0
                    fi
                    ;;
                0) break ;;
                *) log_warn "无效选项，请输入 0-9" ;;
            esac
        fi
        pause_enter
    done
}

# =============================================================================
# 16. komari-agent 管理
# =============================================================================

KOMARI_DIR="/opt/komari"
KOMARI_AUTO_DISCOVERY_CONF="${KOMARI_DIR}/auto-discovery.json"

# ── 写入 /opt/komari/auto-discovery.json ──
write_komari_auto_discovery() {
    local uuid="$1"
    local token="$2"
    mkdir -p "$KOMARI_DIR"
    cat > "$KOMARI_AUTO_DISCOVERY_CONF" <<EOF
{
  "uuid": "${uuid}",
  "token": "${token}"
}
EOF
    log_info "已写入已有 agent 凭证 → ${KOMARI_AUTO_DISCOVERY_CONF}"
}

# ── 交互式读取并校验已有 agent 的 uuid 和 token ──
prompt_komari_existing_agent() {
    local __uuid_var="$1"
    local __token_var="$2"
    local input_uuid input_token

    read -rp "$(echo -e "${BOLD}uuid (已有 agent UUID)${NC}: ")" input_uuid
    read -rp "$(echo -e "${BOLD}token (已有 agent Token)${NC}: ")" input_token

    # 去除首尾空白
    input_uuid="${input_uuid#"${input_uuid%%[![:space:]]*}"}"
    input_uuid="${input_uuid%"${input_uuid##*[![:space:]]}"}"
    input_token="${input_token#"${input_token%%[![:space:]]*}"}"
    input_token="${input_token%"${input_token##*[![:space:]]}"}"

    if [[ -z "$input_uuid" ]] || [[ -z "$input_token" ]]; then
        log_error "uuid 和 token 不能为空"
        return 1
    fi

    if [[ "$input_uuid" == *[\"\\]* || "$input_token" == *[\"\\]* ]]; then
        log_error "uuid 或 token 包含非法字符"
        return 1
    fi

    printf -v "$__uuid_var" '%s' "$input_uuid"
    printf -v "$__token_var" '%s' "$input_token"
}

# ── 安装 komari-agent ──
install_komari() {
    clear 2>/dev/null || true
    log_step "安装 komari-agent"

    if command -v komari-agent &>/dev/null || [[ -f /opt/komari/agent ]] || [[ -f /etc/systemd/system/komari-agent.service ]] || [[ -f /etc/init.d/komari-agent ]]; then
        log_info "komari-agent 已安装"
        if ! confirm "是否重新安装?" "n"; then
            return 0
        fi
        uninstall_komari_silent
    fi

    echo -e "\n${MAGENTA}请选择 komari-agent 版本:${NC}"
    echo -e "  ${CYAN}[1]${NC} komari-agent (Go 版)"
    echo -e "  ${CYAN}[2]${NC} komari-zig-agent (Zig 版)"
    echo -e "  ${RED}[0]${NC} 返回"
    local ver_choice
    read -rp "$(echo -e "${BOLD}请选择${NC} [${CYAN}1${NC}]: ")" ver_choice
    ver_choice=${ver_choice:-1}

    local install_url
    case $ver_choice in
        1) install_url="https://raw.githubusercontent.com/komari-monitor/komari-agent/refs/heads/main/install.sh" ;;
        2) install_url="https://raw.githubusercontent.com/luodaoyi/komari-zig-agent/main/install.sh" ;;
        0) log_info "已取消"; return 1 ;;
        *) log_warn "无效选项，已取消"; return 1 ;;
    esac

    echo ""
    log_info "安装脚本: ${install_url}"
    echo ""
    echo -e "${MAGENTA}请配置以下参数:${NC}"

    local endpoint auto_discovery
    read -rp "$(echo -e "${BOLD}--endpoint (上报地址)${NC}: ")" endpoint
    read -rp "$(echo -e "${BOLD}--auto-discovery (发现密钥)${NC}: ")" auto_discovery

    if [[ -z "$endpoint" ]] || [[ -z "$auto_discovery" ]]; then
        log_error "endpoint 和 auto-discovery 不能为空"
        return 1
    fi

    # ── 自定义 IPv4 / IPv6（可选） ──
    local custom_ipv4 custom_ipv6
    read -rp "$(echo -e "${BOLD}--custom-ipv4 (可选，回车跳过)${NC}: ")" custom_ipv4
    read -rp "$(echo -e "${BOLD}--custom-ipv6 (可选，回车跳过)${NC}: ")" custom_ipv6

    # ── 添加已有 agent（可选，写入 auto-discovery.json） ──
    if confirm "是否添加已有 agent (指定 uuid 和 token)?" "n"; then
        local agent_uuid="" agent_token=""
        if ! prompt_komari_existing_agent agent_uuid agent_token; then
            return 1
        fi
        write_komari_auto_discovery "$agent_uuid" "$agent_token"
    fi

    install_pkg curl

    log_info "正在安装 komari-agent ..."
    local extra_args=()
    [[ -n "$custom_ipv4" ]] && extra_args+=(--custom-ipv4 "$custom_ipv4")
    [[ -n "$custom_ipv6" ]] && extra_args+=(--custom-ipv6 "$custom_ipv6")

    bash <(curl -sL "$install_url") \
        --endpoint "$endpoint" \
        --auto-discovery "$auto_discovery" \
        --disable-web-ssh \
        --interval 5.0 \
        --info-report-interval 15 \
        --max-retries 5 \
        --reconnect-interval 10 \
        --month-rotate 1 \
        "${extra_args[@]}"

    log_info "komari-agent 安装完成!"
}

# ── 静默卸载 ──
uninstall_komari_silent() {
    manage_service stop komari-agent
    manage_service disable komari-agent
    rm -f /etc/systemd/system/komari-agent.service
    rm -f /etc/init.d/komari-agent
    command -v systemctl &>/dev/null && systemctl daemon-reload 2>/dev/null || true
    rm -rf /opt/komari/agent
    rm -rf /var/log/komari
}

# ── 卸载 komari-agent ──
uninstall_komari() {
    log_step "卸载 komari-agent"
    uninstall_komari_silent
    log_info "komari-agent 已卸载"
}

# ── komari-agent 管理菜单 ──
komari_manage() {
    local installed=false
    command -v komari-agent &>/dev/null && installed=true
    [[ -f /opt/komari/agent ]] && installed=true
    [[ -f /etc/systemd/system/komari-agent.service ]] && installed=true
    [[ -f /etc/init.d/komari-agent ]] && installed=true

    if ! $installed; then
        log_warn "komari-agent 未安装"
        if confirm "是否现在安装 komari-agent?" "y"; then
            if ! install_komari; then
                log_info "安装未完成，返回主菜单"
                read -rp "按回车继续..."
                return 0
            fi
            echo ""
            read -rp "按回车继续..."
        else
            return 0
        fi
    fi

    while true; do
        local km_status
        km_status=$(manage_service status komari-agent && echo -e "${GREEN}运行中${NC}" || echo -e "${RED}未运行${NC}")

        menu_header "komari-agent 管理"
        echo -e "  状态: ${km_status}"
        echo -e "  目录: /opt/komari/agent"
        echo ""
        print_service_base_menu
        echo -e "  ${CYAN}[6]${NC} 查看日志"
        echo -e "  ${RED}[7]${NC} 卸载 komari-agent"
        menu_footer
        local sub
        prompt_choice sub

        if handle_service_base_action "komari-agent" "$sub"; then
            :
        else
            case $sub in
                6)
                    echo ""
                    if command -v journalctl &>/dev/null && journalctl -u komari-agent --no-pager -n 50 2>/dev/null; then
                        true
                    elif ls /var/log/komari/*.log &>/dev/null 2>&1; then
                        tail -50 /var/log/komari/*.log 2>/dev/null
                    elif ls /opt/komari/agent/*.log &>/dev/null 2>&1; then
                        tail -50 /opt/komari/agent/*.log 2>/dev/null
                    else
                        log_warn "日志文件不存在，请手动查看"
                    fi
                    ;;
                7)
                    if confirm "确认卸载 komari-agent?" "n"; then
                        uninstall_komari
                        pause_enter
                        return 0
                    fi
                    ;;
                0) break ;;
                *) log_warn "无效选项，请输入 0-7" ;;
            esac
        fi
        pause_enter
    done
}

# =============================================================================
# 17. mihomo 管理
# =============================================================================

# ── mihomo 路径常量 ──
MIHOMO_DIR="/etc/mihomo"
MIHOMO_CONF="$MIHOMO_DIR/config.yaml"
MIHOMO_LOG="/var/log/mihomo.log"

# ── 安装 mihomo ──
install_mihomo() {
    clear 2>/dev/null || true
    log_step "安装 mihomo"

    if command -v mihomo &>/dev/null; then
        log_info "mihomo 已安装: $(mihomo -v 2>/dev/null | head -1)"
        if ! confirm "mihomo 已存在，是否重新安装?" "n"; then
            return 0
        fi
        uninstall_mihomo_silent
    fi

    install_pkg curl gzip
    if ! command -v curl &>/dev/null || ! command -v gzip &>/dev/null; then
        log_error "curl 或 gzip 不可用，请先手动安装"
        return 1
    fi

    # 安装前先写入默认配置 (已有自定义配置则保留)
    mkdir -p "$MIHOMO_DIR"
    if [[ ! -f "$MIHOMO_CONF" ]]; then
        cat > "$MIHOMO_CONF" <<MIHOMOCFG
# 日志等级 silent/error/warning/info/debug
log-level: error
ipv6: true

listeners:
  - name: trojan-in
    type: trojan
    port: 10804
    listen: 0.0.0.0
    users:
      - username: admin
        password: J2PLd9sA4L9cEMZQwr5hU2PQh/LTwYv7zY8I2zHUvRs=
    # 如果不为空则开启 websocket 传输层
    # ws-path: "/"
    # certificate: /etc/mihomo/fullchain.pem
    # private-key: /etc/mihomo/privkey.pem
    # 如果填写reality-config则开启reality（注意不可与certificate和private-key同时填写）
    reality-config:
      dest: aod.itunes.apple.com:443
      private-key: 8KcUpeC84s-h27w3zOXiVlT5VwEwmTsWwIR4hZbV3E4
      short-id:
        - b0b314fed3dac02a
      server-names:
        - aod.itunes.apple.com
    allow-insecure: false
MIHOMOCFG
        log_info "已创建默认配置文件 → $MIHOMO_CONF"
    fi

    # ── 检测架构 ──
    local ARCH_RAW ARCH
    ARCH_RAW=$(uname -m)
    case "${ARCH_RAW}" in
        x86_64)        ARCH='amd64' ;;
        x86|i686|i386) ARCH='386' ;;
        aarch64|arm64) ARCH='arm64' ;;
        armv7l)        ARCH='armv7' ;;
        s390x)         ARCH='s390x' ;;
        *) log_error "Unsupported architecture: ${ARCH_RAW}"; return 1 ;;
    esac
    log_info "当前设备架构: ${ARCH_RAW}"

    # ── 选择版本通道 ──
    echo -e "\n${MAGENTA}请选择 mihomo 版本通道:${NC}"
    echo -e "  ${CYAN}[1]${NC} 稳定版 (Latest Release，推荐)"
    echo -e "  ${CYAN}[2]${NC} Alpha 测试版 (Prerelease-Alpha)"
    echo -e "  ${RED}[0]${NC} 返回"
    local mh_channel
    while true; do
        read -rp "$(echo -e "${BOLD}请选择 (0-2)${NC} [${CYAN}1${NC}]: ")" mh_channel
        mh_channel=${mh_channel:-1}
        [[ "$mh_channel" =~ ^[0-2]$ ]] && break
        log_warn "请输入 0-2"
    done
    [[ "$mh_channel" == "0" ]] && return 0

    # ── 获取最新版本与下载地址 ──
    local VERSION DOWNLOAD_URL
    if [[ "$mh_channel" = "1" ]]; then
        local latest_url
        latest_url=$(curl -fsSI --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}' \
            "https://github.com/MetaCubeX/mihomo/releases/latest" 2>/dev/null || true)
        VERSION="${latest_url##*/}"
        if [[ -z "$VERSION" ]] || [[ "$VERSION" = "latest" ]]; then
            VERSION=$(curl -fsSL --connect-timeout 10 --max-time 30 \
                "https://api.github.com/repos/MetaCubeX/mihomo/releases/latest" 2>/dev/null | \
                awk -F'"' '/"tag_name"/{print $4; exit}')
        fi
        DOWNLOAD_URL="https://github.com/MetaCubeX/mihomo/releases/download/${VERSION}/mihomo-linux-${ARCH}-${VERSION}.gz"
    else
        VERSION=$(curl -fsSL --connect-timeout 10 --max-time 30 \
            "https://github.com/MetaCubeX/mihomo/releases/download/Prerelease-Alpha/version.txt" 2>/dev/null | tr -d '\r\n')
        DOWNLOAD_URL="https://github.com/MetaCubeX/mihomo/releases/download/Prerelease-Alpha/mihomo-linux-${ARCH}-${VERSION}.gz"
    fi

    if [[ -z "$VERSION" ]]; then
        log_error "获取 mihomo 版本失败，请检查网络连接"
        return 1
    fi
    log_info "获取到的版本: ${VERSION}"

    # ── 下载并安装 (使用独立临时目录，失败自动清理) ──
    local tmp_dir
    tmp_dir=$(mktemp -d) || { log_error "创建临时目录失败"; return 1; }
    register_temp "$tmp_dir"
    log_info "正在下载 mihomo ..."
    if ! curl -fL --connect-timeout 15 --max-time 300 -o "${tmp_dir}/mihomo.gz" "$DOWNLOAD_URL"; then
        rm -rf "$tmp_dir"
        log_error "下载失败: ${DOWNLOAD_URL}"
        return 1
    fi
    if ! gzip -d -f "${tmp_dir}/mihomo.gz"; then
        rm -rf "$tmp_dir"
        log_error "解压失败"
        return 1
    fi
    chmod +x "${tmp_dir}/mihomo" && mv "${tmp_dir}/mihomo" /usr/local/bin/mihomo
    rm -rf "$tmp_dir"
    log_info "mihomo 下载安装完成"

    # ── 创建服务单元 ──
    if command -v systemctl &>/dev/null; then
        cat > /etc/systemd/system/mihomo.service <<MIHOMOEOF
[Unit]
Description=mihomo Daemon, Another Clash Kernel.
After=network.target NetworkManager.service systemd-networkd.service iwd.service

[Service]
Type=simple
LimitNPROC=500
LimitNOFILE=1000000
CapabilityBoundingSet=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE CAP_SYS_TIME CAP_SYS_PTRACE CAP_DAC_READ_SEARCH CAP_DAC_OVERRIDE
AmbientCapabilities=CAP_NET_ADMIN CAP_NET_RAW CAP_NET_BIND_SERVICE CAP_SYS_TIME CAP_SYS_PTRACE CAP_DAC_READ_SEARCH CAP_DAC_OVERRIDE
Restart=always
ExecStartPre=/usr/bin/sleep 1s
ExecStart=/usr/local/bin/mihomo -d $MIHOMO_DIR
ExecReload=/bin/kill -HUP \$MAINPID

[Install]
WantedBy=multi-user.target
MIHOMOEOF
        systemctl daemon-reload 2>/dev/null || true
    elif command -v rc-service &>/dev/null; then
        cat > /etc/init.d/mihomo <<MIHOMOINIT
#!/sbin/openrc-run

name="mihomo"
description="mihomo proxy server"
command="/usr/local/bin/mihomo"
command_args="-d $MIHOMO_DIR"
command_background=true
output_log="$MIHOMO_LOG"
error_log="$MIHOMO_LOG"
pidfile="/run/\${RC_SVCNAME}.pid"

depend() {
    need net
    after firewall
}
MIHOMOINIT
        chmod +x /etc/init.d/mihomo
    fi

    log_info "mihomo 安装完成!"
    mihomo -v 2>/dev/null | head -1 || true
}

# ── 静默卸载 ──
uninstall_mihomo_silent() {
    manage_service stop mihomo
    manage_service disable mihomo
    rm -f /usr/local/bin/mihomo
    rm -f /etc/systemd/system/mihomo.service
    rm -f /etc/init.d/mihomo
    rm -f "$MIHOMO_LOG"
    command -v systemctl &>/dev/null && systemctl daemon-reload 2>/dev/null || true
}

# ── 卸载 mihomo ──
uninstall_mihomo() {
    log_step "卸载 mihomo"
    uninstall_mihomo_silent
    log_info "mihomo 已卸载"
}

# ── mihomo 管理菜单 ──
mihomo_manage() {
    if ! command -v mihomo &>/dev/null; then
        log_warn "mihomo 未安装"
        if confirm "是否现在安装 mihomo?" "y"; then
            install_mihomo
            if ! command -v mihomo &>/dev/null; then
                pause_enter "按回车返回..."
                return 0
            fi
            pause_enter
        else
            return 0
        fi
    fi

    while true; do
        local mh_status
        mh_status=$(manage_service status mihomo && echo -e "${GREEN}运行中${NC}" || echo -e "${RED}未运行${NC}")

        menu_header "mihomo 管理"
        echo -e "  状态: ${mh_status}"
        echo -e "  版本: $(mihomo -v 2>/dev/null | head -1)"
        echo -e "  配置: $MIHOMO_CONF"
        echo ""
        print_service_base_menu
        echo -e "  ${CYAN}[6]${NC} 编辑配置文件"
        echo -e "  ${CYAN}[7]${NC} 查看日志"
        echo -e "  ${RED}[8]${NC} 卸载 mihomo"
        menu_footer
        local sub
        prompt_choice sub

        if handle_service_base_action "mihomo" "$sub"; then
            :
        else
            case $sub in
                6)
                    if edit_config_file "$MIHOMO_CONF" "# mihomo config"; then
                        log_info "配置文件已保存"
                    fi
                    ;;
                7)
                    echo ""
                    if command -v journalctl &>/dev/null && journalctl -u mihomo --no-pager -n 50 2>/dev/null; then
                        true
                    elif [[ -f "$MIHOMO_LOG" ]]; then
                        tail -50 "$MIHOMO_LOG" 2>/dev/null
                    else
                        log_warn "日志文件不存在，请手动查看"
                    fi
                    ;;
                8)
                    if confirm "确认卸载 mihomo?" "n"; then
                        uninstall_mihomo
                        pause_enter
                        return 0
                    fi
                    ;;
                0) break ;;
                *) log_warn "无效选项，请输入 0-8" ;;
            esac
        fi
        pause_enter
    done
}

# =============================================================================
# 18. 软件源更换 (CentOS / Debian / Ubuntu / Alpine)
# 兼容传统 sources.list 和 deb822 (.sources) 格式
# =============================================================================

# 镜像源列表（域名 + 中文标签）
MIRROR_HOSTS=(
    "mirrors.aliyun.com"
    "mirrors.tuna.tsinghua.edu.cn"
    "mirrors.ustc.edu.cn"
    "mirrors.tencent.com"
    "mirrors.huaweicloud.com"
    "mirrors.163.com"
    "mirrors.volces.com"
    "mirror.sjtu.edu.cn"
    "mirrors.nju.edu.cn"
)

MIRROR_LABELS=(
    "阿里云"
    "清华"
    "中科大"
    "腾讯云"
    "华为云"
    "网易"
    "火山引擎"
    "上海交大"
    "南京大学"
)

backup_sources() {
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_dir="/etc/repo-backup-${timestamp}"
    mkdir -p "$backup_dir"
    case "$1" in
        centos)
            if ls /etc/yum.repos.d/*.repo &>/dev/null 2>&1; then
                cp -a /etc/yum.repos.d/*.repo "$backup_dir/" 2>/dev/null || true
            fi ;;
        debian|ubuntu)
            [[ -f /etc/apt/sources.list ]] && cp -a /etc/apt/sources.list "$backup_dir/"
            if ls /etc/apt/sources.list.d/*.sources &>/dev/null 2>&1; then
                cp -a /etc/apt/sources.list.d/*.sources "$backup_dir/" 2>/dev/null || true
            fi
            if ls /etc/apt/sources.list.d/*.list &>/dev/null 2>&1; then
                cp -a /etc/apt/sources.list.d/*.list "$backup_dir/" 2>/dev/null || true
            fi
            if [[ -d /etc/apt/mirrors ]]; then
                cp -a /etc/apt/mirrors "$backup_dir/mirrors" 2>/dev/null || true
            fi ;;
        alpine)
            [[ -f /etc/apk/repositories ]] && cp -a /etc/apk/repositories "$backup_dir/" ;;
    esac
    log_info "原始源文件已备份到 $backup_dir"
}

is_deb822() {
    local os=$1
    # 检查当前 OS 对应的 .sources 文件是否有实质内容（排除 docker.sources 等第三方仓库）
    local src_file="/etc/apt/sources.list.d/${os}.sources"
    [[ -f "$src_file" ]] && grep -qE '^Types:' "$src_file" 2>/dev/null && return 0
    return 1
}

change_centos_mirror_func() {
    local mirror=$1
    log_info "正在更换 CentOS 软件源为: $mirror"
    backup_sources "centos"

    # Stream 与 classic 分流; classic 6/7/8 已 EOL, vault 目录只认完整版本号
    local is_stream=false vault_ver=""
    if grep -qi "CentOS Stream" /etc/os-release 2>/dev/null; then
        is_stream=true
    else
        case "$(. /etc/os-release 2>/dev/null && echo "${VERSION_ID%%.*}")" in
            6) vault_ver="6.10" ;;
            7) vault_ver="7.9.2009" ;;
            8) vault_ver="8.5.2111" ;;
        esac
    fi

    local repo_file
    for repo_file in /etc/yum.repos.d/CentOS-*.repo /etc/yum.repos.d/centos*.repo; do
        [[ -f "$repo_file" ]] || continue
        sed -i "s|^mirrorlist=|#mirrorlist=|g" "$repo_file"
        sed -i "s|^metalink=|#metalink=|g" "$repo_file"
        # 启用被注释的 baseurl (官方 repo 默认只留 mirrorlist)
        sed -i "s|^[[:space:]]*#*[[:space:]]*baseurl=|baseurl=|g" "$repo_file"
        if [[ "$is_stream" = "true" ]]; then
            # 兼容首次替换 (官方域名) 与二次换源 (任意已替换镜像域名)
            sed -i -E "s@https?://[^/[:space:]]+/centos-stream@https://${mirror}/centos-stream@g" "$repo_file"
            sed -i -E "s@https?://mirror\.stream\.centos\.org@https://${mirror}/centos-stream@g" "$repo_file"
        else
            sed -i -E "s@https?://[^/[:space:]]+/centos-vault@https://${mirror}/centos-vault@g" "$repo_file"
            sed -i -E "s@https?://(vault|mirror)\.centos\.org@https://${mirror}/centos-vault@g" "$repo_file"
            sed -i "s|/\$contentdir/|/|g" "$repo_file"
            [[ -n "$vault_ver" ]] && sed -i "s|\$releasever|${vault_ver}|g" "$repo_file"
        fi
    done
    if command -v dnf &>/dev/null; then
        if dnf clean all && dnf makecache; then
            log_info "CentOS 软件源更换完成"
        else
            log_error "软件源缓存刷新失败，请检查上方错误 (源地址可能 404，可从备份目录恢复)"
            return 1
        fi
    else
        if yum clean all && yum makecache; then
            log_info "CentOS 软件源更换完成"
        else
            log_error "软件源缓存刷新失败，请检查上方错误 (源地址可能 404，可从备份目录恢复)"
            return 1
        fi
    fi
}

# ── 替换 Debian 源文件中的镜像域名 (支持多次换源) ──
replace_debian_mirror_in_file() {
    local file=$1 mirror=$2
    [[ -f "$file" ]] || return 0
    sed -i -E "s@https?://[^/[:space:]]+/(debian(-security)?)([[:space:]/]|$)@https://${mirror}/\1\3@g" "$file"
    sed -i -E "s@https?://(deb|security)\.debian\.org@https://${mirror}@g" "$file"
}

# ── 替换 Ubuntu 源文件中的镜像域名 (支持 xx.archive.ubuntu.com 及多次换源) ──
replace_ubuntu_mirror_in_file() {
    local file=$1 mirror=$2
    [[ -f "$file" ]] || return 0
    sed -i -E "s@https?://[^/[:space:]]+/(ubuntu(-ports)?)([[:space:]/]|$)@https://${mirror}/\1\3@g" "$file"
    sed -i -E "s@https?://([a-z0-9-]+\.)?(archive|ports|security)\.ubuntu\.com@https://${mirror}@g" "$file"
}

change_debian_traditional() {
    local mirror=$1
    log_info "正在更换 Debian 软件源（传统格式）为: $mirror"
    replace_debian_mirror_in_file /etc/apt/sources.list "$mirror"
}

change_deb822() {
    local os=$1 mirror=$2
    log_info "检测到 deb822 格式（.sources），正在更换 ${os} 软件源为: $mirror"
    local src_file="/etc/apt/sources.list.d/${os}.sources"
    # 直接内嵌 URI 的情况
    replace_debian_mirror_in_file "$src_file" "$mirror"
    # mirror+file:// 间接引用的情况（实际地址在 /etc/apt/mirrors/ 下）
    local mirror_file
    for mirror_file in /etc/apt/mirrors/debian.list /etc/apt/mirrors/debian-security.list; do
        replace_debian_mirror_in_file "$mirror_file" "$mirror"
    done
    log_info "deb822 格式源文件已更新"
}

change_debian_mirror_func() {
    local mirror=$1
    backup_sources "debian"
    if is_deb822 "debian"; then
        change_deb822 "debian" "$mirror"
    else
        change_debian_traditional "$mirror"
    fi
    APT_UPDATED=0
    if apt update; then
        APT_UPDATED=1
        log_info "Debian 软件源更换完成"
    else
        log_error "apt update 失败，请检查网络或从备份目录恢复源文件"
        return 1
    fi
}

change_ubuntu_mirror_func() {
    local mirror=$1
    backup_sources "ubuntu"
    if is_deb822 "ubuntu"; then
        log_info "检测到 deb822 格式（.sources），正在更换 Ubuntu 软件源为: $mirror"
        local src_file="/etc/apt/sources.list.d/ubuntu.sources"
        # 直接内嵌 URI 的情况
        replace_ubuntu_mirror_in_file "$src_file" "$mirror"
        # mirror+file:// 间接引用的情况
        local mirror_file
        for mirror_file in /etc/apt/mirrors/ubuntu.list /etc/apt/mirrors/debian.list; do
            replace_ubuntu_mirror_in_file "$mirror_file" "$mirror"
        done
    else
        log_info "正在更换 Ubuntu 软件源（传统格式）为: $mirror"
        replace_ubuntu_mirror_in_file /etc/apt/sources.list "$mirror"
    fi
    APT_UPDATED=0
    if apt update; then
        APT_UPDATED=1
        log_info "Ubuntu 软件源更换完成"
    else
        log_error "apt update 失败，请检查网络或从备份目录恢复源文件"
        return 1
    fi
}

change_alpine_mirror_func() {
    local mirror=$1
    log_info "正在更换 Alpine 软件源为: $mirror"
    backup_sources "alpine"
    # 兼容首次替换 (dl-cdn.alpinelinux.org) 与多次换源 (任意已替换镜像域名)
    sed -i -E "s@https?://[^/[:space:]]+/alpine/@https://${mirror}/alpine/@g" /etc/apk/repositories
    sed -i "s@dl-cdn\.alpinelinux\.org@${mirror}@g" /etc/apk/repositories
    if apk update; then
        log_info "Alpine 软件源更换完成"
    else
        log_error "apk update 失败，请检查网络或从备份目录恢复 /etc/apk/repositories"
        return 1
    fi
}

detect_os_mirror() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        case "$ID" in
            centos)     echo "centos" ;;
            debian)                                echo "debian" ;;
            ubuntu)                                echo "ubuntu" ;;
            alpine)                                echo "alpine" ;;
            *)                                     echo "" ;;
        esac
    elif [[ -f /etc/alpine-release ]]; then
        echo "alpine"
    elif [[ -f /etc/redhat-release ]]; then
        echo "centos"
    else
        echo ""
    fi
}

change_os_mirror() {
    local os_type
    os_type=$(detect_os_mirror)
    if [[ -z "$os_type" ]]; then
        log_error "不支持的操作系统，无法更换软件源"
        return 1
    fi

    while true; do
        menu_header "软件源更换"

        local i
        for i in "${!MIRROR_HOSTS[@]}"; do
            echo -e "  ${GREEN}[$((i + 1))]${NC} ${MIRROR_LABELS[$i]}"
        done
        menu_footer

        local choice
        prompt_choice choice
        case $choice in
            0) break ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#MIRROR_HOSTS[@]} )); then
                    local mirror="${MIRROR_HOSTS[$((choice - 1))]}"
                    case "$os_type" in
                        centos) change_centos_mirror_func "$mirror" ;;
                        debian) change_debian_mirror_func "$mirror" ;;
                        ubuntu) change_ubuntu_mirror_func "$mirror" ;;
                        alpine) change_alpine_mirror_func "$mirror" ;;
                    esac
                else
                    log_warn "无效选项，请输入 0-${#MIRROR_HOSTS[@]}"
                fi
                ;;
        esac
        pause_enter
    done
}

# =============================================================================
# 19. 重装系统 (集成 bin456789/reinstall)
# =============================================================================
REINSTALL_DIR="/tmp/reinstall-bin456789"

reinstall_download() {
    detect_country
    local primary fallback base
    if [[ "$COUNTRY_CACHE" = "CN" ]]; then
        primary="https://cnb.cool/bin456789/reinstall/-/git/raw/main"
        fallback="https://raw.githubusercontent.com/bin456789/reinstall/main"
    else
        primary="https://raw.githubusercontent.com/bin456789/reinstall/main"
        fallback="https://cnb.cool/bin456789/reinstall/-/git/raw/main"
    fi

    base="$primary"
    if ! curl -fsSL --connect-timeout 10 --max-time 60 "$base/reinstall.sh" -o "$REINSTALL_DIR/reinstall.sh" 2>/dev/null; then
        base="$fallback"
        curl -fsSL --connect-timeout 10 --max-time 60 "$base/reinstall.sh" -o "$REINSTALL_DIR/reinstall.sh" 2>/dev/null || return 1
    fi
    # trans.sh 由 reinstall.sh 运行时加载, 一并预下载
    curl -fsSL --connect-timeout 10 --max-time 60 "$base/trans.sh" -o "$REINSTALL_DIR/trans.sh" 2>/dev/null || true
    chmod +x "$REINSTALL_DIR/reinstall.sh" "$REINSTALL_DIR/trans.sh" 2>/dev/null
    return 0
}

reinstall_os() {
    # 项目不支持 OpenVZ / LXC 虚拟化
    # 无 systemd-detect-virt 的容器 (Alpine 等) 按 reinstall.sh 同款规则识别
    local virt=""
    if command -v systemd-detect-virt &>/dev/null; then
        virt=$(systemd-detect-virt 2>/dev/null || true)
    fi
    if [[ -z "$virt" ]]; then
        [[ -d /proc/vz ]] && virt="openvz"
        if [[ -z "$virt" ]] && [[ -f /proc/1/environ ]] && grep -q container=lxc /proc/1/environ 2>/dev/null; then
            virt="lxc"
        fi
    fi
    case "$virt" in
        openvz|lxc)
            log_error "当前为 $virt 虚拟化环境, bin456789/reinstall 不支持"
            log_info "可改用 LloydAsp/OsMutation 重装"
            read -rp "按回车返回..."
            return 0
            ;;
    esac

    # 数据格式: 名称|可选版本(空格分隔, 空=滚动版无版本参数)|默认版本|显示名
    local DISTROS=(
        "debian|9 10 11 12 13|13|Debian"
        "ubuntu|18.04 20.04 22.04 24.04 26.04|24.04|Ubuntu"
        "alpine|3.21 3.22 3.23 3.24|3.24|Alpine"
        "rocky|8 9 10|9|Rocky Linux"
        "almalinux|8 9 10|9|AlmaLinux"
        "centos|9 10|10|CentOS Stream"
        "fedora|43 44|43|Fedora"
        "opensuse|16.0 tumbleweed|16.0|openSUSE"
        "nixos|26.05|26.05|NixOS"
        "kali|last-snapshot rolling|rolling|Kali"
        "openeuler|20.03 22.03 24.03|24.03|openEuler"
        "anolis|7 8 23|23|Anolis"
        "opencloudos|8 9 23|23|OpenCloudOS"
        "arch|||Arch Linux"
        "gentoo|||Gentoo"
        "aosc|||安同 OS"
    )

    while true; do
        menu_header "重装系统 (bin456789/reinstall)"
        echo -e "  ${RED}⚠ 重装会清空整块磁盘上的所有数据, 不可恢复!${NC}"
        echo -e "  ${RED}⚠ 安装期间 SSH 断开, 耗时约 5~30 分钟 (视网络)${NC}"
        echo ""
        echo -e "  ${CYAN}目标系统:${NC}"
        local n_linux=${#DISTROS[@]}
        local i name versions defver disp hint
        for i in "${!DISTROS[@]}"; do
            IFS='|' read -r name versions defver disp <<< "${DISTROS[$i]}"
            hint=""
            [[ -n "$versions" ]] && hint="  ${BLUE}($(echo "$versions" | tr ' ' '/'))${NC}"
            echo -e "  ${GREEN}[$((i + 1))]${NC} ${disp}${hint}"
        done
        local n_win_auto=$((n_linux + 1)) n_win_iso=$((n_linux + 2)) n_dd=$((n_linux + 3))
        echo -e "  ${RED}[${n_win_auto}]${NC} Windows (自动查找官方 ISO)"
        echo -e "  ${RED}[${n_win_iso}]${NC} Windows (手动指定 ISO 链接)"
        echo -e "  ${RED}[${n_dd}]${NC} 自定义 DD 镜像 (需提供 img 链接)"
        menu_footer
        local cmd_args=()
        local choice
        prompt_choice choice

        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= n_linux )); then
            IFS='|' read -r name versions defver disp <<< "${DISTROS[$((choice - 1))]}"
            if [[ -n "$versions" ]]; then
                local ver
                while true; do
                    read -rp "$(echo -e "${BOLD}版本${NC} (${versions}) [${CYAN}${defver}${NC}]: ")" ver
                    ver=${ver:-$defver}
                    [[ " $versions " == *" $ver "* ]] && break
                    log_warn "无效版本: $ver，请重新输入"
                done
                cmd_args=("$name" "$ver")
            else
                cmd_args=("$name")
            fi
        elif [[ "$choice" = "$n_win_auto" ]]; then
            local win_img win_lang
            read -rp "$(echo -e "${BOLD}镜像名称${NC} [${CYAN}Windows 11 Pro${NC}]: ")" win_img
            win_img=${win_img:-"Windows 11 Pro"}
            read -rp "$(echo -e "${BOLD}语言${NC} [${CYAN}zh-cn${NC}]: ")" win_lang
            win_lang=${win_lang:-"zh-cn"}
            cmd_args=(windows --image-name "$win_img" --lang "$win_lang")
        elif [[ "$choice" = "$n_win_iso" ]]; then
            local win_iso win_img
            while true; do
                read -rp "$(echo -e "${BOLD}Windows ISO 链接${NC} (URL/磁力, 输入 q 返回): ")" win_iso
                [[ "$win_iso" = "q" ]] && continue 2
                [[ "$win_iso" =~ ^(https?://|magnet:\?) ]] && break
                log_warn "无效链接，请重新输入"
            done
            read -rp "$(echo -e "${BOLD}镜像名称${NC} [${CYAN}Windows 11 Pro${NC}]: ")" win_img
            win_img=${win_img:-"Windows 11 Pro"}
            cmd_args=(windows --iso "$win_iso" --image-name "$win_img")
        elif [[ "$choice" = "$n_dd" ]]; then
            local dd_url
            while true; do
                read -rp "$(echo -e "${BOLD}DD 镜像链接${NC} (img/iso, 输入 q 返回): ")" dd_url
                [[ "$dd_url" = "q" ]] && continue 2
                [[ "$dd_url" =~ ^https?:// ]] && break
                log_warn "无效链接，请重新输入"
            done
            cmd_args=(dd --img "$dd_url")
        elif [[ "$choice" = "0" ]]; then
            return 0
        else
            log_warn "请输入 0-${n_dd}"
            read -rp "按回车重新选择..."
            continue
        fi

        # ── 脚本下载 (已缓存则跳过重复下载) ──
        if [[ -f "$REINSTALL_DIR/reinstall.sh" ]]; then
            log_info "使用已下载的重装脚本: $REINSTALL_DIR"
        else
            if ! command -v curl &>/dev/null; then
                install_pkg curl || true
            fi
            command -v curl &>/dev/null || { log_error "curl 不可用，无法下载重装脚本"; read -rp "按回车继续..."; continue; }
            detect_country
            mkdir -p "$REINSTALL_DIR"
            log_info "下载重装脚本..."
            if ! reinstall_download; then
                log_error "脚本下载失败，请检查网络后重试"
                read -rp "按回车继续..."
                continue
            fi
            log_info "脚本已下载: $REINSTALL_DIR"
        fi

        echo ""
        local pw
        read -rp "$(echo -e "${BOLD}安装后 root 密码${NC} (填写 = 仅密码登录, 跳过公钥; 留空 = 继续询问 SSH 公钥): ")" pw
        [[ -n "$pw" ]] && cmd_args+=(--password "$pw")

        # 已设置密码则跳过公钥 (重装脚本不支持同时设置)
        if [[ -z "$pw" ]]; then
            local ssh_key
            read -rp "$(echo -e "${BOLD}SSH 公钥${NC} (路径/内容/github:用户名/URL, 留空 = 不指定): ")" ssh_key
            if [[ -n "$ssh_key" ]]; then
                ssh_key="${ssh_key/#\~/$HOME}"
                if [[ "$ssh_key" == /* || "$ssh_key" == ./* ]] && [[ ! -f "$ssh_key" ]]; then
                    log_error "公钥文件不存在: $ssh_key"
                    read -rp "按回车返回..."
                    continue
                fi
                cmd_args+=(--ssh-key "$ssh_key")
                log_warn "已指定公钥, 重装后仅可密钥登录"
            fi
        fi

        local port
        read -rp "$(echo -e "${BOLD}安装后 SSH 端口${NC} [${CYAN}22${NC}]: ")" port
        port=${port:-22}
        [[ "$port" =~ ^[0-9]+$ ]] || port=22
        [[ "$port" != "22" ]] && cmd_args+=(--ssh-port "$port")

        echo ""
        # 预览命令时隐藏密码参数
        local preview=() a skip_pw=false
        for a in "${cmd_args[@]}"; do
            if $skip_pw; then
                preview+=("******")
                skip_pw=false
            else
                preview+=("$a")
                [[ "$a" = "--password" ]] && skip_pw=true
            fi
        done
        log_info "即将执行: bash $REINSTALL_DIR/reinstall.sh ${preview[*]}"
        if ! confirm "最终确认：执行重装配置?" "n"; then
            log_info "已取消，返回菜单"
            continue
        fi

        log_info "写入重装引导..."
        if bash "$REINSTALL_DIR/reinstall.sh" "${cmd_args[@]}"; then
            log_info "重装引导已写入! 重启后将自动开始安装."
            log_info "如需取消重装 (重启前): bash $REINSTALL_DIR/reinstall.sh reset"
            if confirm "是否立即重启?" "n"; then
                log_info "3 秒后重启..."
                sleep 3
                reboot
            else
                log_info "稍后手动重启: reboot (重启前系统仍可正常使用)"
            fi
            return 0
        else
            log_error "重装配置失败，请检查上方错误信息"
            read -rp "按回车继续..."
        fi
    done
}

# =============================================================================
# 18. ddns-go 管理
# =============================================================================

# ── ddns-go 路径常量 ──
DDNSGO_DIR="/etc/ddns-go"
DDNSGO_CONF="$DDNSGO_DIR/config.yaml"
DDNSGO_LOG="/var/log/ddns-go.log"
DDNSGO_BIN="/usr/local/bin/ddns-go"

# ── 安装 ddns-go ──
install_ddnsgo() {
    clear 2>/dev/null || true
    log_step "安装 ddns-go"

    if command -v ddns-go &>/dev/null || [[ -x "$DDNSGO_BIN" ]]; then
        log_info "ddns-go 已安装: $({ "$DDNSGO_BIN" -v 2>/dev/null || ddns-go -v 2>/dev/null; } | head -1)"
        if ! confirm "ddns-go 已存在，是否重新安装?" "n"; then
            return 0
        fi
        uninstall_ddnsgo_silent
    fi

    install_pkg curl tar
    if ! command -v curl &>/dev/null || ! command -v tar &>/dev/null; then
        log_error "curl 或 tar 不可用，请先手动安装"
        return 1
    fi

    # ── 检测架构 ──
    local ARCH_RAW ARCH
    ARCH_RAW=$(uname -m)
    case "${ARCH_RAW}" in
        x86_64|amd64)  ARCH='x86_64' ;;
        x86|i686|i386) ARCH='i386' ;;
        aarch64|arm64) ARCH='arm64' ;;
        armv7l|armv7)  ARCH='armv7' ;;
        armv6l|armv6)  ARCH='armv6' ;;
        armv5l|armv5)  ARCH='armv5' ;;
        riscv64)       ARCH='riscv64' ;;
        *) log_error "不支持的架构: ${ARCH_RAW}"; return 1 ;;
    esac
    log_info "当前设备架构: ${ARCH_RAW} (${ARCH})"

    # ── 配置运行参数 ──
    echo ""
    echo -e "${MAGENTA}请配置 ddns-go 运行参数:${NC}"
    local listen_addr sync_interval
    read -rp "$(echo -e "${BOLD}监听地址 -l${NC} [${CYAN}:9876${NC}]: ")" listen_addr
    listen_addr=${listen_addr:-:9876}
    listen_addr="${listen_addr#"${listen_addr%%[![:space:]]*}"}"
    listen_addr="${listen_addr%"${listen_addr##*[![:space:]]}"}"
    local listen_re='^(\[[0-9A-Fa-f:]+\]|[0-9A-Za-z._-]*)?:[0-9]+$'
    if [[ ! "$listen_addr" =~ $listen_re ]]; then
        log_error "无效的监听地址: ${listen_addr} (示例: :9876 或 127.0.0.1:9876)"
        return 1
    fi
    read_int sync_interval "同步间隔秒数 -f" 300 1

    # ── 获取最新版本与下载地址 ──
    local latest_url VERSION VER_NUM DOWNLOAD_URL
    latest_url=$(curl -fsSLI --connect-timeout 10 --max-time 30 -o /dev/null -w '%{url_effective}' \
        "https://github.com/jeessy2/ddns-go/releases/latest" 2>/dev/null || true)
    VERSION="${latest_url##*/}"
    if [[ -z "$VERSION" ]] || [[ "$VERSION" = "latest" ]]; then
        VERSION=$(curl -fsSL --connect-timeout 10 --max-time 30 \
            "https://api.github.com/repos/jeessy2/ddns-go/releases/latest" 2>/dev/null | \
            awk -F'"' '/"tag_name"/{print $4; exit}')
    fi
    if [[ -z "$VERSION" ]]; then
        log_error "获取 ddns-go 版本失败，请检查网络连接"
        return 1
    fi
    VER_NUM="${VERSION#v}"
    DOWNLOAD_URL="https://github.com/jeessy2/ddns-go/releases/download/${VERSION}/ddns-go_${VER_NUM}_linux_${ARCH}.tar.gz"
    log_info "获取到的版本: ${VERSION}"

    # ── 下载并安装 (使用独立临时目录，失败自动清理) ──
    local tmp_dir
    tmp_dir=$(mktemp -d) || { log_error "创建临时目录失败"; return 1; }
    register_temp "$tmp_dir"
    log_info "正在下载 ddns-go ..."
    if ! curl -fL --connect-timeout 15 --max-time 300 -o "${tmp_dir}/ddns-go.tar.gz" "$DOWNLOAD_URL"; then
        rm -rf "$tmp_dir"
        log_error "下载失败: ${DOWNLOAD_URL}"
        return 1
    fi
    if ! tar -xzf "${tmp_dir}/ddns-go.tar.gz" -C "$tmp_dir" || [[ ! -f "${tmp_dir}/ddns-go" ]]; then
        rm -rf "$tmp_dir"
        log_error "解压失败"
        return 1
    fi
    chmod +x "${tmp_dir}/ddns-go" && mv "${tmp_dir}/ddns-go" "$DDNSGO_BIN"
    rm -rf "$tmp_dir"
    log_info "ddns-go 下载安装完成"

    mkdir -p "$DDNSGO_DIR"

    # ── 使用 ddns-go 内置命令安装并启动服务 ──
    if ! "$DDNSGO_BIN" -s install -l "$listen_addr" -f "$sync_interval" -c "$DDNSGO_CONF"; then
        log_error "ddns-go 服务安装失败"
        return 1
    fi

    log_info "ddns-go 安装完成并已启动!"
    "$DDNSGO_BIN" -v 2>/dev/null | head -1 || true
    if [[ "$listen_addr" == :* ]]; then
        log_info "Web 管理地址: http://<服务器IP>${listen_addr}"
    else
        log_info "Web 管理地址: http://${listen_addr}"
    fi
}

# ── 静默卸载 ──
uninstall_ddnsgo_silent() {
    if [[ -x "$DDNSGO_BIN" ]]; then
        "$DDNSGO_BIN" -s uninstall 2>/dev/null || true
    elif command -v ddns-go &>/dev/null; then
        ddns-go -s uninstall 2>/dev/null || true
    fi
    manage_service stop ddns-go
    manage_service disable ddns-go
    rm -f "$DDNSGO_BIN"
    rm -f /etc/systemd/system/ddns-go.service
    rm -f /etc/init.d/ddns-go
    rm -f "$DDNSGO_LOG"
    command -v systemctl &>/dev/null && systemctl daemon-reload 2>/dev/null || true
}

# ── 卸载 ddns-go ──
uninstall_ddnsgo() {
    log_step "卸载 ddns-go"
    uninstall_ddnsgo_silent
    log_info "ddns-go 已卸载 (配置文件保留在 ${DDNSGO_CONF})"
}

# ── ddns-go 管理菜单 ──
ddnsgo_manage() {
    if ! command -v ddns-go &>/dev/null && [[ ! -x "$DDNSGO_BIN" ]]; then
        log_warn "ddns-go 未安装"
        if confirm "是否现在安装 ddns-go?" "y"; then
            if ! install_ddnsgo; then
                pause_enter "按回车返回..."
                return 0
            fi
            pause_enter
        else
            return 0
        fi
    fi

    while true; do
        local dg_status dg_ver
        dg_status=$(manage_service status ddns-go && echo -e "${GREEN}运行中${NC}" || echo -e "${RED}未运行${NC}")
        dg_ver=$({ "$DDNSGO_BIN" -v 2>/dev/null || ddns-go -v 2>/dev/null; } | head -1)

        menu_header "ddns-go 管理"
        echo -e "  状态: ${dg_status}"
        echo -e "  版本: ${dg_ver:-未知}"
        echo -e "  配置: $DDNSGO_CONF"
        echo ""
        print_service_base_menu
        echo -e "  ${CYAN}[6]${NC} 编辑配置文件"
        echo -e "  ${CYAN}[7]${NC} 查看日志"
        echo -e "  ${RED}[8]${NC} 卸载 ddns-go"
        menu_footer
        local sub
        prompt_choice sub

        if handle_service_base_action "ddns-go" "$sub"; then
            :
        else
            case $sub in
                6)
                    if edit_config_file "$DDNSGO_CONF"; then
                        log_info "配置文件已保存"
                    fi
                    ;;
                7)
                    echo ""
                    if command -v journalctl &>/dev/null && journalctl -u ddns-go --no-pager -n 50 2>/dev/null; then
                        true
                    elif [[ -f "$DDNSGO_LOG" ]]; then
                        tail -50 "$DDNSGO_LOG" 2>/dev/null
                    else
                        log_warn "日志文件不存在，请手动查看"
                    fi
                    ;;
                8)
                    if confirm "确认卸载 ddns-go?" "n"; then
                        uninstall_ddnsgo
                        pause_enter
                        return 0
                    fi
                    ;;
                0) break ;;
                *) log_warn "无效选项，请输入 0-8" ;;
            esac
        fi
        pause_enter
    done
}

# =============================================================================
# 自动模式 & CLI 参数分发
# =============================================================================
run_auto_mode() {
    echo ""
    echo -e "${YELLOW}自动模式：按菜单顺序执行...${NC}"
    set_timezone Asia/Shanghai
    linux_update
    linux_tools
    enable_bbr
    # create_swap 2048 60
    install_docker "auto"
    # auto_kernel_optimize "true" "true"
    cleanup_services
    linux_clean
    echo ""
    log_info "全部完成!"
}

parse_cli_args() {
    NON_INTERACTIVE=true
    while [[ $# -gt 0 ]]; do
        case "$1" in
            -h|--help)
                show_usage
                return 0
                ;;
            --info)
                show_system_info
                ;;
            --tz)
                if [[ -z "${2:-}" ]]; then
                    log_error "--tz 需要指定时区参数 (如 --tz Asia/Shanghai)"
                    return 1
                fi
                set_timezone "$2"
                shift
                ;;
            --update)
                linux_update
                ;;
            --tools)
                linux_tools
                ;;
            --bbr)
                enable_bbr
                ;;
            --bbr-off)
                disable_bbr
                ;;
            --swap)
                local sw_size="${2:-}" sw_swp="60"
                if ! [[ "$sw_size" =~ ^[0-9]+$ ]] || (( sw_size <= 0 )); then
                    log_error "--swap 需要指定正整数 MB (如 --swap 2048 [60])"
                    return 1
                fi
                shift
                if [[ -n "${2:-}" && "${2:-}" != --* ]]; then
                    if ! [[ "$2" =~ ^[0-9]+$ ]] || (( $2 < 1 || $2 > 100 )); then
                        log_error "swappiness 需为 1-100 的整数: $2"
                        return 1
                    fi
                    sw_swp="$2"
                    shift
                fi
                create_swap "$sw_size" "$sw_swp"
                ;;
            --optimize)
                auto_kernel_optimize "true" "true"
                ;;
            --kernel-status)
                show_kernel_status
                ;;
            --docker)
                install_docker "auto"
                ;;
            --cleanup-services)
                cleanup_services
                ;;
            --clean)
                linux_clean
                ;;
            --auto)
                run_auto_mode
                ;;
            *)
                log_error "未知参数: $1"
                show_usage
                return 1
                ;;
        esac
        shift
    done
}

# =============================================================================
# 交互式主菜单
# =============================================================================
main() {
    # 传入 CLI 参数时进入非交互执行模式
    if [[ $# -gt 0 ]]; then
        parse_cli_args "$@"
        return $?
    fi

    while true; do
        clear 2>/dev/null || true

        # ── 顶部信息栏 ──
        local mem_usage swap_status bbr_status tz disk_usage os_info arch kernel
        mem_usage=$(free_h | awk '/^Mem:/{print $3 "/" $2}')
        if swap_list | grep -q .; then
            swap_status=$(free_h | awk '/^Swap:/{print $3 "/" $2}')
        else
            swap_status="未配置"
        fi
        disk_usage=$(df -hP / | awk '$NF=="/"{printf "%s/%s (%s)", $(NF-3), $(NF-4), $(NF-1)}')
        os_info=$(grep PRETTY_NAME /etc/os-release 2>/dev/null | cut -d '=' -f2 | tr -d '"')
        arch=$(uname -m)
        kernel=$(uname -r)
        tz=$( (timedatectl 2>/dev/null || true) | awk '/Time zone/{print $3}')
        [[ -z "$tz" ]] && tz=$(date +"%Z")
        if sysctl_get net.ipv4.tcp_congestion_control | grep -q bbr; then
            bbr_status="${GREEN}已启用${NC}"
        else
            bbr_status="${RED}未启用${NC}"
        fi

        echo ""
        echo -e "  ${BOLD}${GREEN}🚀 VPS 初始化管理面板${NC} ${YELLOW}v1.0${NC}"
        echo -e "  ${CYAN}${MENU_LINE}${NC}"
        echo -e "   💿 ${CYAN}系统${NC}  ·  ${os_info}"
        echo -e "   💻 ${CYAN}架构${NC}  ·  ${arch}"
        echo -e "   🐧 ${CYAN}内核${NC}  ·  ${kernel}"
        echo -e "   🧮 ${CYAN}内存${NC}  ·  ${mem_usage}"
        echo -e "   💽 ${CYAN}Swap${NC}  ·  ${swap_status}"
        echo -e "   💾 ${CYAN}磁盘${NC}  ·  ${disk_usage}"
        echo -e "   🕒 ${CYAN}时区${NC}  ·  ${tz}"
        echo -e "   🌐 ${CYAN}BBR ${NC}  ·  ${bbr_status}"
        echo -e "  ${CYAN}${MENU_LINE}${NC}"
        echo ""

        # ── 功能菜单 ──
        echo -e "  ${CYAN}[1]${NC}  查看系统详情"
        echo -e "  ${CYAN}[2]${NC}  时区设置"
        echo -e "  ${CYAN}[3]${NC}  系统更新"
        echo -e "  ${CYAN}[4]${NC}  安装常用工具"
        echo -e "  ${CYAN}[5]${NC}  BBR 管理"
        echo -e "  ${CYAN}[6]${NC}  Swap 配置"
        echo -e "  ${CYAN}[7]${NC}  Docker 管理"
        echo -e "  ${CYAN}[8]${NC}  智能内核调优"
        echo -e "  ${CYAN}[9]${NC}  服务精简"
        echo -e "  ${CYAN}[10]${NC} 系统垃圾清理"
        echo -e "  ${CYAN}[11]${NC} NodeQuality测试"
        echo -e "  ${CYAN}[12]${NC} TcpQuality测试"
        echo -e "  ${CYAN}[13]${NC} SSH 管理"
        echo -e "  ${CYAN}[14]${NC} 更换软件源"
        echo -e "  ${CYAN}[15]${NC} sing-box 管理"
        echo -e "  ${CYAN}[16]${NC} mihomo 管理"
        echo -e "  ${CYAN}[17]${NC} komari-agent 管理"
        echo -e "  ${CYAN}[18]${NC} ddns-go 管理"
        echo -e "  ${CYAN}[19]${NC} 自定义 DNS 设置"
        echo -e "  ${RED}[20]${NC} 重装系统 (危险)"
        echo ""
        echo -e "  ${BLUE}${MENU_LINE}${NC}"
        echo -e "   ${YELLOW}[A]${NC} 一键自动优化      ${RED}[0]${NC} 退出脚本"
        echo ""

        local choice
        prompt_choice choice

        case $choice in
            1)
                show_system_info
                ;;
            2)
                set_timezone
                continue
                ;;
            3)
                linux_update
                ;;
            4)
                linux_tools
                ;;
            5)
                bbr_manage
                continue
                ;;
            6)
                swap_manage
                continue
                ;;
            7)
                docker_manage
                continue
                ;;
            8)
                kernel_tuning_manage
                continue
                ;;
            9)
                cleanup_services
                ;;
            10)
                linux_clean
                ;;
            11)
                bash <(curl -fsSL https://run.NodeQuality.com) || true
                ;;
            12)
                detect_country
                if [[ "$COUNTRY_CACHE" == "CN" ]]; then
                    bash <(curl -fsSL https://tcpquality.ibsgss.uk/run) || true
                else
                    bash <(curl -fsSL https://raw.githubusercontent.com/ibsgss/TcpQuality/main/runTcpQuality.sh) || true
                fi
                ;;
            13)
                ssh_manage
                continue
                ;;
            14)
                change_os_mirror
                continue
                ;;
            15)
                singbox_manage
                continue
                ;;
            16)
                mihomo_manage
                continue
                ;;
            17)
                komari_manage
                continue
                ;;
            18)
                ddnsgo_manage
                continue
                ;;
            19)
                set_dns
                continue
                ;;
            20)
                reinstall_os
                continue
                ;;
            [Aa])
                run_auto_mode
                ;;
            0)
                echo ""
                log_info "退出。"
                exit 0
                ;;
            *)
                log_warn "无效选项，请输入 0-20 或 A"
                ;;
        esac

        # 非退出选项等待回车返回
        if [[ "$choice" != "0" ]]; then
            pause_enter "$(echo -e "  ${BOLD}按回车返回菜单...${NC}")"
        fi
    done
}

if [[ "${INIT_SH_NO_MAIN:-0}" != "1" ]]; then
    main "$@"
fi
