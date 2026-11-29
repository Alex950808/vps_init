#!/bin/bash
# =============================================================================
# 将 vps_init/lib/*.sh 与 vps_init/modules/*.sh 合并打包为单文件 init.sh
# 用法: bash vps_init/build.sh [输出路径，默认 vps_init/build/init.sh]
# =============================================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT_FILE="${1:-${SCRIPT_DIR}/build/init.sh}"
TMP_FILE="$(mktemp)"
trap 'rm -f "$TMP_FILE"' EXIT

export LC_ALL=C

parts=()
for f in "${SCRIPT_DIR}"/lib/*.sh "${SCRIPT_DIR}"/modules/*.sh; do
    [[ -f "$f" ]] || continue
    parts+=("$f")
done

if [[ ${#parts[@]} -eq 0 ]]; then
    echo "[ERROR] 未找到任何模块文件" >&2
    exit 1
fi

echo "正在校验并打包 ${#parts[@]} 个模块..."

first=true
for f in "${parts[@]}"; do
    # 逐模块校验 Bash 语法
    bash -n "$f"

    rel="${f#"${SCRIPT_DIR}/"}"
    lines=$(wc -l < "$f" | tr -d ' ')
    printf '  + %-28s (%4s lines)\n' "$rel" "$lines"

    if $first; then
        first=false
        # 保留首文件 shebang，并在第 2 行插入构建标识注释
        awk '
            NR == 1 {
                sub(/\r$/, "")
                print
                print "# [AUTO-GENERATED] 由 vps_init/build.sh 合并构建，请修改 vps_init/lib/ 或 vps_init/modules/ 下的源文件"
                next
            }
            { sub(/\r$/, ""); print }
        ' "$f" >> "$TMP_FILE"
    else
        printf '\n' >> "$TMP_FILE"
        # 去除非首文件中可能误写的 shebang 及 CRLF
        awk '
            NR == 1 && /^#!/ { next }
            { sub(/\r$/, ""); print }
        ' "$f" >> "$TMP_FILE"
    fi
done

# 校验合并后的单文件语法
bash -n "$TMP_FILE"

mkdir -p "$(dirname "$OUT_FILE")"
mv -f "$TMP_FILE" "$OUT_FILE"
chmod +x "$OUT_FILE" 2>/dev/null || true

total_lines=$(wc -l < "$OUT_FILE" | tr -d ' ')
total_bytes=$(wc -c < "$OUT_FILE" | tr -d ' ')
echo "打包完成: ${OUT_FILE} (${total_lines} lines, ${total_bytes} bytes, LF)"
