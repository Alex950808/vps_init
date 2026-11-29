# =============================================================================
# 4. 时区设置
# =============================================================================
set_timezone() {
    # 常用时区列表
    local TZ_LIST=(
        "Asia/Shanghai" "Asia/Hong_Kong" "Asia/Taipei" "Asia/Singapore" "Asia/Tokyo"
        "Asia/Seoul" "Asia/Kolkata" "Asia/Dubai" "Europe/London" "Europe/Berlin"
        "Europe/Moscow" "America/New_York" "America/Chicago" "America/Los_Angeles" "UTC"
    )

    # 设置时区: timedatectl 优先, 无 systemd 回落 localtime 链接
    tz_apply() {
        local tz="$1"
        if ! [[ "$tz" =~ ^[A-Za-z0-9_+\-]+(/[A-Za-z0-9_+\-]+)*$ ]]; then
            log_error "时区格式无效: $tz"
            return 1
        fi
        if [[ ! -f "/usr/share/zoneinfo/$tz" ]]; then
            # Alpine 等系统默认无 tzdata, 自动安装后重试
            install_pkg tzdata
        fi
        if [[ ! -f "/usr/share/zoneinfo/$tz" ]]; then
            log_error "时区不存在 (tzdata 安装失败?): $tz"
            return 1
        fi
        if command -v timedatectl &>/dev/null && timedatectl set-timezone "$tz" 2>/dev/null; then
            return 0
        fi
        ln -sf "/usr/share/zoneinfo/$tz" /etc/localtime 2>/dev/null || \
            cp -f "/usr/share/zoneinfo/$tz" /etc/localtime
        return 0
    }

    tz_show() {
        local cur
        cur=$( (timedatectl 2>/dev/null || true) | awk '/Time zone/{print $3}')
        [[ -z "$cur" ]] && cur=$(readlink /etc/localtime 2>/dev/null | sed 's|.*/zoneinfo/||')
        [[ -z "$cur" ]] && cur=$(date +"%Z")
        echo "$cur"
    }

    # 传参时直接设置 (自动模式无交互), 否则进入选择菜单
    if [[ -n "$1" ]]; then
        tz_apply "$1"
        log_info "当前时间: $(date '+%Y-%m-%d %H:%M:%S %Z')"
        return
    fi

    while true; do
        menu_header "时区设置"
        echo -e "  当前时区: ${GREEN}$(tz_show)${NC}   当前时间: ${GREEN}$(date '+%Y-%m-%d %H:%M:%S')${NC}"
        echo ""

        local i
        for i in "${!TZ_LIST[@]}"; do
            echo -e "  ${CYAN}[$((i + 1))]${NC} ${TZ_LIST[$i]}"
        done
        echo -e "  ${CYAN}[c]${NC} 自定义时区 (如 Europe/Paris)"
        menu_footer
        local choice tz=""
        prompt_choice choice

        case $choice in
            0) break ;;
            c)
                local tz_input
                read -rp "$(echo -e "${BOLD}请输入时区${NC} (如 Europe/Paris): ")" tz_input
                tz="$tz_input"
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#TZ_LIST[@]} )); then
                    tz="${TZ_LIST[$((choice - 1))]}"
                else
                    log_warn "无效选项，请输入 0-${#TZ_LIST[@]} 或 c"
                fi
                ;;
        esac

        if [[ -n "$tz" ]]; then
            if tz_apply "$tz"; then
                log_info "时区已设置为 ${tz} (当前: $(tz_show) $(date '+%Y-%m-%d %H:%M:%S %Z'))"
            fi
        fi
        pause_enter
    done
}

# =============================================================================
# 4.5 自定义 DNS 设置 (先备份再写入, 支持 DNS64 服务器选择)
# =============================================================================
set_dns() {
    # 目标 resolv.conf (符号链接解析到真实文件)
    local RESOLV="/etc/resolv.conf"
    local RESOLV_REAL="$RESOLV"
    if [[ -L "$RESOLV" ]]; then
        RESOLV_REAL=$(readlink -f "$RESOLV" 2>/dev/null || echo "$RESOLV")
        log_warn "${RESOLV} 是符号链接，实际写入: ${RESOLV_REAL}"
    fi
    [[ -f "$RESOLV_REAL" ]] || touch "$RESOLV_REAL"

    # DNS64 提供商 (名称 + 空格分隔的 nameserver 列表, 新增只需加数组元素)
    local DNS_NAMES=("nat64.net" "Trex" "level66" "go6Labs" "Cloudflare" "Google" "Christian Dresel" "IPng" "Tuxis")
    local DNS_SERVERS=(
        "2a00:1098:2b::1 2a00:1098:2c::1 2a01:4ff:f0:9876::1 2a01:4f8:c2c:123f::1 2a01:4f9:c010:3f02::1"
        "2001:67c:2b0::4 2001:67c:2b0::6"
        "2001:67c:2960::64 2001:67c:2960::6464 2001:67c:2960:5353:5353:5353:5353:5353 2001:67c:2960:6464:6464:6464:6464:6464"
        "2001:67c:27e4::60 2001:67c:27e4::64 2001:67c:27e4:15::64 2001:67c:27e4:15::6411"
        "2606:4700:4700::64 2606:4700:4700::6400"
        "2001:4860:4860::64 2001:4860:4860::6464"
        "2a0b:f4c0:4d:53::1 2a01:4f8:221:2d08::213"
        "2a02:898::146:1"
        "2a03:7900:2:0:31:3:104:161"
    )

    # 首次修改前备份 (与脚本其他备份逻辑一致)
    dns_backup() {
        if [[ ! -f "${RESOLV_REAL}.bak" ]]; then
            cp -a "$RESOLV_REAL" "${RESOLV_REAL}.bak"
            log_info "已备份: ${RESOLV_REAL} → ${RESOLV_REAL}.bak"
        else
            log_info "已有备份 ${RESOLV_REAL}.bak，跳过备份"
        fi
    }

    # 校验单个 IPv4 / IPv6 地址格式，防止通配符或非法内容写坏 resolv.conf
    is_valid_ipv4() {
        local ip="$1" o
        [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] || return 1
        local octets=("${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}" "${BASH_REMATCH[3]}" "${BASH_REMATCH[4]}")
        for o in "${octets[@]}"; do
            [[ "$o" =~ ^0[0-9] ]] && return 1
            (( 10#$o <= 255 )) || return 1
        done
        return 0
    }

    is_valid_ipv6() {
        local ip="$1"
        [[ "$ip" =~ ^[0-9A-Fa-f:]+$ ]] || return 1
        [[ "$ip" == *:* ]] || return 1
        [[ "$ip" == *:::* ]] && return 1
        local without_dc="${ip/::/}"
        [[ "$without_dc" == *::* ]] && return 1

        local has_dc=false
        [[ "$ip" == *::* ]] && has_dc=true
        if ! $has_dc; then
            [[ "$ip" == :* || "$ip" == *: ]] && return 1
        else
            [[ "$ip" == :[^:]* || "$ip" == *[^:]: ]] && return 1
        fi

        local IFS=':' groups=() g count=0
        read -ra groups <<< "$ip"
        for g in "${groups[@]}"; do
            [[ -z "$g" ]] && continue
            [[ "$g" =~ ^[0-9A-Fa-f]{1,4}$ ]] || return 1
            count=$((count + 1))
        done
        if $has_dc; then
            (( count <= 7 )) || return 1
        else
            (( count == 8 )) || return 1
        fi
        return 0
    }

    is_valid_ip() {
        is_valid_ipv4 "$1" || is_valid_ipv6 "$1"
    }

    # 按数组逐行安全写入 nameserver (避免未引号分词与通配符展开)
    dns_write() {
        local tmp_resolv addr
        tmp_resolv=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
        register_temp "$tmp_resolv"
        for addr in "$@"; do
            printf 'nameserver %s\n' "$addr" >> "$tmp_resolv"
        done
        cat "$tmp_resolv" > "$RESOLV_REAL"
        rm -f "$tmp_resolv"
    }

    dns_show() {
        while IFS= read -r dns_line; do
            [[ -n "$dns_line" ]] || continue
            printf "  ${GREEN}%s${NC}\n" "$dns_line"
        done < "$RESOLV_REAL"
    }

    while true; do
        menu_header "自定义 DNS 设置"
        echo -e "  ${CYAN}当前 DNS:${NC}"
        dns_show
        echo ""

        local i ncount
        for i in "${!DNS_NAMES[@]}"; do
            ncount=$(wc -w <<< "${DNS_SERVERS[$i]}")
            echo -e "  ${CYAN}[$((i + 1))]${NC} ${DNS_NAMES[$i]} (${ncount})"
        done
        echo -e "  ${CYAN}[c]${NC} 自定义 DNS 服务器"
        echo -e "  ${CYAN}[r]${NC} 还原默认 DNS"
        menu_footer
        local choice servers=""
        prompt_choice choice

        case $choice in
            0) break ;;
            r)
                if [[ -f "${RESOLV_REAL}.bak" ]]; then
                    cp -a "${RESOLV_REAL}.bak" "$RESOLV_REAL"
                    rm -f "${RESOLV_REAL}.bak"
                    log_info "已还原默认 DNS"
                else
                    log_warn "未找到备份 ${RESOLV_REAL}.bak，无法还原"
                fi
                ;;
            c)
                local dns_input
                read -rp "$(echo -e "${BOLD}请输入 DNS 服务器 (空格分隔)${NC}: ")" dns_input
                if [[ -n "$dns_input" ]]; then
                    servers="$dns_input"
                else
                    log_warn "未输入任何 DNS，已取消"
                fi
                ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#DNS_NAMES[@]} )); then
                    servers="${DNS_SERVERS[$((choice - 1))]}"
                else
                    log_warn "无效选项，请输入 0-${#DNS_NAMES[@]}、c 或 r"
                fi
                ;;
        esac

        # 统一校验 → 备份 → 写入 → 展示
        if [[ -n "$servers" ]]; then
            local addr_list=() addr valid=true
            read -ra addr_list <<< "$servers"
            if [[ ${#addr_list[@]} -eq 0 ]]; then
                log_warn "未输入有效 DNS，已取消"
                valid=false
            else
                for addr in "${addr_list[@]}"; do
                    if ! is_valid_ip "$addr"; then
                        log_error "无效的 DNS IP 地址: $addr"
                        valid=false
                    fi
                done
            fi
            if $valid; then
                dns_backup
                if dns_write "${addr_list[@]}"; then
                    log_info "DNS 已设置:"
                    dns_show
                    log_warn "若系统由 systemd-resolved/NetworkManager/DHCP 管理，重启或续租后可能被覆盖 (可 chattr +i 或配置对应服务)"
                fi
            else
                log_warn "校验未通过，保留现有 DNS 配置"
            fi
        fi
        echo ""
        read -rp "按回车继续..."
    done
}
