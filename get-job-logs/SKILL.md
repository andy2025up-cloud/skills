---
name: get-job-logs
description: 拉取调度任务的完整日志包（YARN container logs + Spark eventlog + workflow 调度日志），通过 loghub HMAC API 打包为 zip。触发：用户说"帮我拿 xxx 任务的日志"、"/get-job-logs"、要 flow_id+job_id 的日志。
---

# get-job-logs

获取指定调度任务的完整日志包（YARN 日志 + Spark 事件日志 + 调度日志），打包为 zip 文件。

## 触发方式

用户输入 `/get-job-logs` 或类似的"帮我拿 xxx 任务的日志"请求时执行此 skill。

---

## 目录约定

**CLI 与配置**统一放在 `~/.loghub/`：

```
~/.loghub/
  loghub-cli.sh   ← CLI 脚本（由 install.sh 复制，固定不变）
  config.yml      ← 服务地址和认证配置
```

CLI 路径固定为 `~/.loghub/loghub-cli.sh`，不通过配置文件指定。

**下载产物**统一放在 `~/loghub/downloads/`（注意没有点，跟 `~/.loghub/` 是两个目录）：

```
~/loghub/downloads/
  <flow_id>_<job_id>_<exec_id>/
    result.zip            ← 永久保存
    analysis_report.md    ← 分析报告（如有）
  ...
```

**清理策略**：每次成功下载后，自动清掉 7 天前没动过的子目录（`tmpwatch -m 168`）。中途想立即清理可以手动 `rm -rf ~/loghub/downloads/<某个子目录>`。

**临时解压**用 `mktemp -d /tmp/eventlog-analysis-XXXXXX`，分析完立即删（见文末附录）。

---

## 第一步：检查环境并读取配置

```bash
ls ~/.loghub/loghub-cli.sh 2>/dev/null && echo "CLI:OK" || echo "CLI:MISSING"
ls ~/.loghub/config.yml    2>/dev/null && echo "CFG:OK" || echo "CFG:MISSING"
```

**CLI:MISSING** → 停止并提示：
```
~/.loghub/loghub-cli.sh 不存在，需要先安装。
请重新从 https://github.com/andy2025up-cloud/skills.git 拉取 get-job-logs 子目录，
执行 bash install.sh，或让 Hermes 重新安装这个 skill。
```

**CFG:MISSING** → 引导用户创建配置：

```
~/.loghub/config.yml 不存在，需要先配置一下。

请提供以下信息：
- loghub 服务地址（例如 https://workflowloghub.leyuansu.com）
- caller ID（用户名，从 loghub 团队获取）
- secret（64位hex，从 loghub 团队获取）
```

收到后用 Bash 创建：

```bash
cat > ~/.loghub/config.yml <<EOF
url: "<用户提供的URL>"
caller: "<用户提供的caller>"
secret: "<用户提供的secret>"
EOF
chmod 600 ~/.loghub/config.yml
```

告知用户配置已保存，然后继续执行。

**两者都存在** → 解析配置：

```bash
eval "$(python3 - "$HOME/.loghub/config.yml" <<'PY'
import yaml, sys, shlex
c = yaml.safe_load(open(sys.argv[1]))
for k in ('url', 'caller', 'secret'):
    print(f"{k.upper()}={shlex.quote(str(c[k]))}")
PY
)"
CLI="$HOME/.loghub/loghub-cli.sh"
```

---

## 第二步：收集任务参数

如果用户已经在请求里提供了参数就直接用，否则询问：

```
请提供以下信息（均为必填）：
- flow_id（工作流ID，整数）
- job_id（任务ID，整数）
- 任务开始时间（格式：YYYY-MM-DD HH:MM:SS）
- 任务结束时间（格式：YYYY-MM-DD HH:MM:SS）
```

zip 保存路径已固定为 `~/loghub/downloads/<flow>_<job>_<exec>/result.zip`，无需用户指定。

---

## 第三步：运行 CLI（zip 持久化到 ~/loghub/downloads/）

zip 包**永久保存**到 `~/loghub/downloads/<flow_id>_<job_id>_<exec_id>/result.zip`，方便后续重看，不写入 `/tmp`。
但 exec_id 要等 CLI 跑完读 manifest 才知道，所以分两步：先下到 `<flow>_<job>__pending` 临时子目录，再按 exec_id 改名。

```bash
DL_BASE="$HOME/loghub/downloads"
mkdir -p "$DL_BASE"
PENDING="$DL_BASE/<flow_id>_<job_id>__pending"
rm -rf "$PENDING"        # 清掉同 flow_job 上次失败的 pending（如果有）
mkdir -p "$PENDING"

"$CLI" \
  --url     "$URL" \
  --caller  "$CALLER" \
  --secret  "$SECRET" \
  --timeout 600 \
  submit \
  --flow-id <flow_id> \
  --job-id  <job_id> \
  --start   "<start_time>" \
  --end     "<end_time>" \
  -o "$PENDING/result.zip"

EXIT_CODE=$?
echo "EXIT_CODE:$EXIT_CODE"
```

`--timeout 600` 是 curl 的最大等待秒数。pipeline 在服务端同步运行（ADB 查询 → YARN 日志拉取 → 打包 → 上传 OSS），对于应用数多的作业可能需要数分钟；如果确认任务很大，可以调高到 `--timeout 1200`。

**失败时**（EXIT_CODE != 0）：删掉 pending 目录然后跳到失败处理章节。
```bash
if [[ $EXIT_CODE -ne 0 ]]; then rm -rf "$PENDING"; fi
```

---

## 第四步：处理结果

### 成功（exit code 0）

CLI 成功时会输出：`ok: HTTP 200, N bytes → result.zip`

#### 4.1 读 manifest，按 exec_id 改名

zip 内部目录结构是 `<flow>_<job>_<exec>/manifest.json`，用 `unzip -l` 直接抽出 exec_id：

```bash
# 从 zip 文件名清单里读子目录前缀（格式 flow_job_exec）
SUBDIR=$(unzip -l "$PENDING/result.zip" | awk '/manifest.json/ {print $4}' | head -1 | sed 's|/manifest.json||')
EXEC_ID=$(echo "$SUBDIR" | awk -F_ '{print $3}')

# 最终保存目录：~/loghub/downloads/<flow>_<job>_<exec>/
FINAL="$DL_BASE/$SUBDIR"
rm -rf "$FINAL"   # 同 exec_id 已下过则覆盖
mv "$PENDING" "$FINAL"
echo "ZIP_PATH:$FINAL/result.zip"

# 读 manifest 展示摘要
unzip -p "$FINAL/result.zip" "$SUBDIR/manifest.json" | python3 -m json.tool
```

#### 4.2 顺手清理 7 天前的旧 zip

每次成功后清一次（用 tmpwatch，CentOS 自带 /usr/sbin/tmpwatch；168 小时 = 7 天）：

```bash
# tmpwatch -m: 按 mtime；--all/--all-types 也清目录；168 = 7 天
/usr/sbin/tmpwatch --mtime --all 168 "$DL_BASE" 2>/dev/null || true
```

`tmpwatch` 不存在的环境降级用 `find`：
```bash
find "$DL_BASE" -mindepth 1 -maxdepth 1 -type d -mtime +7 -exec rm -rf {} +
```

#### 4.3 向用户展示结构化摘要

```
✅ 日志包已生成

任务：<job_name>（flow: <flow_name>）
执行ID：<exec_id>
时间：<start_time> → <end_time>
提交用户：<submit_user>

📦 包含的日志文件：
  - workflow.log（调度日志）
  - flow.log（工作流日志）          ← 如果存在
  - application_xxx.log × N         ← YARN 容器日志
  - spark-xxx.eventlog × N          ← Spark 事件日志

⚠️ 缺失日志（如有）：
  - application_xxx 已过期（超出保留期）

💾 zip 永久保存路径：~/loghub/downloads/<flow>_<job>_<exec>/result.zip
   （7 天后自动清理）
```

3. 询问用户下一步：解压看日志？分析 eventlog？发文件？

---

### 失败处理

**exit code 3（任务不存在）**
```
未找到匹配的执行记录。
请确认 flow_id、job_id 和时间范围是否正确。
如果同一个 job 当天运行了多次，可以缩小时间范围再试。
```

**exit code 4（有多条匹配记录）**
```
时间范围内找到多条执行记录，无法确定是哪一次。
请缩小 start_time 和 end_time 的范围（精确到分钟以内）后重试。
```

**exit code 5（调度日志过期）**
```
调度日志已过期，无法启动日志流水线。
调度日志是整个流水线的入口，缺失后无法继续。
YARN 容器日志同样不可恢复。
```

**exit code 6（服务繁忙）**
```
loghub 服务当前并发已满（最多同时处理3个请求，队列容量10个）。
请稍后重试。（可以直接说"重试"，我会再跑一次。）
```

**exit code 2（认证失败）**
```
认证失败，可能原因：
1. secret 不正确 → 检查 ~/.loghub/config.yml 中的 secret 字段
2. 本机时钟偏差超过5分钟 → 执行 date 确认系统时间
```

**exit code 1（其他错误）**
```
请求失败，原始错误信息：
<stderr 内容>
```

常见根因：
- **`curl: option --data-raw: is unknown`** → CentOS 7 默认 curl 7.29.0 不支持 `--data-raw`（curl 7.43+ 才有）。修复：把 `~/.loghub/loghub-cli.sh` 里的 `--data-raw "$body"` 改成走临时文件 `printf '%s' "$body" > "$tmp"; --data-binary "@$tmp"`。这个 patch 已经在 2026-05 验证过，行为跟 `--data-raw` 等价（loghub server 端比对 SHA-256 hash 不会变）。
- **TLS / DNS / 服务地址不通** → 先 `curl -v "$URL/health"` 验证。

---

## 附：解压 eventlog 做分析时的临时目录约定

eventlog 单文件常 100 MB ~ 几 GB，**不要原地解压在 `~/loghub/downloads/`**（会让那个目录从几十 MB 涨到几 GB），用临时目录解压、用完就删：

```bash
# 1. 解压到临时目录
SUBDIR="<flow>_<job>_<exec>"
ZIP="$HOME/loghub/downloads/$SUBDIR/result.zip"
TMP=$(mktemp -d /tmp/eventlog-analysis-XXXXXX)

# 只抽 eventlog（不抽 application*.log）
unzip -j "$ZIP" "$SUBDIR/spark-*.eventlog" -d "$TMP" 2>/dev/null
# 或抽全部
# unzip "$ZIP" -d "$TMP"

# 2. 分析（喂给 spark-job-analysis 的 parse_eventlog.py 等）
python3 ~/.hermes/skills/devops/spark-job-analysis/scripts/parse_eventlog.py "$TMP/spark-XXX.eventlog"

# 3. 用完立即删
rm -rf "$TMP"
echo "✅ 临时解压目录已清理：$TMP"
```

**永久产物**只保留 zip（在 `~/loghub/downloads/`）和分析报告（写到 `~/loghub/downloads/$SUBDIR/analysis_report.md`，跟 zip 同目录）。临时解压**一定**用完即删。

## 附：重新下载已有缓存

如果用户提供了 `cache_key`（格式为 `{flow_id}_{job_id}_{exec_id}`），可以跳过 ADB 查询和日志拉取，直接从 OSS 下载已缓存的 zip：

```bash
"$CLI" \
  --url "$URL" --caller "$CALLER" --secret "$SECRET" \
  download \
  --cache-key "<cache_key>" \
  -o "$OUT_DIR/result.zip"
```

## 附：只看工作流日志（任务还在运行时）

任务卡住或长时间运行时，无需等完整 pipeline，可以直接拿调度日志：

```bash
"$CLI" \
  --url "$URL" --caller "$CALLER" --secret "$SECRET" \
  flowlog \
  --exec-id <exec_id> \
  --flow-id  <flow_id> \
  -o "./${exec_id}_${flow_id}.log"
```

`-o` 省略时也会自动保存为 `<exec_id>_<flow_id>.log`，此处写明便于后续引用路径。

## 附：查看或更新配置

用户说"查看配置"或"更新配置/secret/url"时执行。

**查看当前配置（secret 打码）：**

```bash
python3 - "$HOME/.loghub/config.yml" <<'PY'
import yaml, sys
c = yaml.safe_load(open(sys.argv[1]))
s = c.get('secret', '')
masked = s[:8] + '*' * 24 + s[-4:] if len(s) > 12 else '****'
print(f"url:    {c.get('url', '')}")
print(f"caller: {c.get('caller', '')}")
print(f"secret: {masked}")
PY
```

向用户展示后询问要修改哪个字段。收到新值后写回：

```bash
python3 - "$HOME/.loghub/config.yml" <<'PY'
import yaml, sys
path = sys.argv[1]
c = yaml.safe_load(open(path))
c['<字段名>'] = '<新值>'
yaml.dump(c, open(path, 'w'), allow_unicode=True, default_flow_style=False)
PY
```

写回后再次展示打码后的配置确认更新成功。
