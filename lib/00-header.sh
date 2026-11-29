#!/bin/bash
# =============================================================================
# VPS 初始化配置脚本 (交互式)
# 功能：Swap / BBR / 智能内核调优 / 时区 / Docker管理 / 服务清理 / 系统信息
#       软件源更换 (CentOS/Debian/Ubuntu/Alpine, 兼容 deb822) / 重装系统
# 特性：带宽自动探测 / BDP 自适应缓冲 / 文件句柄优化
#       Docker源更换 / daemon.json编辑 / IPv6开关 / 镜像加速
#       IP信息(IPv4/6/运营商/归属地) / CPU/内存/磁盘/网络流量
# 适用：Debian 10+ / Ubuntu 18.04+ / CentOS 7+
# 用法：chmod +x init.sh && sudo ./init.sh
# =============================================================================

# ----------------------------- 颜色输出 --------------------------------------
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'; BLUE='\033[0;34m'
CYAN='\033[0;36m'; MAGENTA='\033[0;35m'; BOLD='\033[1m'; NC='\033[0m'

log_info()  { echo -e "${GREEN}[INFO]${NC}  $1"; }
log_warn()  { echo -e "${YELLOW}[WARN]${NC}  $1"; }
log_error() { echo -e "${RED}[ERROR]${NC} $1"; }
log_step()  { echo -e "\n${CYAN}>>> $1 <<<${NC}"; }

# ----------------------------- 帮助信息 --------------------------------------
show_usage() {
    cat <<'USAGE_EOF'
用法: sudo ./init.sh [选项...]

无参数运行时进入交互式管理面板；传入以下选项可非交互顺序执行：
  -h, --help                 显示此帮助信息
      --info                 查看系统详情
      --tz <时区>            设置时区 (如 Asia/Shanghai)
      --update               更新系统软件包
      --tools                安装常用工具
      --bbr                  开启 BBR 拥塞控制
      --bbr-off              关闭 BBR 拥塞控制
      --swap <MB> [swp]      创建/重建 Swap (默认 swappiness=60)
      --optimize             执行内核与文件句柄优化 (支持环境变量 BW_MBPS / RTT_MS)
      --kernel-status        查看当前内核参数
      --docker               自动安装并配置 Docker
      --cleanup-services     停止并禁用不必要服务
      --clean                清理系统垃圾与日志
      --auto                 执行一键自动优化流程

示例:
  sudo ./init.sh
  sudo ./init.sh --tz Asia/Shanghai --bbr --tools
  BW_MBPS=1000 RTT_MS=120 sudo ./init.sh --optimize
USAGE_EOF
}

case "${1:-}" in
    -h|--help) show_usage; exit 0 ;;
esac

# ----------------------------- 权限检查 --------------------------------------
if [[ $EUID -ne 0 ]]; then
    log_error "请使用 root 或 sudo 运行此脚本"
    exit 1
fi

# ----------------------------- 临时文件清理 ----------------------------------
TEMP_ITEMS=()
cleanup_temp_items() {
    local item
    for item in "${TEMP_ITEMS[@]}"; do
        [[ -n "$item" && -e "$item" ]] && rm -rf "$item" 2>/dev/null || true
    done
    TEMP_ITEMS=()
}
trap cleanup_temp_items EXIT INT TERM

register_temp() {
    [[ -n "${1:-}" ]] && TEMP_ITEMS+=("$1")
}

# ----------------------------- 系统检测 --------------------------------------
OS=""
if [[ -f /etc/os-release ]]; then
    . /etc/os-release
    OS=$ID
elif [[ -f /etc/redhat-release ]]; then
    OS="centos"
fi
