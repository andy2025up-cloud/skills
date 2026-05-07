# Skills for Claude Code

每个子目录是一个可安装的 Claude Code skill。

## 目录结构

```
<skill-name>/
  SKILL.md         ← skill 定义（Claude Code 读取）
  loghub-cli.sh    ← 附带的 CLI 工具（如有）
  install.sh       ← 安装脚本
```

## 安装方式

对 Claude 说：

> 帮我安装这个 skill，地址：https://github.com/andy2025up-cloud/skills.git

Claude 会自动 clone 并列出可用的 skill，选择后运行对应目录的 `install.sh`。

也可以手动安装单个 skill：

```bash
git clone https://github.com/andy2025up-cloud/skills.git /tmp/claude-skills
bash /tmp/claude-skills/<skill-name>/install.sh
```

安装完成后重启 Claude Code 即可使用。

## 可用 Skills

| Skill | 说明 |
|-------|------|
| [get-job-logs](./get-job-logs/) | 获取调度任务的完整日志包（YARN + Spark + 调度日志） |
