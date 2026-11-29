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
