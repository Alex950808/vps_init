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
