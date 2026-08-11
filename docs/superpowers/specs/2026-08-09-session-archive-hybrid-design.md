# 项目会话归档混合方案设计

## 目标

在当前项目内形成可信、可追溯的会话研究链路：

1. 完整保留已结束会话中的用户输入和助手输出原文。
2. 新会话开始时，先同步并验证历史归档，再提取与当前 prompt 相关的上下文。
3. 按时间顺序生成逐会话原文、研究过程摘要和总时间线。
4. 同步或归档异常时明确失败，不能把缺失数据解释为“没有历史”。

本方案不要求原样保存工具调用、命令输出和内部事件。研究记录只保存自动归档可见的用户/助手原文，以及基于这些原文形成的 AI 行动摘要；两者必须明确区分。

## 核心原则

- `session-records` 是原始事实来源，任何派生文件都不能替代它。
- 自动归档或同步脚本负责产生原始数据，项目 skill 只负责同步触发、健康检查、整理和使用。
- 已结束会话最迟应在下一次新会话启动时完成同步和整理。
- 当前进行中的会话可能尚未被归档，不能宣称实时完整。
- 所有派生事实都能追溯到当前项目内的原始会话路径和内容哈希。

## 数据流

```text
Codex 已结束会话
  -> 自动归档或手动同步脚本
  -> session-records/ 原始用户与助手消息
  -> 归档健康检查与 manifest
  -> 逐会话原文记录
  -> 逐会话研究摘要
  -> 总时间线与主题索引
  -> 新会话相关上下文
```

## 组件设计

### 1. 归档准备与健康检查

新增项目内脚本 `prepare-project-session.ps1`，由 `project-session-context` 在新会话开始时调用。

处理顺序：

1. 调用唯一允许的外部归档器：

```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File C:\Users\Smart_Chen\.codex\scripts\sync-codex-session-records.ps1
```

2. 检查进程退出码。
3. 检查当前项目 `session-records` 是否存在。
4. 读取原始文件列表、修改时间、大小和 SHA-256。
5. 写入 `.project-session/state/archive-status.json` 和 `.project-session/state/manifest.json`。
6. 只有状态允许时才继续提取上下文。

外部归档器是数据源依赖，不属于项目 skill。项目内脚本只读取其在当前项目生成的结果，不读取其他项目的会话内容。

### 2. 归档状态

`archive-status.json` 使用四种状态：

- `first-run`：项目尚未见过任何已结束会话。只允许出现一次；`archive-status.json` 持久保存 `firstRunObservedAt`。后续同步仍无原始归档时转为 `failed`。
- `healthy`：同步成功，原始文件与 manifest 一致。
- `degraded`：原始目录存在，但有文件无法解析；允许使用健康文件，同时必须向用户披露。
- `failed`：同步失败、首次初始化后目录仍缺失、manifest 冲突或全部文件不可用。禁止生成正常上下文。

状态至少包含：同步时间、同步退出码、原始文件数、成功解析数、失败数、最新原始文件时间和错误列表。

### 3. 原始会话与完整性清单

`manifest.json` 为每个原始文件记录：

- 当前项目内相对路径
- 会话标识
- 文件时间
- 文件大小
- SHA-256
- 解析状态
- 消息数量
- 用户消息数量
- 助手消息数量

重复运行时以路径和 SHA-256 判断是否需要重建。原始文件不得被修改或删除。

### 4. 时间线与逐会话记录

更新 `build-session-log.ps1`：

1. 从 manifest 读取健康会话。
2. 为每个会话生成 `.project-session/log/sessions/<session-id>.md`。
3. 按原顺序完整保留用户和助手消息。
4. 记录源路径、源哈希、归档范围和解析状态。
5. 从 manifest 重建 `.project-session/log/timeline.md`，保证重复运行不会产生重复条目。
6. 输出 `.project-session/state/pending-analysis.json`，列出新增或原始哈希变化的会话。

### 5. 研究过程摘要

`project-session-log` 读取 `pending-analysis.json` 和对应原文，为每个会话生成 `.project-session/log/analysis/<session-id>.md`。

固定结构：

- 用户研究目标
- 用户 prompt 与提问策略
- AI 的回答与行动摘要
- 使用的资料或依据
- 新形成的知识与结论
- 用户确认、纠错与方向变化
- 不确定性和未解决问题
- 下一步研究问题
- 原始会话路径与 SHA-256

摘要只能引用原文能支持的内容。工具调用细节不可见时，写明“原始归档未包含”，不能推测补写。

每个摘要在元数据中保存对应原始文件的 SHA-256。`build-session-log.ps1` 仅在摘要不存在或摘要中的源哈希与 manifest 不一致时，将会话加入 `pending-analysis.json`；摘要完成后，skill 写入最新源哈希，下一次运行即可判定为已处理。

### 6. 新会话相关上下文

更新 `collect-session-context.ps1`：

1. 要求 `archive-status` 为 `first-run`、`healthy` 或已披露的 `degraded`。
2. 从研究摘要、时间线和原始消息中生成候选上下文。
3. 使用关键词命中、文件路径、最近会话和语义判断选择相关内容。
4. 生成 `.project-session/context/current-context.md`。

输出固定包含：

- 归档健康状态
- 当前 prompt
- 相关历史事实及来源
- 相关原文片段
- 已确认结论
- 冲突或不确定项
- 未决研究问题
- 当前推断（与历史事实分开）

### 7. 项目启动协议

更新 `AGENTS.md`：

1. 新会话首个 prompt 到达后，先运行归档准备脚本。
2. `failed` 时停止历史上下文注入并明确报告归档故障。
3. `degraded` 时披露缺失范围，只使用可验证记录。
4. 状态允许时运行上下文提取，再回答用户。
5. 每次重要研究节点运行日志整理；本次会话归档完成后由下一次启动补齐。

## 文件结构

```text
AGENTS.md
.agents/skills/
  project-session-context/
    SKILL.md
    scripts/
      prepare-project-session.ps1
      collect-session-context.ps1
  project-session-log/
    SKILL.md
    scripts/
      build-session-log.ps1
.project-session/
  state/
    archive-status.json
    manifest.json
    pending-analysis.json
  context/
    current-context.md
  log/
    timeline.md
    sessions/
    analysis/
tests/
  fixtures/session-records/
  prepare-project-session.tests.ps1
  session-context.tests.ps1
  session-log.tests.ps1
```

## 错误处理

- 归档器不存在或退出码非零：状态为 `failed`。
- 初始化后仍无 `session-records`：状态为 `failed`，不得输出“无可用历史”。
- 单个文件解析失败：状态为 `degraded`，manifest 保存错误，不丢弃其他会话。
- manifest 中同一路径哈希变化：重建对应派生文件并重新分析。
- 派生文件缺失或数量不一致：重建派生数据，不修改原始归档。
- 路径越过项目根目录：立即失败。

## 当前会话边界

Skill 不能在最终回答发送后继续执行，因此无法单独保证当前最后一条助手消息立即落盘。验收口径为：所有已结束会话最迟在下一次新会话启动时被同步、校验和整理。

如需零延迟记录，必须另行建立外部定时任务或 Codex 会话结束钩子；这属于归档基础设施，不放进项目 skill。

## 验收标准

1. 在会话 A 输入唯一标记并结束会话。
2. 开启会话 B 后自动执行同步和健康检查。
3. `session-records` 中能搜索到会话 A 的唯一标记。
4. manifest 的源文件数、逐会话文件数和时间线条目数一致。
5. 会话 A 的用户和助手原文、中文和换行保持不变。
6. 新会话上下文引用会话 A 的项目内源路径和 SHA-256。
7. 连续运行两次后 manifest、逐会话记录和时间线保持幂等。
8. 同步失败或目录异常时状态为 `failed`，不能伪装为空历史。
9. 单个损坏文件产生 `degraded`，健康会话仍可用且缺失范围被披露。
10. 项目外路径被拒绝，用户级目录中不安装这两个 skill。

## 非目标

- 不修改 Codex 内部归档格式。
- 不原样保存工具调用、命令输出或内部事件。
- 不读取或总结其他项目的会话内容。
- 不把模型生成的研究摘要当作原始事实。
