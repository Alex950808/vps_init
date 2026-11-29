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
