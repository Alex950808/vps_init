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