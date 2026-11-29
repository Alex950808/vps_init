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
