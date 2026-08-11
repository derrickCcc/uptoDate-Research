# 项目级会话上下文与研究日志 Skill Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [x]`) syntax for tracking.

**Goal:** 在当前项目中提供两个本地 skill：一个为新会话提取相关历史上下文，一个以时间线保存可见的完整人机交互原文与研究索引。

**Architecture:** 项目级 `AGENTS.md` 负责调用顺序；两个 PowerShell 脚本只在项目根目录内发现和解析 `session-records`，并生成 `.project-session` 下的派生文件。上下文脚本先做可追溯的关键词筛选，模型再根据该材料写摘要；日志脚本从原始归档重建幂等的逐会话原文和时间线。

**Tech Stack:** Markdown、PowerShell 5+、JSONL、当前项目的本地文件系统。

**Scope constraints:** 不读取项目根目录外的文件；不注册用户级 skill；不伪造工具调用/命令输出；项目不是 Git 仓库，本计划不包含提交命令。

---

### Task 1: 建立可重复执行的 PowerShell 测试样例

**Files:**
- Create: `tests/fixtures/session-records/2026-08-08-090000-a.jsonl`
- Create: `tests/fixtures/session-records/2026-08-08-100000-b.jsonl`
- Create: `tests/session-context.tests.ps1`
- Create: `tests/session-log.tests.ps1`

- [x] **Step 1: 写上下文提取的失败测试**

将下列样例写入两个 fixture 文件；它们包含中文、换行、用户和助手两种角色，以及一个与 `UpToDate` 相关、一个无关的会话。

```jsonl
{"timestamp":"2026-08-08T09:00:00+08:00","role":"user","content":"请说明 UpToDate 的检索策略。"}
{"timestamp":"2026-08-08T09:01:00+08:00","role":"assistant","content":"先明确临床问题，再选择主题词。\n最后核对更新时间。"}
```

```jsonl
{"timestamp":"2026-08-08T10:00:00+08:00","role":"user","content":"帮我整理 Java 异常处理。"}
{"timestamp":"2026-08-08T10:01:00+08:00","role":"assistant","content":"从异常类型和统一返回结构开始。"}
```

在 `tests/session-context.tests.ps1` 使用无外部依赖的断言和临时项目副本，随后调用尚不存在的脚本。

```powershell
function Assert-True([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
$projectRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("session-context-test-" + [guid]::NewGuid())
try {
  New-Item -ItemType Directory -Force $projectRoot | Out-Null
  Copy-Item "$PSScriptRoot/fixtures/session-records" "$projectRoot/session-records" -Recurse
  $script = Join-Path $PSScriptRoot '../.agents/skills/project-session-context/scripts/collect-session-context.ps1'
  & $script -ProjectRoot $projectRoot -Prompt '整理 UpToDate 的检索策略'
  $contextPath = "$projectRoot/.project-session/context/current-context.md"
  Assert-True (Test-Path $contextPath) '未生成上下文文件'
  $context = Get-Content -Raw -Encoding UTF8 $contextPath
  Assert-True $context.Contains('2026-08-08-090000-a.jsonl') '缺少相关会话来源'
  Assert-True (-not $context.Contains('Java 异常处理')) '包含无关会话原文'
} finally { if (Test-Path $projectRoot) { Remove-Item -LiteralPath $projectRoot -Recurse -Force } }
```

- [x] **Step 2: 运行测试并确认按预期失败**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-context.tests.ps1
```

预期：因 `collect-session-context.ps1` 尚不存在而失败；不得因样例编码或路径错误失败。

- [x] **Step 3: 写时间线记录的失败测试**

在 `tests/session-log.tests.ps1` 使用同一组样例，验证时间线按 `09:00`、`10:00` 排序，逐会话文件保留用户和助手的原文，并在第二次执行后未产生重复会话标题。该脚本必须独立初始化和清理临时项目。

```powershell
function Assert-True([bool] $Condition, [string] $Message) { if (-not $Condition) { throw $Message } }
$projectRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("session-log-test-" + [guid]::NewGuid())
try {
  New-Item -ItemType Directory -Force $projectRoot | Out-Null
  Copy-Item "$PSScriptRoot/fixtures/session-records" "$projectRoot/session-records" -Recurse
  $script = Join-Path $PSScriptRoot '../.agents/skills/project-session-log/scripts/build-session-log.ps1'
  & $script -ProjectRoot $projectRoot
  & $script -ProjectRoot $projectRoot
  $timeline = Get-Content -Raw -Encoding UTF8 "$projectRoot/.project-session/log/timeline.md"
  Assert-True ($timeline.IndexOf('2026-08-08-090000-a') -lt $timeline.IndexOf('2026-08-08-100000-b')) '时间线未按时间排序'
  Assert-True (($timeline.Split('2026-08-08-090000-a').Count - 1) -eq 1) '会话条目重复'
  $session = Get-Content -Raw -Encoding UTF8 "$projectRoot/.project-session/log/sessions/2026-08-08-090000-a.md"
  Assert-True $session.Contains('请说明 UpToDate') '未保留用户原文'
  Assert-True $session.Contains('先明确临床问题') '未保留助手原文'
} finally { if (Test-Path $projectRoot) { Remove-Item -LiteralPath $projectRoot -Recurse -Force } }
```

- [x] **Step 4: 运行测试并确认按预期失败**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-log.tests.ps1
```

预期：因 `build-session-log.ps1` 尚不存在而失败。

### Task 2: 实现历史上下文收集脚本

**Files:**
- Create: `.agents/skills/project-session-context/scripts/collect-session-context.ps1`
- Test: `tests/session-context.tests.ps1`

- [x] **Step 1: 实现最小 JSONL 读取与项目边界校验**

编写参数 `-ProjectRoot`、`-Prompt` 和可选 `-SessionRecordsPath`。解析 JSONL 中的 `role` 和 `content` 字段；仅接受位于解析后项目根目录内的归档目录。目录不存在或没有会话时生成包含“无可用历史会话”的 UTF-8 上下文文件并返回成功。

```powershell
$projectRoot = (Resolve-Path -LiteralPath $ProjectRoot).Path
$recordsRoot = Join-Path $projectRoot 'session-records'
if (-not (Test-Path -LiteralPath $recordsRoot)) {
  New-Item -ItemType Directory -Force (Join-Path $projectRoot '.project-session/context') | Out-Null
  '# 新会话历史上下文`n`n无可用历史会话。' | Set-Content -Encoding UTF8 (Join-Path $projectRoot '.project-session/context/current-context.md')
  return
}
```

- [x] **Step 2: 加入时间排序、关键词筛选和来源标注**

从当前 prompt 提取长度至少 2 的中文词块和英文/数字术语，按文件时间顺序扫描用户与助手可见原文。输出“相关片段”和“全部会话索引”：相关片段包括相对路径、角色、原文；索引包括每个会话路径、时间和命中术语。不得读取 `$ProjectRoot` 之外的路径。

- [x] **Step 3: 运行上下文测试并确认通过**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-context.tests.ps1
```

预期：创建 `current-context.md`，内容包含 UpToDate 会话的源文件和原文，不包含无关会话的原文。

- [x] **Step 4: 手动验证空归档行为**

运行：

```powershell
$empty = Join-Path $env:TEMP ("project-session-empty-" + [guid]::NewGuid())
New-Item -ItemType Directory -Force $empty | Out-Null
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-context/scripts/collect-session-context.ps1 -ProjectRoot $empty -Prompt 'UpToDate'
Get-Content -Raw -Encoding UTF8 "$empty/.project-session/context/current-context.md"
Remove-Item -LiteralPath $empty -Recurse -Force
```

预期：内容明确为“无可用历史会话”，无异常退出。

### Task 3: 实现时间线与逐会话原文日志脚本

**Files:**
- Create: `.agents/skills/project-session-log/scripts/build-session-log.ps1`
- Test: `tests/session-log.tests.ps1`

- [x] **Step 1: 从原始归档生成逐会话 Markdown**

按归档文件时间排序，使用文件名（不含扩展名）作为会话 ID，生成 `.project-session/log/sessions/<id>.md`。每个文件固定包含时间、会话标识、原始来源、记录范围说明，以及按原顺序出现的 `## 用户输入（原文）` / `## AI 行动与回答（原文）` 段落。无法识别的角色不要丢弃，写入 `## 未分类可见记录（原文）`。

- [x] **Step 2: 生成幂等的总时间线**

每次脚本运行从原始 `session-records` 重建 `.project-session/log/timeline.md`，而不是向旧文件盲目追加。每个会话在时间线中恰有一个条目，包含相对链接、时间、首条用户输入摘录、状态字段和“归档未包含工具调用、命令输出及内部事件”的范围说明。

```powershell
$timelineRows = foreach ($session in $sessions | Sort-Object Timestamp, Id) {
  "- [$($session.Id)](sessions/$($session.Id).md) | $($session.Timestamp) | $($session.FirstUserExcerpt)"
}
Set-Content -LiteralPath $timelinePath -Encoding UTF8 -Value @(
  '# 项目会话研究时间线',
  '',
  '> 范围：原始归档未包含工具调用、命令输出及内部事件。',
  '',
  $timelineRows
)
```

- [x] **Step 3: 运行时间线测试并确认通过**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-log.tests.ps1
```

预期：会话顺序正确；逐会话原文存在；重复运行后单个会话仅出现一次。

- [x] **Step 4: 运行两个测试脚本**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-context.tests.ps1
powershell.exe -NoProfile -ExecutionPolicy Bypass -File tests/session-log.tests.ps1
```

预期：两个脚本均返回 0。

### Task 4: 写入项目级 skill 与启动协议

**Files:**
- Create: `.agents/skills/project-session-context/SKILL.md`
- Create: `.agents/skills/project-session-log/SKILL.md`
- Create: `AGENTS.md`

- [x] **Step 1: 编写上下文 skill**

为 `project-session-context` 写入只含 `name` 和 `description` 的 YAML frontmatter。正文必须要求先运行 `collect-session-context.ps1`，再读取 `current-context.md`，并将历史事实与当前推断分开；必须说明无历史或无相关内容时直接继续，不得编造上下文。

- [x] **Step 2: 编写时间线 skill**

为 `project-session-log` 写入只含 `name` 和 `description` 的 YAML frontmatter。正文必须要求在每个重要交互节点和会话收尾时运行 `build-session-log.ps1`，将原文视为主记录，将结构化研究字段视为索引层，并如实标注归档范围。

- [x] **Step 3: 编写项目级 `AGENTS.md`**

用中文规定：所有新会话先调用 `project-session-context`；使用结果回答后，调用 `project-session-log` 更新研究时间线；所有读写只限当前项目；保持 UTF-8；禁止删除或改写已保存的原文；研究重点是 AI 辅助理解陌生领域的方法与决策过程。

- [x] **Step 4: 静态校验 skill 结构和项目限定**

运行：

```powershell
$skills = Get-ChildItem -Path '.agents/skills' -Directory
foreach ($skill in $skills) {
  $file = Join-Path $skill.FullName 'SKILL.md'
  if (-not (Test-Path $file)) { throw "缺少 $file" }
  $frontmatter = Get-Content -Encoding UTF8 $file | Select-Object -First 4
  if ($frontmatter[0] -ne '---' -or $frontmatter[3] -ne '---') { throw "Frontmatter 无效：$file" }
}
Select-String -Path AGENTS.md -SimpleMatch '当前项目' | Out-Null
```

预期：两个 skill 都有合法前置元数据，`AGENTS.md` 明确限制在当前项目。

### Task 5: 端到端验收与记录初始化

**Files:**
- Modify: `.project-session/context/current-context.md`
- Modify: `.project-session/log/timeline.md`
- Modify: `.project-session/log/sessions/*.md`

- [x] **Step 1: 对当前项目的实际归档运行上下文提取**

运行：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-context/scripts/collect-session-context.ps1 `
  -ProjectRoot (Get-Location).Path `
  -Prompt '初始化 UpToDate 研究的会话上下文与完整交互记录'
```

预期：无归档时写出明确空上下文；有归档时每个相关片段都能追溯到项目内源文件。

- [x] **Step 2: 构建实际研究时间线并验证幂等**

运行两次：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-log/scripts/build-session-log.ps1 -ProjectRoot (Get-Location).Path
powershell.exe -NoProfile -ExecutionPolicy Bypass -File .agents/skills/project-session-log/scripts/build-session-log.ps1 -ProjectRoot (Get-Location).Path
```

预期：`timeline.md` 只包含一次每个会话，逐会话文件保留可见原文，且范围声明存在。

- [x] **Step 3: 检查最终文件清单**

运行：

```powershell
Get-ChildItem -Recurse -File -Path 'AGENTS.md', '.agents/skills', '.project-session' |
  Select-Object FullName, Length, LastWriteTime
```

预期：两个项目本地 skill、启动协议、上下文输出和研究时间线均在当前项目内；未创建用户级 skill。

