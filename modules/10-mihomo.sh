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
