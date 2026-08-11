$ErrorActionPreference = 'Stop'

function Assert-True([bool] $Condition, [string] $Message) {
    if (-not $Condition) { throw $Message }
}

$projectRoot = Join-Path ([System.IO.Path]::GetTempPath()) ("session-context-test-" + [guid]::NewGuid())
try {
    New-Item -ItemType Directory -Force $projectRoot | Out-Null
    Copy-Item "$PSScriptRoot/fixtures/session-records" "$projectRoot/session-records" -Recurse
    @(
        '# 混合主题会话',
        '',
        '## Session Info',
        '- Session ID: context-mixed-session',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '请解释 UpToDate 的检索策略。',
        '',
        '### Turn 2 - Codex',
        '',
        '应先明确临床问题，再核对主题更新时间。',
        '',
        '### Turn 3 - You',
        '',
        '这段无关内容不得进入上下文：SECRET-JAVA-DETAIL。',
        '',
        '### Turn 4 - Codex',
        '',
        '这段无关回答也不得进入上下文：SECRET-ANSWER.'
    ) | Set-Content -LiteralPath (Join-Path $projectRoot 'session-records/混合主题会话.md') -Encoding UTF8
    $script = Join-Path $PSScriptRoot '../.agents/skills/project-session-context/scripts/collect-session-context.ps1'
    & $script -ProjectRoot $projectRoot -Prompt '整理 UpToDate 的检索策略'
    $contextPath = Join-Path $projectRoot '.project-session/context/current-context.md'
    Assert-True (Test-Path -LiteralPath $contextPath) '未生成上下文文件'
    $context = Get-Content -Raw -Encoding UTF8 $contextPath
    Assert-True $context.Contains('2026-08-08-090000-a.jsonl') '缺少相关会话来源'
    Assert-True (-not $context.Contains('Java 异常处理')) '包含无关会话原文'
    Assert-True $context.Contains('请解释 UpToDate 的检索策略。') '缺少命中的用户消息'
    Assert-True $context.Contains('应先明确临床问题') '缺少与命中问题配对的助手回答'
    Assert-True (-not $context.Contains('SECRET-JAVA-DETAIL')) '命中会话中的无关用户消息被整份注入'
    Assert-True (-not $context.Contains('SECRET-ANSWER')) '命中会话中的无关助手消息被整份注入'
    Assert-True ($context.Length -lt 10000) '上下文提取结果未限制体积'
    & $script -ProjectRoot $projectRoot -Prompt '检查临床检索是否完整'
    $semanticContext = Get-Content -Raw -Encoding UTF8 $contextPath
    Assert-True $semanticContext.Contains('请解释 UpToDate 的检索策略。') '中文相关短语因非完全匹配而漏检'
    $blocked = $false
    try {
        & $script -ProjectRoot $projectRoot -Prompt 'UpToDate' -SessionRecordsPath ([IO.Path]::GetTempPath())
    } catch { $blocked = $true }
    Assert-True $blocked '允许读取项目外归档路径'
} finally {
    if (Test-Path -LiteralPath $projectRoot) { Remove-Item -LiteralPath $projectRoot -Recurse -Force }
}
