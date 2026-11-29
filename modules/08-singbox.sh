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
