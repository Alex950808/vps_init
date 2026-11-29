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
