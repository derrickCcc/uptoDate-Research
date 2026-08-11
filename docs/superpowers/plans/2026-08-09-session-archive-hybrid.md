# Project Session Archive Hybrid Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** 将现有两个项目级 skill 改造成“归档同步 + 健康检查 + 完整性清单 + 原文时间线 + 研究摘要 + 相关上下文”的可靠闭环。

**Architecture:** `prepare-project-session.ps1` 负责调用外部归档器并生成状态与 manifest；日志脚本只根据 manifest 重建派生记录和待分析队列；上下文脚本在状态门控后选择相关原文和研究摘要。`session-records` 始终是不可修改的事实来源，所有组件只在当前项目写入派生数据。

**Tech Stack:** Windows PowerShell 5.1、JSON/JSONL、Markdown、SHA-256、项目级 Codex skill。

**Scope:** 完整保存用户与助手可见原文和研究过程摘要；不保存原始工具调用、命令输出或内部事件。当前目录不是 Git 仓库，因此不包含提交步骤。

---

## 文件职责

- `.agents/skills/project-session-context/scripts/prepare-project-session.ps1`：调用归档器、判断状态、生成 manifest。
- `.agents/skills/project-session-context/scripts/collect-session-context.ps1`：读取状态、manifest、研究摘要和原文，生成当前上下文。
- `.agents/skills/project-session-log/scripts/build-session-log.ps1`：按 manifest 重建逐会话原文、时间线和待分析队列。
- `.agents/skills/project-session-context/SKILL.md`：规定新会话的同步、门控和上下文使用流程。
- `.agents/skills/project-session-log/SKILL.md`：规定原文整理和研究摘要生成流程。
- `AGENTS.md`：绑定两个 skill 到当前项目的新会话启动和研究节点。
- `tests/prepare-project-session.tests.ps1`：验证状态机、同步失败、manifest 和项目边界。
- `tests/session-log.tests.ps1`：验证原文、时间线、SHA-256 和待分析队列。
- `tests/session-context.tests.ps1`：验证状态门控、相关性、来源和降级披露。

### Task 1: 为归档健康检查建立失败测试

**Files:**
- Create: `tests/fixtures/sync/success.ps1`
- Create: `tests/fixtures/sync/failure.ps1`
- Create: `tests/prepare-project-session.tests.ps1`
- Test: `tests/fixtures/session-records/2026-08-08-090000-a.jsonl`
- Test: `tests/fixtures/session-records/2026-08-08-100000-b.jsonl`
- Test: `tests/fixtures/session-records/2026-08-08-110000-c.md`

- [ ] **Step 1: 创建可控同步器 fixture**

`tests/fixtures/sync/success.ps1`：

```powershell
exit 0
```

`tests/fixtures/sync/failure.ps1`：

```powershell
exit 23
```

- [ ] **Step 2: 写无依赖测试脚本**

`tests/prepare-project-session.tests.ps1` 必须使用临时项目且独立清理，核心断言如下：

```powershell
$ErrorActionPreference = 'Stop'
function Assert-True([bool]$Condition, [string]$Message) { if (-not $Condition) { throw $Message } }

function Invoke-Prepare([string]$ProjectRoot, [string]$SyncScript) {
    $prepare = Join-Path $PSScriptRoot '../.agents/skills/project-session-context/scripts/prepare-project-session.ps1'
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $prepare `
        -ProjectRoot $ProjectRoot -SyncScriptPath $SyncScript
    return $LASTEXITCODE
}
```

按顺序覆盖以下场景，每个场景使用不同临时目录：

```powershell
# 首次成功同步但无归档：exit 0，status=first-run，firstRunObservedAt 非空。
# 同一目录第二次仍无归档：exit 1，status=failed。
# 同步器返回 23：exit 1，status=failed，syncExitCode=23。
# 三个健康 fixture：status=healthy，manifest.files.Count=3。
# 两个健康文件加一个损坏 .jsonl：status=degraded，failedCount=1。
# ProjectRoot 之外的 SessionRecordsPath：立即失败。
```

损坏文件内容固定为：

```text
{"role":"user","content":
```

- [ ] **Step 3: 运行 RED 测试**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/prepare-project-session.tests.ps1
```

预期：失败，原因是 `prepare-project-session.ps1` 不存在。

### Task 2: 实现归档同步、状态机和 manifest

**Files:**
- Create: `.agents/skills/project-session-context/scripts/prepare-project-session.ps1`
- Test: `tests/prepare-project-session.tests.ps1`

- [ ] **Step 1: 定义脚本接口和项目边界**

使用以下参数；`SyncScriptPath` 仅用于替换外部依赖进行测试，默认值固定为已配置归档器：

```powershell
param(
    [Parameter(Mandatory = $true)][string]$ProjectRoot,
    [string]$SyncScriptPath = 'C:\Users\Smart_Chen\.codex\scripts\sync-codex-session-records.ps1',
    [string]$SessionRecordsPath
)
```

将 `ProjectRoot` 和归档路径转为绝对路径。归档路径必须等于项目根目录或以项目根目录加目录分隔符开头；否则写入失败状态并返回 1。

- [ ] **Step 2: 实现同步和 first-run 状态**

执行同步器并保存退出码：

```powershell
if (-not (Test-Path -LiteralPath $SyncScriptPath -PathType Leaf)) {
    $syncExitCode = -1
} else {
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $SyncScriptPath
    $syncExitCode = $LASTEXITCODE
}
```

状态目录为 `.project-session/state`。读取已有 `archive-status.json`：

```powershell
$firstRunObservedAt = if ($previous.firstRunObservedAt) { [string]$previous.firstRunObservedAt } else { $null }
if ($syncExitCode -eq 0 -and -not (Test-Path $recordsRoot) -and -not $firstRunObservedAt) {
    $status = 'first-run'
    $firstRunObservedAt = [DateTimeOffset]::Now.ToString('o')
    $exitCode = 0
} elseif ($syncExitCode -eq 0 -and -not (Test-Path $recordsRoot)) {
    $status = 'failed'
    $errors += '首次初始化后仍未生成 session-records。'
    $exitCode = 1
}
```

无论成功失败都必须写 `archive-status.json`。

- [ ] **Step 3: 实现原始文件解析和 manifest**

逐文件记录以下稳定字段：

```powershell
[pscustomobject]@{
    relativePath = $relativePath
    sessionId = [IO.Path]::GetFileNameWithoutExtension($file.Name)
    lastWriteTimeUtc = $file.LastWriteTimeUtc.ToString('o')
    size = $file.Length
    sha256 = (Get-FileHash -LiteralPath $file.FullName -Algorithm SHA256).Hash
    parseStatus = 'healthy' # 或 failed
    parseError = $null
    messageCount = $messages.Count
    userMessageCount = @($messages | Where-Object role -eq 'user').Count
    assistantMessageCount = @($messages | Where-Object role -eq 'assistant').Count
}
```

解析规则：

- `.jsonl`：每个非空行必须是含 `role` 和 `content` 的 JSON 对象；任何行失败则该文件失败。
- `.json`：允许单个对象或对象数组，每个对象必须含 `role` 和 `content`。
- `.md`、`.txt`：非空即可作为一条 `unknown` 原文记录。
- 其他扩展名：标记失败并说明“不支持的格式”。

健康文件与失败文件同时存在时为 `degraded`；全部失败时为 `failed`；全部健康时为 `healthy`。

- [ ] **Step 4: 写状态 JSON**

固定字段：

```json
{
  "status": "healthy",
  "firstRunObservedAt": null,
  "lastSyncTime": "ISO-8601",
  "syncExitCode": 0,
  "sourceCount": 3,
  "processedCount": 3,
  "failedCount": 0,
  "latestSourceTime": "ISO-8601",
  "errors": []
}
```

使用 `ConvertTo-Json -Depth 8` 和 `Set-Content -Encoding UTF8` 写入状态与 manifest。`healthy`、`degraded`、`first-run` 返回 0，`failed` 返回 1。

- [ ] **Step 5: 运行 GREEN 测试**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/prepare-project-session.tests.ps1
```

预期：所有场景通过，脚本返回 0。

### Task 3: 用 manifest 驱动原文日志和待分析队列

**Files:**
- Modify: `tests/session-log.tests.ps1`
- Modify: `.agents/skills/project-session-log/scripts/build-session-log.ps1`

- [ ] **Step 1: 扩展失败测试**

测试先调用 `prepare-project-session.ps1` 和成功同步器创建 `healthy` 状态及 manifest，然后断言：

```powershell
$manifest = Get-Content -Raw -Encoding UTF8 "$projectRoot/.project-session/state/manifest.json" | ConvertFrom-Json
Assert-True ($manifest.files.Count -eq 3) 'manifest 文件数不正确'

& $logScript -ProjectRoot $projectRoot
$sessionFiles = @(Get-ChildItem "$projectRoot/.project-session/log/sessions" -File)
Assert-True ($sessionFiles.Count -eq 3) '逐会话文件数与 manifest 不一致'

$pending = Get-Content -Raw -Encoding UTF8 "$projectRoot/.project-session/state/pending-analysis.json" | ConvertFrom-Json
Assert-True ($pending.sessions.Count -eq 3) '新增会话未全部进入待分析队列'
```

读取 manifest 中会话 A 的哈希，创建匹配摘要：

```markdown
---
session_id: 2026-08-08-090000-a
source_sha256: <manifest hash>
---

# 会话研究分析
```

再次运行日志脚本，断言会话 A 不再位于待分析队列。修改会话 A 原文并重新运行 prepare 与日志脚本，断言会话 A 再次进入队列。

- [ ] **Step 2: 运行扩展测试并确认失败**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-log.tests.ps1
```

预期：因现有日志脚本未读取 manifest、未生成待分析队列而失败。

- [ ] **Step 3: 增加状态门控**

日志脚本必须读取：

```powershell
$statusPath = Join-Path $projectPath '.project-session/state/archive-status.json'
$manifestPath = Join-Path $projectPath '.project-session/state/manifest.json'
```

缺少状态、状态为 `failed` 或缺少 manifest 时抛出明确错误。`first-run` 时生成空时间线和空 `pending-analysis.json` 后成功返回。

- [ ] **Step 4: 按 manifest 重建派生文件**

只处理 `parseStatus=healthy` 的条目。每个逐会话文件必须包含：

```markdown
- 原始来源：session-records/...
- 原始 SHA-256：...
- 解析状态：healthy
- 记录范围：原始归档未包含工具调用、命令输出及内部事件。
```

从原始文件重新解析消息并按顺序写出，不从旧派生文件读取原文。时间线按 `lastWriteTimeUtc`、`sessionId` 排序。

- [ ] **Step 5: 生成待分析队列**

摘要文件路径为 `.project-session/log/analysis/<session-id>.md`。摘要不存在，或其 `source_sha256` 与 manifest 不同时加入队列：

```json
{
  "sessions": [
    {
      "sessionId": "...",
      "sourceRelativePath": "session-records/...",
      "sourceSha256": "...",
      "sessionRecordPath": ".project-session/log/sessions/....md",
      "analysisPath": ".project-session/log/analysis/....md",
      "reason": "missing-analysis"
    }
  ]
}
```

- [ ] **Step 6: 运行日志测试**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-log.tests.ps1
```

预期：原文数量、时间顺序、哈希变化和待分析队列测试全部通过。

### Task 4: 为上下文提取增加状态门控和来源追溯

**Files:**
- Modify: `tests/session-context.tests.ps1`
- Modify: `.agents/skills/project-session-context/scripts/collect-session-context.ps1`

- [ ] **Step 1: 写状态场景失败测试**

创建四个独立临时项目并断言：

```powershell
# failed：collect 返回非零，current-context.md 包含“归档状态失败”，不包含“无可用历史”。
# first-run：collect 返回 0，输出“确认是项目首次归档检查”。
# degraded：collect 返回 0，输出损坏文件数量及错误披露。
# healthy：相关片段同时包含 sourceRelativePath 和 sourceSha256，不包含无关原文。
```

在 healthy 场景创建一个带匹配哈希的分析文件，内容包含“先形成临床问题，再检索 UpToDate”，断言上下文包含该研究摘要来源。

- [ ] **Step 2: 运行测试并确认失败**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-context.tests.ps1
```

预期：现有脚本未实现状态门控和哈希来源，测试失败。

- [ ] **Step 3: 实现状态门控**

脚本启动后先读取 `archive-status.json`：

```powershell
switch ($status.status) {
    'failed' { Write-FailureContext; exit 1 }
    'first-run' { Write-FirstRunContext; exit 0 }
    'degraded' { $warnings += $status.errors }
    'healthy' { }
    default { throw '未知归档状态' }
}
```

状态文件不存在时失败，不能回退为“无历史”。

- [ ] **Step 4: 使用 manifest、分析文件和原文生成上下文**

候选顺序：

1. prompt 关键词命中的研究摘要。
2. prompt 关键词命中的原始消息。
3. 没有命中时最近五个健康会话的摘要索引，不注入其全部原文。

每个相关会话写出：`sessionId`、项目内源路径、SHA-256、命中术语、研究摘要片段和原文片段。输出顶部必须包含归档状态和降级警告。

- [ ] **Step 5: 运行上下文测试**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-context.tests.ps1
```

预期：四种状态、来源哈希、相关性和降级披露全部通过。

### Task 5: 更新两个 skill 和项目启动协议

**Files:**
- Modify: `.agents/skills/project-session-context/SKILL.md`
- Modify: `.agents/skills/project-session-log/SKILL.md`
- Modify: `.agents/skills/project-session-context/agents/openai.yaml`
- Modify: `.agents/skills/project-session-log/agents/openai.yaml`
- Modify: `AGENTS.md`

- [ ] **Step 1: 更新上下文 skill**

正文必须规定以下不可跳过的顺序：

```text
prepare-project-session.ps1
-> 读取 archive-status.json
-> failed 时向用户报告并停止历史注入
-> degraded 时披露缺失范围
-> collect-session-context.ps1
-> 读取 current-context.md
-> 基于可追溯历史回答
```

描述字段继续限定为“新会话开始、需要历史上下文、恢复研究状态”时触发。

- [ ] **Step 2: 更新日志 skill**

正文要求：

1. 运行 `build-session-log.ps1`。
2. 读取 `pending-analysis.json`。
3. 为每个待处理会话读取逐会话原文。
4. 创建固定结构摘要，frontmatter 写入 `session_id` 和 `source_sha256`。
5. 再运行日志脚本，确认待分析队列已移除已处理会话。
6. 不推测工具调用和命令输出。

- [ ] **Step 3: 更新 AGENTS.md**

明确：

- 新会话首个 prompt 必须先 prepare，再 collect。
- `failed` 不得继续声称没有历史。
- `degraded` 必须披露错误。
- 重要研究节点运行日志整理和待分析流程。
- 当前会话在下一次启动时补齐。
- 外部归档器是唯一允许的项目外执行依赖；skill 只读取当前项目输出。

- [ ] **Step 4: 重新生成并校验 UI 元数据**

运行：

```powershell
python "C:\Users\Smart_Chen\.codex\skills\.system\skill-creator\scripts\generate_openai_yaml.py" ".agents\skills\project-session-context" `
  --interface 'display_name=项目会话上下文' `
  --interface 'short_description=同步并验证当前项目归档后提取相关历史上下文内容' `
  --interface 'default_prompt=同步并检查当前项目会话归档，提取与本次问题相关的历史上下文。'

python "C:\Users\Smart_Chen\.codex\skills\.system\skill-creator\scripts\generate_openai_yaml.py" ".agents\skills\project-session-log" `
  --interface 'display_name=项目会话研究日志' `
  --interface 'short_description=按时间保存当前项目会话原文并生成研究过程分析记录' `
  --interface 'default_prompt=重建当前项目会话原文、研究摘要和时间线。'
```

随后运行：

```powershell
python C:\Users\Smart_Chen\.codex\skills\.system\skill-creator\scripts\quick_validate.py .agents\skills\project-session-context
python C:\Users\Smart_Chen\.codex\skills\.system\skill-creator\scripts\quick_validate.py .agents\skills\project-session-log
```

预期：两个 skill 均输出 `Skill is valid!`。

### Task 6: 全量本地验证和真实跨会话验收

**Files:**
- Modify: `.project-session/state/archive-status.json`
- Modify: `.project-session/state/manifest.json`
- Modify: `.project-session/state/pending-analysis.json`
- Modify: `.project-session/context/current-context.md`
- Modify: `.project-session/log/timeline.md`
- Modify: `.project-session/log/sessions/*.md`
- Modify: `.project-session/log/analysis/*.md`

- [ ] **Step 1: 运行全部隔离测试**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/prepare-project-session.tests.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-log.tests.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-context.tests.ps1
```

预期：三个脚本均返回 0。

- [ ] **Step 2: 运行当前项目首次真实准备**

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File ".agents\skills\project-session-context\scripts\prepare-project-session.ps1" `
  -ProjectRoot (Get-Location).Path
```

读取 `archive-status.json`：有已结束归档时必须为 `healthy` 或 `degraded`；当前确为首次且没有已结束归档时允许 `first-run`。若为 `failed`，停止并报告真实归档故障。

- [ ] **Step 3: 为跨会话验收生成唯一探针**

在本会话中记录唯一文本：

```text
ARCHIVE_PROBE_20260809_SESSION_A
```

完成本会话后开启一个新的项目会话，作为会话 B。

- [ ] **Step 4: 在会话 B 验证真实归档**

会话 B 启动协议自动运行 prepare。随后执行：

```powershell
rg -n --fixed-strings 'ARCHIVE_PROBE_20260809_SESSION_A' session-records
```

预期：至少命中一个当前项目原始归档文件。未命中则端到端目标未完成，不能宣称两个 skill 可用。

- [ ] **Step 5: 验证数量、来源和幂等性**

运行日志与上下文脚本两次，断言：

```powershell
$manifest = Get-Content -Raw -Encoding UTF8 '.project-session/state/manifest.json' | ConvertFrom-Json
$healthy = @($manifest.files | Where-Object parseStatus -eq 'healthy').Count
$sessionFiles = @(Get-ChildItem '.project-session/log/sessions' -File).Count
if ($healthy -ne $sessionFiles) { throw '健康源文件数与逐会话文件数不一致' }
```

记录第二次运行前后的 `manifest.json`、`timeline.md` 和逐会话文件 SHA-256；预期全部不变。确认 `current-context.md` 引用探针会话的项目内源路径和 SHA-256。

- [ ] **Step 6: 完成要求审计**

逐项确认：

- 已结束会话原文存在于 `session-records`。
- 新会话自动同步并先检查健康状态。
- 原文、manifest、逐会话文件和时间线可相互追溯。
- 新增会话进入研究摘要流程。
- 同步失败不会伪装为无历史。
- 两个 skill 仍只安装在当前项目 `.agents/skills`。
- 工具调用不可见范围被明确披露。

任一项缺少当前文件或命令证据时，不得宣布完成。
