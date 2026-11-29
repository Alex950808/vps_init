# =============================================================================
# 18. 软件源更换 (CentOS / Debian / Ubuntu / Alpine)
# 兼容传统 sources.list 和 deb822 (.sources) 格式
# =============================================================================

# 镜像源列表（域名 + 中文标签）
MIRROR_HOSTS=(
    "mirrors.aliyun.com"
    "mirrors.tuna.tsinghua.edu.cn"
    "mirrors.ustc.edu.cn"
    "mirrors.tencent.com"
    "mirrors.huaweicloud.com"
    "mirrors.163.com"
    "mirrors.volces.com"
    "mirror.sjtu.edu.cn"
    "mirrors.nju.edu.cn"
)

MIRROR_LABELS=(
    "阿里云"
    "清华"
    "中科大"
    "腾讯云"
    "华为云"
    "网易"
    "火山引擎"
    "上海交大"
    "南京大学"
)

backup_sources() {
    local timestamp
    timestamp=$(date +%Y%m%d_%H%M%S)
    local backup_dir="/etc/repo-backup-${timestamp}"
    mkdir -p "$backup_dir"
    case "$1" in
        centos)
            if ls /etc/yum.repos.d/*.repo &>/dev/null 2>&1; then
                cp -a /etc/yum.repos.d/*.repo "$backup_dir/" 2>/dev/null || true
            fi ;;
        debian|ubuntu)
            [[ -f /etc/apt/sources.list ]] && cp -a /etc/apt/sources.list "$backup_dir/"
            if ls /etc/apt/sources.list.d/*.sources &>/dev/null 2>&1; then
                cp -a /etc/apt/sources.list.d/*.sources "$backup_dir/" 2>/dev/null || true
            fi
            if ls /etc/apt/sources.list.d/*.list &>/dev/null 2>&1; then
                cp -a /etc/apt/sources.list.d/*.list "$backup_dir/" 2>/dev/null || true
            fi
            if [[ -d /etc/apt/mirrors ]]; then
                cp -a /etc/apt/mirrors "$backup_dir/mirrors" 2>/dev/null || true
            fi ;;
        alpine)
            [[ -f /etc/apk/repositories ]] && cp -a /etc/apk/repositories "$backup_dir/" ;;
    esac
    log_info "原始源文件已备份到 $backup_dir"
}

is_deb822() {
    local os=$1
    # 检查当前 OS 对应的 .sources 文件是否有实质内容（排除 docker.sources 等第三方仓库）
    local src_file="/etc/apt/sources.list.d/${os}.sources"
    [[ -f "$src_file" ]] && grep -qE '^Types:' "$src_file" 2>/dev/null && return 0
    return 1
}

change_centos_mirror_func() {
    local mirror=$1
    log_info "正在更换 CentOS 软件源为: $mirror"
    backup_sources "centos"

    # Stream 与 classic 分流; classic 6/7/8 已 EOL, vault 目录只认完整版本号
    local is_stream=false vault_ver=""
    if grep -qi "CentOS Stream" /etc/os-release 2>/dev/null; then
        is_stream=true
    else
        case "$(. /etc/os-release 2>/dev/null && echo "${VERSION_ID%%.*}")" in
            6) vault_ver="6.10" ;;
            7) vault_ver="7.9.2009" ;;
            8) vault_ver="8.5.2111" ;;
        esac
    fi

    local repo_file
    for repo_file in /etc/yum.repos.d/CentOS-*.repo /etc/yum.repos.d/centos*.repo; do
        [[ -f "$repo_file" ]] || continue
        sed -i "s|^mirrorlist=|#mirrorlist=|g" "$repo_file"
        sed -i "s|^metalink=|#metalink=|g" "$repo_file"
        # 启用被注释的 baseurl (官方 repo 默认只留 mirrorlist)
        sed -i "s|^[[:space:]]*#*[[:space:]]*baseurl=|baseurl=|g" "$repo_file"
        if [[ "$is_stream" = "true" ]]; then
            # 兼容首次替换 (官方域名) 与二次换源 (任意已替换镜像域名)
            sed -i -E "s@https?://[^/[:space:]]+/centos-stream@https://${mirror}/centos-stream@g" "$repo_file"
            sed -i -E "s@https?://mirror\.stream\.centos\.org@https://${mirror}/centos-stream@g" "$repo_file"
        else
            sed -i -E "s@https?://[^/[:space:]]+/centos-vault@https://${mirror}/centos-vault@g" "$repo_file"
            sed -i -E "s@https?://(vault|mirror)\.centos\.org@https://${mirror}/centos-vault@g" "$repo_file"
            sed -i "s|/\$contentdir/|/|g" "$repo_file"
            [[ -n "$vault_ver" ]] && sed -i "s|\$releasever|${vault_ver}|g" "$repo_file"
        fi
    done
    if command -v dnf &>/dev/null; then
        if dnf clean all && dnf makecache; then
            log_info "CentOS 软件源更换完成"
        else
            log_error "软件源缓存刷新失败，请检查上方错误 (源地址可能 404，可从备份目录恢复)"
            return 1
        fi
    else
        if yum clean all && yum makecache; then
            log_info "CentOS 软件源更换完成"
        else
            log_error "软件源缓存刷新失败，请检查上方错误 (源地址可能 404，可从备份目录恢复)"
            return 1
        fi
    fi
}

# ── 替换 Debian 源文件中的镜像域名 (支持多次换源) ──
replace_debian_mirror_in_file() {
    local file=$1 mirror=$2
    [[ -f "$file" ]] || return 0
    sed -i -E "s@https?://[^/[:space:]]+/(debian(-security)?)([[:space:]/]|$)@https://${mirror}/\1\3@g" "$file"
    sed -i -E "s@https?://(deb|security)\.debian\.org@https://${mirror}@g" "$file"
}

# ── 替换 Ubuntu 源文件中的镜像域名 (支持 xx.archive.ubuntu.com 及多次换源) ──
replace_ubuntu_mirror_in_file() {
    local file=$1 mirror=$2
    [[ -f "$file" ]] || return 0
    sed -i -E "s@https?://[^/[:space:]]+/(ubuntu(-ports)?)([[:space:]/]|$)@https://${mirror}/\1\3@g" "$file"
    sed -i -E "s@https?://([a-z0-9-]+\.)?(archive|ports|security)\.ubuntu\.com@https://${mirror}@g" "$file"
}

change_debian_traditional() {
    local mirror=$1
    log_info "正在更换 Debian 软件源（传统格式）为: $mirror"
    replace_debian_mirror_in_file /etc/apt/sources.list "$mirror"
}

change_deb822() {
    local os=$1 mirror=$2
    log_info "检测到 deb822 格式（.sources），正在更换 ${os} 软件源为: $mirror"
    local src_file="/etc/apt/sources.list.d/${os}.sources"
    # 直接内嵌 URI 的情况
    replace_debian_mirror_in_file "$src_file" "$mirror"
    # mirror+file:// 间接引用的情况（实际地址在 /etc/apt/mirrors/ 下）
    local mirror_file
    for mirror_file in /etc/apt/mirrors/debian.list /etc/apt/mirrors/debian-security.list; do
        replace_debian_mirror_in_file "$mirror_file" "$mirror"
    done
    log_info "deb822 格式源文件已更新"
}

change_debian_mirror_func() {
    local mirror=$1
    backup_sources "debian"
    if is_deb822 "debian"; then
        change_deb822 "debian" "$mirror"
    else
        change_debian_traditional "$mirror"
    fi
    APT_UPDATED=0
    if apt update; then
        APT_UPDATED=1
        log_info "Debian 软件源更换完成"
    else
        log_error "apt update 失败，请检查网络或从备份目录恢复源文件"
        return 1
    fi
}

change_ubuntu_mirror_func() {
    local mirror=$1
    backup_sources "ubuntu"
    if is_deb822 "ubuntu"; then
        log_info "检测到 deb822 格式（.sources），正在更换 Ubuntu 软件源为: $mirror"
        local src_file="/etc/apt/sources.list.d/ubuntu.sources"
        # 直接内嵌 URI 的情况
        replace_ubuntu_mirror_in_file "$src_file" "$mirror"
        # mirror+file:// 间接引用的情况
        local mirror_file
        for mirror_file in /etc/apt/mirrors/ubuntu.list /etc/apt/mirrors/debian.list; do
            replace_ubuntu_mirror_in_file "$mirror_file" "$mirror"
        done
    else
        log_info "正在更换 Ubuntu 软件源（传统格式）为: $mirror"
        replace_ubuntu_mirror_in_file /etc/apt/sources.list "$mirror"
    fi
    APT_UPDATED=0
    if apt update; then
        APT_UPDATED=1
        log_info "Ubuntu 软件源更换完成"
    else
        log_error "apt update 失败，请检查网络或从备份目录恢复源文件"
        return 1
    fi
}

change_alpine_mirror_func() {
    local mirror=$1
    log_info "正在更换 Alpine 软件源为: $mirror"
    backup_sources "alpine"
    # 兼容首次替换 (dl-cdn.alpinelinux.org) 与多次换源 (任意已替换镜像域名)
    sed -i -E "s@https?://[^/[:space:]]+/alpine/@https://${mirror}/alpine/@g" /etc/apk/repositories
    sed -i "s@dl-cdn\.alpinelinux\.org@${mirror}@g" /etc/apk/repositories
    if apk update; then
        log_info "Alpine 软件源更换完成"
    else
        log_error "apk update 失败，请检查网络或从备份目录恢复 /etc/apk/repositories"
        return 1
    fi
}

detect_os_mirror() {
    if [[ -f /etc/os-release ]]; then
        . /etc/os-release
        case "$ID" in
            centos)     echo "centos" ;;
            debian)                                echo "debian" ;;
            ubuntu)                                echo "ubuntu" ;;
            alpine)                                echo "alpine" ;;
            *)                                     echo "" ;;
        esac
    elif [[ -f /etc/alpine-release ]]; then
        echo "alpine"
    elif [[ -f /etc/redhat-release ]]; then
        echo "centos"
    else
        echo ""
    fi
}

change_os_mirror() {
    local os_type
    os_type=$(detect_os_mirror)
    if [[ -z "$os_type" ]]; then
        log_error "不支持的操作系统，无法更换软件源"
        return 1
    fi

    while true; do
        menu_header "软件源更换"

        local i
        for i in "${!MIRROR_HOSTS[@]}"; do
            echo -e "  ${GREEN}[$((i + 1))]${NC} ${MIRROR_LABELS[$i]}"
        done
        menu_footer

        local choice
        prompt_choice choice
        case $choice in
            0) break ;;
            *)
                if [[ "$choice" =~ ^[0-9]+$ ]] && (( choice >= 1 && choice <= ${#MIRROR_HOSTS[@]} )); then
                    local mirror="${MIRROR_HOSTS[$((choice - 1))]}"
                    case "$os_type" in
                        centos) change_centos_mirror_func "$mirror" ;;
                        debian) change_debian_mirror_func "$mirror" ;;
                        ubuntu) change_ubuntu_mirror_func "$mirror" ;;
                        alpine) change_alpine_mirror_func "$mirror" ;;
                    esac
                else
                    log_warn "无效选项，请输入 0-${#MIRROR_HOSTS[@]}"
                fi
                ;;
        esac
        pause_enter
    done
}
