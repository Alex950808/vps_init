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
