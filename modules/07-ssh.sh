# =============================================================================
# 14. SSH 管理
# =============================================================================
ssh_manage() {
    while true; do
        local pw_action
        if [[ "$(get_sshd_password_auth)" == "yes" ]]; then
            pw_action="${RED}关闭密码认证${NC}"
        else
            pw_action="${GREEN}启用密码认证${NC}"
        fi
        menu_header "SSH 管理"
        echo -e "  ${GREEN}[1]${NC} 生成新的 SSH 密钥对"
        echo -e "  ${GREEN}[2]${NC} 复制公钥到远程服务器 (ssh-copy-id)"
        echo -e "  ${GREEN}[3]${NC} 查看本地公钥"
        echo -e "  ${GREEN}[4]${NC} 查看已授权公钥 (authorized_keys)"
        echo -e "  ${GREEN}[5]${NC} ${pw_action}"
        menu_footer
        local sub
        prompt_choice sub

        case $sub in
            1) ssh_keygen ;;
            2) ssh_copy_id ;;
            3) show_ssh_pubkey ;;
            4) show_authorized_keys ;;
            5) ssh_password_auth_toggle ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-5" ;;
        esac
        pause_enter
    done
}

# ── 生成 SSH 密钥 ──
ssh_keygen() {
    log_step "生成 SSH 密钥对"

    # 确保 .ssh 目录存在
    mkdir -p ~/.ssh
    chmod 700 ~/.ssh

    # 选择密钥类型
    echo -e "\n${MAGENTA}请选择密钥类型:${NC}"
    echo -e "  ${CYAN}[1]${NC} ed25519     ${GREEN}(推荐)${NC} — 安全、快速、短密钥"
    echo -e "  ${CYAN}[2]${NC} rsa 4096           — 兼容性最好"
    echo -e "  ${CYAN}[3]${NC} ecdsa              — 中等安全，较快"
    echo -e "  ${RED}[0]${NC} 返回上级"
    echo ""
    local key_type choice
    while true; do
        read -rp "$(echo -e "${BOLD}请选择 (0-3)${NC} [${CYAN}1${NC}]: ")" choice
        choice=${choice:-1}
        case $choice in
            0) log_info "已取消"; return 0 ;;
            1) key_type="ed25519"; break ;;
            2) key_type="rsa"; break ;;
            3) key_type="ecdsa"; break ;;
            *) log_warn "请输入 0-3 之间的数字" ;;
        esac
    done

    log_info "密钥类型: ${key_type}"

    # RSA 额外询问位数
    local bits_arg=""
    if [[ "$key_type" = "rsa" ]]; then
        local bits
        read -rp "$(echo -e "${BOLD}RSA 密钥位数${NC} [${CYAN}4096${NC}]: ")" bits
        bits=${bits:-4096}
        bits_arg="-b $bits"
    fi

    # 询问密钥注释
    local comment
    read -rp "$(echo -e "${BOLD}请输入密钥注释 (如邮箱或用途说明)${NC}: ")" comment
    comment=${comment:-"user@example.com"}

    # 询问密钥路径
    local key_path
    local default_path="$HOME/.ssh/id_${key_type}"
    read -rp "$(echo -e "${BOLD}密钥保存路径${NC} [${CYAN}${default_path}${NC}]: ")" key_path
    key_path=${key_path:-"$default_path"}

    # 展开路径中的 ~
    key_path="${key_path/#\~/$HOME}"

    # 检查是否已存在
    if [[ -f "$key_path" ]]; then
        log_warn "密钥文件已存在: ${key_path}"
        if ! confirm "是否覆盖?" "n"; then
            log_info "跳过密钥生成"
            return 0
        fi
    fi

    # 询问是否设置密码
    if confirm "是否设置密钥密码 (passphrase)?" "n"; then
        ssh-keygen -t "$key_type" $bits_arg -C "$comment" -f "$key_path"
    else
        ssh-keygen -t "$key_type" $bits_arg -C "$comment" -f "$key_path" -N ""
    fi

    chmod 600 "${key_path}"
    chmod 644 "${key_path}.pub"

    log_info "密钥生成成功!"
    echo ""
    echo -e "  ${CYAN}类型:${NC} ${key_type}"
    echo -e "  ${CYAN}私钥:${NC} ${key_path}"
    echo -e "  ${CYAN}公钥:${NC} ${key_path}.pub"
    echo ""
    echo -e "${GREEN}────── 公钥内容 ──────${NC}"
    cat "${key_path}.pub"
    echo -e "${GREEN}────────────────────────${NC}"
}

# ── 复制 SSH 公钥到远程服务器 ──
ssh_copy_id() {
    log_step "复制公钥到远程服务器"

    # 查找可用的公钥
    local pub_keys=()
    local default_key=""
    local f
    for f in ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub ~/.ssh/id_ecdsa.pub ~/.ssh/id_ecdsa_sk.pub; do
        if [[ -f "$f" ]]; then
            pub_keys+=("$f")
            [[ -z "$default_key" ]] && default_key="$f"
        fi
    done

    if [[ ${#pub_keys[@]} -eq 0 ]]; then
        log_error "未找到任何 SSH 公钥，请先生成密钥"
        return 1
    fi

    # 选择要使用的公钥
    local use_key="$default_key"
    if [[ ${#pub_keys[@]} -gt 1 ]]; then
        echo -e "\n${MAGENTA}找到以下公钥:${NC}"
        local i
        for i in "${!pub_keys[@]}"; do
            printf "  %b[%s]%b %s\n" "${CYAN}" "$((i + 1))" "${NC}" "${pub_keys[$i]}"
        done
        local choice
        read -rp "请选择 (1-${#pub_keys[@]}) [1]: " choice
        choice=${choice:-1}
        if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#pub_keys[@]} )); then
            use_key="${pub_keys[$((choice - 1))]}"
        fi
    fi

    log_info "使用公钥: ${use_key}"

    # 询问远程服务器信息
    local remote
    read -rp "$(echo -e "${BOLD}远程服务器地址 (user@host 或 user@ip)${NC}: ")" remote

    if [[ -z "$remote" ]]; then
        log_warn "未输入远程地址，已取消"
        return 0
    fi

    # 询问 SSH 端口
    local port
    read -rp "$(echo -e "${BOLD}SSH 端口${NC} [${CYAN}22${NC}]: ")" port
    port=${port:-22}

    # 安装 ssh-copy-id 如果不存在
    if ! command -v ssh-copy-id &>/dev/null; then
        log_info "安装 ssh-copy-id..."
        install_pkg openssh-client || true
    fi

    # 尝试使用 ssh-copy-id
    if command -v ssh-copy-id &>/dev/null; then
        if [[ "$port" = "22" ]]; then
            ssh-copy-id -i "$use_key" "$remote"
        else
            ssh-copy-id -i "$use_key" -p "$port" "$remote"
        fi
    else
        # 手动方式复制 (公钥经 stdin 传输，避免拼进远端命令)
        log_info "手动复制公钥..."
        local remote_cmd='mkdir -p ~/.ssh && chmod 700 ~/.ssh && cat >> ~/.ssh/authorized_keys && chmod 600 ~/.ssh/authorized_keys'
        if [[ "$port" = "22" ]]; then
            ssh "$remote" "$remote_cmd" < "$use_key"
        else
            ssh -p "$port" "$remote" "$remote_cmd" < "$use_key"
        fi
    fi

    log_info "公钥复制完成! 测试连接..."
    if [[ "$port" = "22" ]]; then
        ssh -o ConnectTimeout=5 "$remote" "echo 'SSH 密钥认证成功!'"
    else
        ssh -p "$port" -o ConnectTimeout=5 "$remote" "echo 'SSH 密钥认证成功!'"
    fi
}

# ── 查看本地公钥 ──
show_ssh_pubkey() {
    log_step "本地 SSH 公钥"
    local found=false
    local f
    for f in ~/.ssh/id_ed25519.pub ~/.ssh/id_rsa.pub ~/.ssh/id_ecdsa.pub ~/.ssh/id_ecdsa_sk.pub; do
        if [[ -f "$f" ]]; then
            echo ""
            echo -e "  ${CYAN}${f}${NC}"
            echo -e "  ${GREEN}$(cat "$f")${NC}"
            found=true
        fi
    done
    if ! $found; then
        log_warn "未找到任何 SSH 公钥"
        if confirm "是否现在生成?" "y"; then
            ssh_keygen
        fi
    fi
}

# ── 查看 authorized_keys ──
show_authorized_keys() {
    log_step "已授权公钥 (authorized_keys)"
    local auth_file="$HOME/.ssh/authorized_keys"
    if [[ -f "$auth_file" ]]; then
        local count
        count=$(grep -c . "$auth_file" 2>/dev/null || echo "0")
        echo -e "  文件: ${CYAN}${auth_file}${NC}"
        echo -e "  密钥数: ${GREEN}${count}${NC}"
        echo ""
        local i=1
        local line
        while IFS= read -r line; do
            [[ -z "$line" ]] && continue
            local key_type comment
            key_type=$(echo "$line" | awk '{print $1}')
            comment=$(echo "$line" | awk '{print $NF}')
            echo -e "  ${CYAN}[${i}]${NC} ${key_type}  ${GREEN}${comment}${NC}"
            echo ""
            i=$((i + 1))
        done < "$auth_file"
    else
        log_warn "未找到 authorized_keys 文件"
    fi
}

# ── 获取密码登录当前生效状态 (sshd -T 有效配置) ──
get_sshd_password_auth() {
    sshd -T 2>/dev/null | awk 'tolower($1)=="passwordauthentication"{print tolower($2); exit}'
}

# ── 更新单个 sshd 配置文件全局段的 PasswordAuthentication (不破坏 Match 块) ──
sshd_set_global_pw_auth() {
    local file="$1" val="$2"
    local tmp_file
    tmp_file=$(mktemp) || return 1
    register_temp "$tmp_file"
    awk -v val="$val" '
    BEGIN { in_match = 0; done = 0 }
    {
        low = tolower($0)
        if (!in_match && low ~ /^[[:space:]]*match([[:space:]]|$)/) {
            if (!done) { print "PasswordAuthentication " val; done = 1 }
            in_match = 1
        }
        if (!in_match && low ~ /^[[:space:]]*#*[[:space:]]*passwordauthentication[[:space:]]+/) {
            if (!done) { print "PasswordAuthentication " val; done = 1 }
            next
        }
        print
    }
    END {
        if (!done) print "PasswordAuthentication " val
    }
    ' "$file" > "$tmp_file" && cat "$tmp_file" > "$file"
    local rc=$?
    rm -f "$tmp_file"
    return $rc
}

# ── 设置密码登录开关 (带备份与校验失败自动回滚，避免破坏 Match 块) ──
set_sshd_password_auth() {
    local enable="$1"
    local label="关闭"
    [[ "$enable" = "yes" ]] && label="启用"

    local conf="/etc/ssh/sshd_config"
    [[ -f "$conf" ]] || { log_error "未找到 $conf"; return 1; }

    # 首次修改前保留原始备份
    if [[ ! -f "${conf}.bak" ]]; then
        cp -a "$conf" "${conf}.bak"
        log_info "已备份: ${conf} → ${conf}.bak"
    fi

    # 本次修改前创建临时快照目录，用于 sshd -t 校验失败时原子回滚
    local bak_dir
    bak_dir=$(mktemp -d) || { log_error "创建临时备份目录失败"; return 1; }
    register_temp "$bak_dir"
    local dropin_dir="/etc/ssh/sshd_config.d"
    local dropin_file="${dropin_dir}/00-vps-init.conf"
    local dropin_existed=false
    [[ -f "$dropin_file" ]] && dropin_existed=true
    local touched_files=() f

    rollback_sshd_changes() {
        local idx
        for idx in "${!touched_files[@]}"; do
            [[ -f "${bak_dir}/${idx}" ]] && cp -a "${bak_dir}/${idx}" "${touched_files[$idx]}"
        done
        if ! $dropin_existed && [[ -f "$dropin_file" ]]; then
            rm -f "$dropin_file"
        fi
        rm -rf "$bak_dir"
    }

    backup_before_edit() {
        local target="$1"
        local idx=${#touched_files[@]}
        if [[ -f "$target" ]]; then
            cp -a "$target" "${bak_dir}/${idx}"
            touched_files+=("$target")
        fi
    }

    # 判断主配置头部是否启用了 Include /etc/ssh/sshd_config.d/*.conf (在首个活跃 PasswordAuthentication/Match 之前)
    local use_dropin=false
    if [[ -d "$dropin_dir" ]] && awk '
        BEGIN { ok = 0 }
        {
            low = tolower($0)
            if (low ~ /^[[:space:]]*(#|$)/) next
            if (low ~ /^[[:space:]]*include[[:space:]]+\/etc\/ssh\/sshd_config\.d\/\*\.conf/) { ok = 1; exit }
            if (low ~ /^[[:space:]]*(passwordauthentication|match)([[:space:]]|$)/) { ok = 0; exit }
        }
        END { exit (ok ? 0 : 1) }
    ' "$conf"; then
        use_dropin=true
    fi

    if $use_dropin; then
        backup_before_edit "$dropin_file"
        printf '# SSH 密码认证配置 (由 VPS 初始化脚本生成)\nPasswordAuthentication %s\n' "$enable" > "$dropin_file"
        chmod 600 "$dropin_file" 2>/dev/null || true
    fi

    # 若未启用 drop-in 或 drop-in 被字典序更早的文件覆盖，则安全更新主配置及 sshd_config.d 全局段
    local cur_eff=""
    command -v sshd &>/dev/null && cur_eff=$(get_sshd_password_auth)
    if ! $use_dropin || { [[ -n "$cur_eff" ]] && [[ "$cur_eff" != "$enable" ]]; }; then
        backup_before_edit "$conf"
        sshd_set_global_pw_auth "$conf" "$enable"
        for f in /etc/ssh/sshd_config.d/*.conf; do
            [[ -f "$f" ]] || continue
            [[ "$f" = "$dropin_file" ]] && continue
            if grep -qiE '^[[:space:]]*#*[[:space:]]*PasswordAuthentication[[:space:]]+' "$f"; then
                backup_before_edit "$f"
                sshd_set_global_pw_auth "$f" "$enable"
            fi
        done
    fi

    # 语法校验通过才重启；失败时自动回滚所有改动，避免锁死 SSH
    if command -v sshd &>/dev/null && ! sshd -t 2>/dev/null; then
        log_error "sshd 配置校验失败，已自动回滚修改，未重启服务"
        rollback_sshd_changes
        return 1
    fi
    rm -rf "$bak_dir"

    if service_exists ssh; then
        manage_service restart ssh
    elif service_exists sshd; then
        manage_service restart sshd
    else
        log_warn "未找到 ssh 服务单元，配置将在服务重启/开机后生效"
        return 0
    fi

    log_info "SSH 密码认证已${label} (当前生效: $(get_sshd_password_auth))"
}

# ── 切换密码认证 (按当前生效状态取反) ──
ssh_password_auth_toggle() {
    if [[ "$(get_sshd_password_auth)" = "yes" ]]; then
        log_step "关闭密码认证"
        if ! grep -q . "$HOME/.ssh/authorized_keys" 2>/dev/null; then
            log_warn "当前用户 authorized_keys 为空，关闭后可能无法再 SSH 登录!"
            if ! confirm "确认仍要关闭密码认证?" "n"; then
                log_info "已取消"
                return 0
            fi
        fi
        set_sshd_password_auth "no"
    else
        log_step "启用密码认证"
        set_sshd_password_auth "yes"
    fi
}
