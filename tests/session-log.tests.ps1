$ErrorActionPreference = 'Stop'

function Assert-True([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

$projectRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("session-log-test-" + [guid]::NewGuid())
try {
    New-Item -ItemType Directory -Force $projectRoot | Out-Null
    Copy-Item "$PSScriptRoot/fixtures/session-records" "$projectRoot/session-records" -Recurse
    $oldSessions = Join-Path $projectRoot '.project-session/log/sessions'
    New-Item -ItemType Directory -Force $oldSessions | Out-Null
    @(
        '# 会话 019fffffffffffffffffffffffffffff',
        '',
        '- 会话标识：019fffffffffffffffffffffffffffff',
        '- 原始来源：session-records\旧会话导入.md',
        '',
        '## 用户输入（原文）',
        '',
        '请辨认这份旧会话。'
    ) | Set-Content -LiteralPath (Join-Path $oldSessions '019fffffffffffffffffffffffffffff.md') -Encoding UTF8
    @(
        '# 会话 019fe55b-14d1-7921-81e4-f4d29d49407c-import',
        '',
        '- 原始来源：session-records\019fe55b-14d1-7921-81e4-f4d29d49407c-import.md',
        '',
        '## 未分类可见记录（原文）',
        '',
        '#### 用户',
        '',
        '请辨认 API 导入会话。'
    ) | Set-Content -LiteralPath (Join-Path $oldSessions '019fe55b-14d1-7921-81e4-f4d29d49407c-import.md') -Encoding UTF8
    @(
        '# 创建较早但更新较晚',
        '',
        '## Session Info',
        '- Session ID: chronology-first',
        '- Created At: 2026-08-07T01:00:00Z',
        '- Updated At: 2026-08-10T01:00:00Z',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '时间线第一条'
    ) | Set-Content -LiteralPath (Join-Path $projectRoot 'session-records/创建较早但更新较晚.md') -Encoding UTF8
    @(
        '# 创建较晚但更新较早',
        '',
        '## Session Info',
        '- Session ID: chronology-second',
        '- Created At: 2026-08-08T01:00:00Z',
        '- Updated At: 2026-08-09T01:00:00Z',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '时间线第二条'
    ) | Set-Content -LiteralPath (Join-Path $projectRoot 'session-records/创建较晚但更新较早.md') -Encoding UTF8
    foreach ($number in 1..2) {
        @(
            '# 同名会话',
            '',
            '## Session Info',
            "- Session ID: duplicate-title-$number",
            "- Created At: 2026-08-0$($number)T02:00:00Z",
            '',
            '## Transcript',
            '',
            '### Turn 1 - You',
            '',
            "同名内容 $number"
        ) | Set-Content -LiteralPath (Join-Path $projectRoot "session-records/同名来源-$number.md") -Encoding UTF8
    }
    @(
        '# 含内部上下文的旧档',
        '',
        '## Session Info',
        '- Session ID: legacy-internal-context',
        '- Created At: 2026-08-06T01:00:00Z',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '<codex_internal_context source="goal">hidden state</codex_internal_context>',
        '',
        '### Turn 2 - You',
        '',
        '可见用户消息',
        '',
        '### Turn 3 - Codex',
        '',
        '可见助手消息'
    ) | Set-Content -LiteralPath (Join-Path $projectRoot 'session-records/含内部上下文的旧档.md') -Encoding UTF8
    $script = Join-Path $PSScriptRoot '../.agents/skills/project-session-log/scripts/build-session-log.ps1'
    & $script -ProjectRoot $projectRoot
    & $script -ProjectRoot $projectRoot
    $timeline = Get-Content -Raw -Encoding UTF8 (Join-Path $projectRoot '.project-session/log/timeline.md')
    Assert-True ($timeline.IndexOf('请说明 UpToDate 的检索策略。') -lt $timeline.IndexOf('帮我整理 Java 异常处理。')) '时间线未按时间排序'
    Assert-True ($timeline.IndexOf('创建较早但更新较晚') -lt $timeline.IndexOf('创建较晚但更新较早')) '时间线没有按会话创建时间排序'
    Assert-True (Test-Path -LiteralPath (Join-Path $projectRoot '.project-session/log/sessions/同名会话 (2).md')) '同名会话没有使用数字后缀'
    Assert-True $timeline.Contains('(sessions/同名会话%20%282%29.md)') '同名会话的时间线链接没有正确编码'
    $legacyInternalSession = Get-Content -Raw -Encoding UTF8 (Join-Path $projectRoot '.project-session/log/sessions/含内部上下文的旧档.md')
    Assert-True (-not $legacyInternalSession.Contains('<codex_internal_context')) '时间线派生记录泄漏内部上下文'
    Assert-True $legacyInternalSession.Contains('可见用户消息') '时间线派生记录丢失可见用户消息'
    $entryCount = [regex]::Matches($timeline, '(?m)^- \[请说明 UpToDate 的检索策略。\]').Count
    Assert-True ($entryCount -eq 1) '会话条目重复'
    $session = Get-Content -Raw -Encoding UTF8 (Join-Path $projectRoot '.project-session/log/sessions/请说明 UpToDate 的检索策略。.md')
    Assert-True $session.Contains('请说明 UpToDate') '未保留用户原文'
    Assert-True $session.Contains('先明确临床问题') '未保留助手原文'
    $plainSession = Get-Content -Raw -Encoding UTF8 (Join-Path $projectRoot '.project-session/log/sessions/会话原文.md')
    Assert-True $plainSession.Contains('无法解析为 JSONL') '未保留纯文本归档'
    $idNamed = @(Get-ChildItem -LiteralPath (Join-Path $projectRoot '.project-session/log/sessions') -File | Where-Object Name -Match '^2026-08-08-\d{6}-[a-z]\.md$')
    Assert-True ($idNamed.Count -eq 0) '派生会话文档仍使用会话 ID 命名'
    $legacyCopy = Join-Path $projectRoot '.project-session/legacy-imports/旧会话导入-旧时间线副本.md'
    Assert-True (Test-Path -LiteralPath $legacyCopy) '旧 ID 命名副本没有迁移为可辨认名称'
    $apiLegacyCopy = Join-Path $projectRoot '.project-session/legacy-imports/请辨认 API 导入会话。-旧时间线副本.md'
    Assert-True (Test-Path -LiteralPath $apiLegacyCopy) 'API 导入副本没有使用首条用户内容命名'
    $blocked = $false
    try {
        & $script -ProjectRoot $projectRoot -SessionRecordsPath ([IO.Path]::GetTempPath())
    } catch { $blocked = $true }
    Assert-True $blocked '允许读取项目外归档路径'
} finally {
    if (Test-Path -LiteralPath $projectRoot) { Remove-Item -LiteralPath $projectRoot -Recurse -Force }
}
