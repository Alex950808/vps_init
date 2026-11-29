# =============================================================================
# 1. Swap 创建
# =============================================================================
create_swap() {
    local size_mb="$1"
    local swappiness_val="$2"

    log_step "创建 Swap"

    local available_mb
    available_mb=$(df -mP / | awk '$NF=="/"{print $(NF-2)}')

    # 检查是否已存在 swap
    if swap_list | grep -q .; then
        # 估算删除旧文件型 swap 后可释放的空间 (MB)
        local reclaimable_mb
        reclaimable_mb=$(awk 'NR>1 && $2=="file" {sum += int($3/1024)} END{print sum+0}' /proc/swaps 2>/dev/null)
        log_warn "系统已存在 Swap:"
        swap_list
        log_info "磁盘可用: ${available_mb}MB (旧 Swap 文件约可释放: ${reclaimable_mb}MB)"
        if (( available_mb + reclaimable_mb < size_mb )); then
            log_error "即使删除旧 Swap，磁盘空间仍不足！可用: $((available_mb + reclaimable_mb))MB, 需要: ${size_mb}MB"
            return 1
        fi
        if ! confirm "是否需要重新创建 Swap (会先删除旧的)?" "n"; then
            log_info "跳过 Swap 创建"
            return 0
        fi

        # 关闭所有旧 swap 并清理 fstab
        log_info "正在删除旧的 Swap..."

        # 从 /proc/swaps 读取实际的 swap 文件路径
        local old_swaps=() old_swap
        while IFS= read -r old_swap; do
            [[ -n "$old_swap" ]] && old_swaps+=("$old_swap")
        done < <(awk 'NR>1 && $1 ~ /^\// {print $1}' /proc/swaps)
        swapoff -a 2>/dev/null || true

        # 移除 fstab 中所有 swap 条目
        sed -i '/[[:space:]]swap[[:space:]]/d' /etc/fstab

        # 删除实际的 swap 文件
        for old_swap in "${old_swaps[@]}"; do
            if [[ -f "$old_swap" ]]; then
                rm -f "$old_swap" && log_info "  已删除: $old_swap"
            fi
        done

        # 删除旧 Swap 后重新检测可用空间
        available_mb=$(df -mP / | awk '$NF=="/"{print $(NF-2)}')
    fi

    if [[ $available_mb -lt $size_mb ]]; then
        log_error "磁盘空间不足！可用: ${available_mb}MB, 需要: ${size_mb}MB"
        return 1
    fi

    local swap_file="/swapfile"
    log_info "创建 ${size_mb}MB Swap 文件: ${swap_file}"

    # GNU dd 才支持 status=progress (Alpine BusyBox dd 不支持)
    local dd_extra=()
    dd --version 2>&1 | grep -qi gnu && dd_extra=(status=progress)

    # fallocate 更快；若文件系统 (如 Btrfs) 导致 swapon 失败则自动回退 dd，失败时清理残留文件
    local created_ok=false
    if command -v fallocate &>/dev/null && fallocate -l "${size_mb}M" "$swap_file" 2>/dev/null; then
        chmod 600 "$swap_file"
        if mkswap "$swap_file" && swapon "$swap_file" 2>/dev/null; then
            created_ok=true
        else
            log_warn "fallocate 创建的 Swap 无法启用 (可能不支持当前文件系统)，改用 dd 重建..."
            rm -f "$swap_file"
        fi
    fi

    if ! $created_ok; then
        if ! dd if=/dev/zero of="$swap_file" bs=1M count="$size_mb" "${dd_extra[@]}"; then
            rm -f "$swap_file"
            log_error "dd 创建 Swap 文件失败，已清理残留文件"
            return 1
        fi
        chmod 600 "$swap_file"
        if ! mkswap "$swap_file" || ! swapon "$swap_file"; then
            rm -f "$swap_file"
            log_error "Swap 格式化或启用失败，已清理残留文件"
            return 1
        fi
    fi

    # 写入 fstab (精确匹配行首路径，避免误命中注释或相似路径)
    if ! grep -Eq "^[[:space:]]*${swap_file}[[:space:]]" /etc/fstab 2>/dev/null; then
        echo "$swap_file none swap sw 0 0" >> /etc/fstab
    fi

    # Alpine: 确保 OpenRC swap 服务开机启用 (swapon -a 依赖它)
    command -v rc-update &>/dev/null && rc-update add swap boot 2>/dev/null || true

    # 持久化 swappiness → 99-swap.conf (字典序晚于 99-optimize.conf，后执行者生效)
    local swap_conf="/etc/sysctl.d/99-swap.conf"
    cat > "$swap_conf" <<EOF
# Swap 配置 (由 VPS 初始化脚本生成)
vm.swappiness = ${swappiness_val}
EOF
    sysctl -w "vm.swappiness=${swappiness_val}" 2>/dev/null || true

    log_info "Swap 创建完成!"
    swap_list
    free_h
}

# ── 关闭并删除 Swap ──
disable_swap() {
    log_step "关闭 Swap"

    if ! swap_list | grep -q .; then
        log_info "Swap 未启用，无需关闭"
        return 0
    fi

    log_warn "当前 Swap:"
    swap_list
    free_h

    if ! confirm "确认关闭并删除 Swap?" "n"; then
        log_info "已取消"
        return 0
    fi

    # 先记录 swap 文件路径 (swapoff 后 /proc/swaps 即清空，后读会漏删)
    local old_swaps=() old_swap
    while IFS= read -r old_swap; do
        [[ -n "$old_swap" ]] && old_swaps+=("$old_swap")
    done < <(awk 'NR>1 && $1 ~ /^\// {print $1}' /proc/swaps)

    # 关闭所有 swap
    log_info "关闭 Swap..."
    swapoff -a 2>/dev/null || true

    # 删除 fstab 中所有 swap 条目
    sed -i '/[[:space:]]swap[[:space:]]/d' /etc/fstab

    # 删除实际的 swap 文件
    for old_swap in "${old_swaps[@]}"; do
        if [[ -f "$old_swap" ]]; then
            rm -f "$old_swap" && log_info "  已删除: $old_swap"
        fi
    done

    # 清理 swappiness 持久化配置；若存在内核优化配置则恢复其 swappiness
    rm -f /etc/sysctl.d/99-swap.conf
    local opt_swp=""
    if [[ -f /etc/sysctl.d/99-optimize.conf ]]; then
        opt_swp=$(awk -F'=' '/^[[:space:]]*vm\.swappiness[[:space:]]*=/{gsub(/[[:space:]]/, "", $2); print $2; exit}' /etc/sysctl.d/99-optimize.conf)
    fi
    sysctl -w "vm.swappiness=${opt_swp:-60}" 2>/dev/null || true

    log_info "Swap 已关闭并删除"
    free_h
}

# ── Swap 配置菜单 ──
swap_manage() {
    while true; do
        menu_header "Swap 配置"
        echo -e "  ${GREEN}[1]${NC} 创建/重建 Swap"
        echo -e "  ${GREEN}[2]${NC} 关闭并删除 Swap"
        menu_footer
        local sw_choice
        prompt_choice sw_choice
        case $sw_choice in
            1)
                local size swp
                read_int size "Swap 大小 (MB)" 2048 1
                read_int swp "Swappiness 值 (1-100)" 60 1 100
                create_swap "$size" "$swp"
                ;;
            2) disable_swap ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-2" ;;
        esac
        pause_enter
    done
}
