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
