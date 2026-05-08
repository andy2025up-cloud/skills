#!/bin/bash
# 安装 get-job-logs skill 到 Claude Code 或 Hermes Agent，并初始化 ~/.loghub/ 配置
#
# 用法：
#   bash install.sh                 # 默认安装到 Claude Code
#   bash install.sh --target=claude  # 同上
#   bash install.sh --target=hermes  # 安装到 Hermes Agent
#
# Claude Code: 装到 ~/.claude/skills/get-job-logs/
# Hermes Agent: 装到 ~/.hermes/skills/devops/get-job-logs/（带 devops/ 分类）

set -euo pipefail

TARGET="claude"
for arg in "$@"; do
    case "$arg" in
        --target=claude) TARGET="claude" ;;
        --target=hermes) TARGET="hermes" ;;
        --target=*)
            echo "❌ 未知的 --target 值: ${arg#--target=}（支持: claude, hermes）" >&2
            exit 1
            ;;
        -h|--help)
            sed -n '2,/^$/p' "$0" | sed 's/^# \?//'
            exit 0
            ;;
    esac
done

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

case "$TARGET" in
    claude)
        SKILL_DIR="$HOME/.claude/skills/get-job-logs"
        ;;
    hermes)
        SKILL_DIR="$HOME/.hermes/skills/devops/get-job-logs"
        ;;
esac

LOGHUB_HOME="$HOME/.loghub"
CONFIG="$LOGHUB_HOME/config.yml"

# ── 1. 安装 skill 文件 ──────────────────────────────────────────
mkdir -p "$SKILL_DIR"
cp "$SCRIPT_DIR/SKILL.md"      "$SKILL_DIR/SKILL.md"
cp "$SCRIPT_DIR/loghub-cli.sh" "$SKILL_DIR/loghub-cli.sh"
chmod 755 "$SKILL_DIR/loghub-cli.sh"
echo "✅ Skill 已安装到 $TARGET：$SKILL_DIR"

# ── 2. 初始化 ~/.loghub/ ────────────────────────────────────────
mkdir -p "$LOGHUB_HOME"
chmod 700 "$LOGHUB_HOME"
cp "$SCRIPT_DIR/loghub-cli.sh" "$LOGHUB_HOME/loghub-cli.sh"
chmod 755 "$LOGHUB_HOME/loghub-cli.sh"
echo "✅ CLI 已复制：$LOGHUB_HOME/loghub-cli.sh"

# ── 3. 创建下载目录（仅在 hermes 模式下；claude 模式保持原行为）──
if [[ "$TARGET" == "hermes" ]]; then
    mkdir -p "$HOME/loghub/downloads"
    echo "✅ 下载目录已就绪：$HOME/loghub/downloads/（zip 永久保存，7天后自动清理）"
fi

# ── 4. 配置 config.yml ──────────────────────────────────────────
echo ""
if [[ -f "$CONFIG" ]]; then
    echo "ℹ️  config.yml 已存在，跳过（如需修改请说\"帮我更新loghub配置\"）"
else
    echo "请填写 loghub 服务配置："
    echo ""
    read -rp  "  服务地址（如 https://workflowloghub.leyuansu.com）: " cfg_url
    read -rp  "  caller ID（用户名，从 loghub 团队获取）: "              cfg_caller
    read -rsp "  secret（64位hex，输入不回显）: "                         cfg_secret
    echo ""

    cat > "$CONFIG" <<EOF
url: "$cfg_url"
caller: "$cfg_caller"
secret: "$cfg_secret"
EOF
    chmod 600 "$CONFIG"
    echo ""
    echo "✅ 配置已保存：$CONFIG"
fi

echo ""
case "$TARGET" in
    claude)
        echo "安装完成！重启 Claude Code 后，直接说\"帮我拿 xxx 任务的日志\"即可。"
        ;;
    hermes)
        echo "安装完成！在 Hermes Agent 里直接说\"帮我拿 xxx 任务的日志\"即可。"
        ;;
esac
