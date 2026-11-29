# ── 卸载 Docker ──
uninstall_docker() {
    log_info "卸载 Docker..."

    manage_service stop docker
    manage_service disable docker

    if command -v apt &>/dev/null; then
        apt remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
        apt autoremove -y 2>/dev/null || true
    elif command -v dnf &>/dev/null; then
        dnf remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
    elif command -v yum &>/dev/null; then
        yum remove -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin 2>/dev/null || true
    elif command -v apk &>/dev/null; then
        apk del docker docker-cli-compose containerd 2>/dev/null || true
    fi

    rm -rf /var/lib/docker /var/lib/containerd /etc/docker 2>/dev/null
    log_info "Docker 已卸载"
}

# =============================================================================
# 9. 安装 Docker
# =============================================================================
install_docker() {
    local mode="${1:-interactive}"
    [[ "$mode" != "auto" ]] && clear 2>/dev/null || true
    log_step "安装 Docker"

    if command -v docker &>/dev/null; then
        log_info "Docker 已安装: $(docker --version 2>/dev/null)"
        if [[ "$mode" = "auto" ]]; then
            log_info "自动模式跳过重复安装 Docker"
            return 0
        fi
        if confirm "Docker 已存在，是否重新安装?" "n"; then
            uninstall_docker
        else
            return 0
        fi
    fi

    install_pkg curl

    local docker_choice=1
    if [[ "$mode" != "auto" ]]; then
        echo -e "\n${MAGENTA}请选择 Docker 安装方式:${NC}"
        echo -e "  ${CYAN}[1]${NC} 系统存储库安装 (官方推荐)"
        echo -e "  ${CYAN}[2]${NC} 官方脚本 (get.docker.com)"
        echo -e "  ${CYAN}[3]${NC} linuxmirrors 一键脚本"
        echo -e "  ${RED}[0]${NC} 返回"
        while true; do
            read -rp "$(echo -e "${BOLD}请选择 (0-3)${NC} [${CYAN}1${NC}]: ")" docker_choice
            docker_choice=${docker_choice:-1}
            [[ "$docker_choice" =~ ^[0-3]$ ]] && break
            log_warn "请输入 0-3"
        done

        [[ "$docker_choice" == "0" ]] && return 0
    fi

    # Alpine: get.docker.com 与 linuxmirrors 均不支持, 自动回落 apk 系统仓库
    if command -v apk &>/dev/null && [[ "$docker_choice" != "1" ]]; then
        log_warn "该安装方式不支持 Alpine, 已自动改用系统存储库 (apk) 安装"
        docker_choice=1
    fi

    detect_country

    if [[ "$docker_choice" = "1" ]]; then
        install_docker_repo || return 1
    elif [[ "$docker_choice" = "2" ]]; then
        log_info "使用 Docker 官方脚本安装..."
        if [[ "$COUNTRY_CACHE" = "CN" ]]; then
            curl -fsSL https://get.docker.com | sh -s -- --mirror Aliyun
        else
            curl -fsSL https://get.docker.com | sh
        fi
    else
        log_info "使用 linuxmirrors 脚本安装..."
        if [[ "$COUNTRY_CACHE" = "CN" ]]; then
            bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) \
                --source mirrors.huaweicloud.com/docker-ce \
                --source-registry docker.1ms.run \
                --protocol https \
                --use-intranet-source false \
                --install-latest true \
                --close-firewall false \
                --ignore-backup-tips
        else
            bash <(curl -fsSL https://linuxmirrors.cn/docker.sh) \
                --source download.docker.com \
                --source-registry registry.hub.docker.com \
                --protocol https \
                --use-intranet-source false \
                --install-latest true \
                --close-firewall false \
                --ignore-backup-tips
        fi
    fi

    if ! command -v docker &>/dev/null; then
        log_error "Docker 安装未成功，请检查上方错误信息"
        return 1
    fi

    # ── 配置 daemon.json（linuxmirrors 已自带配置，不盲目覆盖） ──
    if [[ "$docker_choice" = "3" ]]; then
        if confirm "linuxmirrors 已配置 Docker 镜像源，是否仍使用脚本默认模板覆盖 daemon.json?" "n"; then
            log_info "配置 Docker daemon..."
            configure_docker_daemon
        else
            log_info "保留 linuxmirrors 生成的 daemon.json"
        fi
    else
        log_info "配置 Docker daemon..."
        configure_docker_daemon
    fi

    log_info "Docker 状态: $(manage_service status docker && echo 'started' || echo 'inactive')"
    docker --version 2>/dev/null || true
    docker compose version 2>/dev/null || true
}

# ── 系统存储库安装 Docker（官方推荐方式，支持 Debian/Ubuntu/CentOS/RHEL/Fedora） ──
install_docker_repo() {
    log_info "使用系统存储库安装 Docker..."

    # ── 卸载冲突软件包 ──
    local pkg
    if command -v apt &>/dev/null; then
        for pkg in docker.io docker-doc docker-compose docker-compose-v2 podman-docker containerd runc; do
            apt remove -y "$pkg" 2>/dev/null || true
        done
    elif command -v dnf &>/dev/null; then
        dnf remove -y docker docker-client docker-client-latest docker-common \
            docker-latest docker-latest-logrotate docker-logrotate docker-engine \
            podman runc 2>/dev/null || true
    elif command -v yum &>/dev/null; then
        yum remove -y docker docker-client docker-client-latest docker-common \
            docker-latest docker-latest-logrotate docker-logrotate docker-engine \
            podman runc 2>/dev/null || true
    fi

    install_pkg ca-certificates curl
    detect_country

    local docker_host="https://download.docker.com"
    [[ "$COUNTRY_CACHE" = "CN" ]] && docker_host="https://mirrors.aliyun.com/docker-ce"

    if command -v apt &>/dev/null; then
        # ── Debian/Ubuntu ──
        local docker_os="$ID"
        case "$ID" in
            linuxmint|pop|elementary|zorin) docker_os="ubuntu" ;;
            raspbian|kali)                  docker_os="debian" ;;
        esac
        log_info "添加 Docker GPG 密钥..."
        install -m 0755 -d /etc/apt/keyrings
        local gpg_url="${docker_host}/linux/${docker_os}/gpg"
        curl -fsSL "$gpg_url" -o /etc/apt/keyrings/docker.asc 2>/dev/null || {
            curl -fsSL "https://download.docker.com/linux/${docker_os}/gpg" -o /etc/apt/keyrings/docker.asc
        }
        chmod a+r /etc/apt/keyrings/docker.asc

        log_info "添加 Docker APT 源..."
        local codename
        codename=$( (. /etc/os-release && echo "${VERSION_CODENAME:-}") 2>/dev/null || echo "")
        if [[ "$ID" = "kali" ]] || [[ "$codename" = "kali-rolling" ]]; then
            codename="bookworm"
            log_info "Kali Linux 使用 Debian (${codename}) Docker 存储库"
        fi
        echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.asc] ${docker_host}/linux/${docker_os} ${codename} stable" \
            > /etc/apt/sources.list.d/docker.list
        apt update -y && APT_UPDATED=1
        apt install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    elif command -v dnf &>/dev/null; then
        # ── Fedora / CentOS 8+ / RHEL 8+ ──
        dnf install -y dnf-plugins-core
        local docker_distro="fedora"
        case "$ID" in
            centos|rhel|almalinux|rocky|ol|amzn) docker_distro="centos" ;;
        esac
        dnf config-manager --add-repo "${docker_host}/linux/${docker_distro}/docker-ce.repo"
        sed -i "s|https://download.docker.com|${docker_host}|g" /etc/yum.repos.d/docker-ce.repo 2>/dev/null || true
        dnf install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    elif command -v yum &>/dev/null; then
        # ── CentOS 7 / RHEL 7 ──
        yum install -y yum-utils
        yum-config-manager --add-repo "${docker_host}/linux/centos/docker-ce.repo"
        sed -i "s|https://download.docker.com|${docker_host}|g" /etc/yum.repos.d/docker-ce.repo 2>/dev/null || true
        yum install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

    elif command -v apk &>/dev/null; then
        # ── Alpine ──
        log_info "启用 Alpine community 仓库..."
        sed -i 's|^#\(.*/community\)$|\1|' /etc/apk/repositories 2>/dev/null || true
        apk update
        # 确保 OpenRC 已安装
        if ! command -v rc-service &>/dev/null; then
            log_info "安装 OpenRC..."
            apk add --no-cache openrc
        fi
        apk add --no-cache docker docker-cli-compose
        manage_service enable docker
        manage_service start docker
    else
        log_error "不支持的包管理器，请选择其他安装方式"
        return 1
    fi
}

# ── 重启 Docker (兼容 systemd / OpenRC) ──
docker_restart() {
    manage_service restart docker
}

# ── 配置 Docker daemon.json（镜像加速 + 日志驱动） ──
configure_docker_daemon() {
    detect_country
    mkdir -p /etc/docker
    # 覆盖前备份既有配置 (已有 .bak 则跳过，保留最初原版)
    if [[ -f /etc/docker/daemon.json ]] && [[ ! -f /etc/docker/daemon.json.bak ]]; then
        cp -a /etc/docker/daemon.json /etc/docker/daemon.json.bak
        log_info "已备份: /etc/docker/daemon.json → daemon.json.bak"
    fi
    if [[ "$COUNTRY_CACHE" = "CN" ]]; then
        cat > /etc/docker/daemon.json <<'DOCKEREOF'
{
  "registry-mirrors": [
    "https://docker.1ms.run",
    "https://docker.m.ixdev.cn",
    "https://hub.rat.dev",
    "https://dockerproxy.net",
    "https://docker.m.daocloud.io",
    "https://docker.kejilion.pro",
    "https://hub.1panel.dev",
    "https://dockerproxy.cool",
    "https://docker.apiba.cn",
    "https://proxy.vvvv.ee"
  ],
  "ipv6": false,
  "fixed-cidr-v6": "2001:db8:1::/64",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "2m",
    "max-file": "3"
  }
}
DOCKEREOF
        log_info "已配置国内 Docker 镜像加速 + IPv6(禁用) + 日志驱动"
    else
        cat > /etc/docker/daemon.json <<'DOCKEREOF'
{
  "ipv6": false,
  "fixed-cidr-v6": "2001:db8:1::/64",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "2m",
    "max-file": "3"
  }
}
DOCKEREOF
        log_info "已配置 Docker IPv6(禁用) + 日志驱动"
    fi
    docker_restart
}

# ── 更换 Docker 镜像源（调用 linuxmirrors 脚本） ──
docker_change_mirror() {
    log_step "更换 Docker 源"
    log_info "正在调用 linuxmirrors 一键换源脚本..."
    bash <(curl -sSL https://linuxmirrors.cn/docker.sh) || true
    docker_restart
    log_info "Docker 源更换完成"
}

# ── 编辑 daemon.json ──
docker_edit_daemon() {
    log_step "编辑 daemon.json"
    if edit_config_file "/etc/docker/daemon.json" "{}"; then
        log_info "配置已保存，重启 Docker..."
        docker_restart
        log_info "Docker 已重启"
    fi
}

# ── 开启 Docker IPv6 ──
docker_ipv6_on() {
    log_step "开启 Docker IPv6 访问"

    # 确保 jq 已安装
    install_pkg jq || {
        log_error "无法安装 jq，请手动安装后重试"
        return 1
    }

    local CONFIG_FILE="/etc/docker/daemon.json"
    mkdir -p /etc/docker

    # 如果配置文件不存在，创建默认配置
    if [[ ! -f "$CONFIG_FILE" ]]; then
        cat > "$CONFIG_FILE" <<'EOF'
{
  "ipv6": true,
  "fixed-cidr-v6": "2001:db8:1::/64",
  "log-driver": "json-file",
  "log-opts": {
    "max-size": "2m",
    "max-file": "3"
  }
}
EOF
        log_info "已创建 daemon.json 并开启 IPv6"
        docker_restart
        return 0
    fi

    # 检查当前是否已开启 IPv6
    local current_ipv6
    current_ipv6=$(jq -r '.ipv6 // false' "$CONFIG_FILE" 2>/dev/null)
    if [[ "$current_ipv6" == "true" ]]; then
        log_info "Docker IPv6 已经开启，无需重复操作"
        return 0
    fi

    # 使用 jq 更新配置
    local tmp_file
    tmp_file=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
    register_temp "$tmp_file"
    jq '. + {"ipv6": true, "fixed-cidr-v6": "2001:db8:1::/64"}' "$CONFIG_FILE" > "$tmp_file" 2>/dev/null
    if [[ -s "$tmp_file" ]]; then
        mv "$tmp_file" "$CONFIG_FILE"
        log_info "已开启 Docker IPv6"
    else
        rm -f "$tmp_file"
        log_warn "jq 处理失败"
        return 1
    fi

    docker_restart
    log_info "Docker 已重启，IPv6 已开启"
}

# ── 关闭 Docker IPv6 ──
docker_ipv6_off() {
    log_step "关闭 Docker IPv6 访问"

    # 确保 jq 已安装
    install_pkg jq || {
        log_error "无法安装 jq，请手动安装后重试"
        return 1
    }

    local CONFIG_FILE="/etc/docker/daemon.json"

    if [[ ! -f "$CONFIG_FILE" ]]; then
        log_info "配置文件不存在，无需操作"
        return 0
    fi

    local current_ipv6
    current_ipv6=$(jq -r '.ipv6 // false' "$CONFIG_FILE" 2>/dev/null)
    if [[ "$current_ipv6" != "true" ]]; then
        log_info "Docker IPv6 已经关闭，无需重复操作"
        return 0
    fi

    local tmp_file
    tmp_file=$(mktemp) || { log_error "创建临时文件失败"; return 1; }
    register_temp "$tmp_file"
    jq '.ipv6 = false' "$CONFIG_FILE" > "$tmp_file" 2>/dev/null
    if [[ -s "$tmp_file" ]]; then
        mv "$tmp_file" "$CONFIG_FILE"
        log_info "已关闭 Docker IPv6"
    else
        rm -f "$tmp_file"
        log_warn "jq 处理失败"
        return 1
    fi

    docker_restart
    log_info "Docker 已重启，IPv6 已关闭"
}

# =============================================================================
# 13. Docker 管理
# =============================================================================
# ── 检测 Docker 守护进程是否在运行 ──
docker_daemon_running() {
    docker info &>/dev/null && return 0 || return 1
}

docker_manage() {
    if ! command -v docker &>/dev/null; then
        log_warn "Docker 未安装"
        if confirm "是否现在安装 Docker?" "y"; then
            install_docker
            if ! command -v docker &>/dev/null; then
                echo ""
                read -rp "按回车返回..."
                return 0
            fi
            echo ""
            read -rp "按回车继续..."
        else
            return 0
        fi
    fi

    # 检查守护进程状态
    if ! docker_daemon_running; then
        log_warn "Docker 守护进程未运行，部分功能不可用"
        if confirm "是否尝试启动 Docker?" "y"; then
            docker_restart
            sleep 2
            if ! docker_daemon_running; then
                log_error "Docker 启动失败，请检查 systemctl status docker"
                read -rp "按回车返回..."
                return 0
            fi
            log_info "Docker 已启动"
        fi
    fi

    while true; do
        local c_count i_count n_count v_count
        c_count=$(docker ps -a -q 2>/dev/null | wc -l)
        i_count=$(docker images -q 2>/dev/null | wc -l)
        n_count=$(docker network ls -q 2>/dev/null | wc -l)
        v_count=$(docker volume ls -q 2>/dev/null | wc -l)

        menu_header "Docker 管理"
        echo -e "  容器:${c_count}  镜像:${i_count}  网络:${n_count}  卷:${v_count}"
        echo ""
        echo -e "  ${GREEN}[1]${NC} 容器列表"
        echo -e "  ${GREEN}[2]${NC} 镜像列表"
        echo -e "  ${GREEN}[3]${NC} 容器操作"
        echo -e "  ${GREEN}[4]${NC} 镜像操作"
        echo -e "  ${GREEN}[5]${NC} 全局状态"
        echo -e "  ${GREEN}[6]${NC} 清理无用资源"
        echo -e "  ${RED}[7]${NC} 卸载 Docker"
        echo -e "  ${GREEN}[8]${NC} 更换Docker源"
        echo -e "  ${GREEN}[9]${NC} 编辑daemon.json"
        echo -e "  ${GREEN}[10]${NC} 开启IPv6访问"
        echo -e "  ${GREEN}[11]${NC} 关闭IPv6访问"
        menu_footer
        local sub
        prompt_choice sub

        case $sub in
            1)
                echo ""
                docker ps -a --format "table {{.Names}}\t{{.Status}}\t{{.Ports}}" 2>/dev/null
                ;;
            2)
                echo ""
                docker images 2>/dev/null
                ;;
            3)
                echo ""
                local cname op
                read -rp "输入容器名: " cname
                [[ -z "$cname" ]] && continue
                echo -e "  ${GREEN}s${NC}tart  ${RED}x${NC} stop  ${CYAN}r${NC}estart  ${YELLOW}l${NC}ogs  ${MAGENTA}e${NC}xec  ${RED}rm${NC} remove"
                read -rp "操作: " op
                case $op in
                    s) docker start "$cname" 2>/dev/null || true ;;
                    x) docker stop "$cname" 2>/dev/null || true ;;
                    r) docker restart "$cname" 2>/dev/null || true ;;
                    l) docker logs --tail 50 "$cname" 2>/dev/null || true ;;
                    e) docker exec -it "$cname" /bin/sh 2>/dev/null || docker exec -it "$cname" /bin/bash 2>/dev/null || true ;;
                    rm) docker rm -f "$cname" 2>/dev/null || true ;;
                esac
                ;;
            4)
                echo ""
                local iname op
                read -rp "输入镜像名: " iname
                [[ -z "$iname" ]] && continue
                echo -e "  ${RED}rm${NC} 删除  ${YELLOW}p${NC}ull 拉取"
                read -rp "操作: " op
                case $op in
                    rm) docker rmi "$iname" 2>/dev/null || true ;;
                    p) docker pull "$iname" 2>/dev/null || true ;;
                esac
                ;;
            5)
                echo ""
                docker version 2>/dev/null || true
                echo ""
                docker info --format "容器: {{.Containers}}  镜像: {{.Images}}  CPU: {{.NCPU}}  内存: {{.MemTotal}}" 2>/dev/null || true
                echo ""
                docker network ls 2>/dev/null || true
                echo ""
                docker volume ls 2>/dev/null || true
                ;;
            6)
                echo ""
                log_info "清理无用容器..."
                docker container prune -f 2>/dev/null || true
                log_info "清理无用镜像..."
                docker image prune -f 2>/dev/null || true
                log_info "清理无用网络..."
                docker network prune -f 2>/dev/null || true
                log_info "清理未使用卷..."
                docker volume prune -f 2>/dev/null || true
                log_info "清理完成!"
                ;;
            7)
                echo ""
                if confirm "确认卸载 Docker? (不可逆)" "n"; then
                    uninstall_docker
                    echo ""
                    read -rp "按回车继续..."
                    return 0
                fi
                ;;
            8) docker_change_mirror ;;
            9) docker_edit_daemon ;;
            10) docker_ipv6_on ;;
            11) docker_ipv6_off ;;
            0) break ;;
            *) log_warn "无效选项，请输入 0-11" ;;
        esac
        pause_enter
    done
}
