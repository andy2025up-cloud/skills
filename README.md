# Skills for Claude Code & Hermes Agent

每个子目录是一个可安装的 skill，**同时支持** [Claude Code](https://www.anthropic.com/claude-code) 和 [Hermes Agent](https://hermes-agent.nousresearch.com/)。

## 目录结构

```
<skill-name>/
  SKILL.md         ← skill 定义（含 YAML frontmatter，两种 agent 都能读）
  loghub-cli.sh    ← 附带的 CLI 工具（如有）
  install.sh       ← 安装脚本，支持 --target=claude|hermes
```

## 安装方式

### Claude Code（默认）

对 Claude 说：

> 帮我安装这个 skill，地址：https://github.com/andy2025up-cloud/skills.git

Claude 会自动 clone 并运行对应目录的 `install.sh`，装到 `~/.claude/skills/`。

也可以手动安装：

```bash
git clone https://github.com/andy2025up-cloud/skills.git /tmp/claude-skills
bash /tmp/claude-skills/<skill-name>/install.sh
# 或显式：
bash /tmp/claude-skills/<skill-name>/install.sh --target=claude
```

安装完成后重启 Claude Code 即可使用。

### Hermes Agent

```bash
git clone https://github.com/andy2025up-cloud/skills.git /tmp/hermes-skills
bash /tmp/hermes-skills/<skill-name>/install.sh --target=hermes
```

skill 会装到 `~/.hermes/skills/devops/<skill-name>/`，下次 Hermes Agent 加载时自动识别。

或者直接对 Hermes Agent 说：

> 帮我安装这个 skill，地址：https://github.com/andy2025up-cloud/skills.git

Hermes 会自动选择 `--target=hermes`。

## 可用 Skills

| Skill | 说明 |
|-------|------|
| [get-job-logs](./get-job-logs/) | 获取调度任务的完整日志包（YARN + Spark + 调度日志） |

## 兼容性说明

- **SKILL.md 含 YAML frontmatter** — Hermes Agent 必需，Claude Code 会安全忽略
- **loghub-cli.sh 已兼容老版本 curl**（≥7.18，包括 CentOS 7 默认的 7.29.0），不再依赖 `--data-raw`
- **install.sh 默认装到 Claude Code 路径**，加 `--target=hermes` 切换到 Hermes
