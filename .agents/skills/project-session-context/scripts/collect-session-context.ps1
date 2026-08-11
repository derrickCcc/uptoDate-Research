param(
    [Parameter(Mandatory = $true)]
    [string] $ProjectRoot,
    [Parameter(Mandatory = $true)]
    [string] $Prompt,
    [string] $SessionRecordsPath,
    [int] $MaxRelatedSessions = 3,
    [int] $MaxExcerptsPerSession = 3,
    [int] $MaxExcerptChars = 700
)

$ErrorActionPreference = 'Stop'

function Resolve-ProjectPath([string] $Path) {
    return [IO.Path]::GetFullPath($Path).TrimEnd('\')
}

function Assert-InProject([string] $Project, [string] $Candidate) {
    $projectPath = Resolve-ProjectPath $Project
    $candidatePath = [IO.Path]::GetFullPath($Candidate).TrimEnd('\')
    if ($candidatePath -ne $projectPath -and -not $candidatePath.StartsWith($projectPath + '\', [StringComparison]::OrdinalIgnoreCase)) {
        throw "归档路径必须位于当前项目内：$Candidate"
    }
}

function Get-RelativePath([string] $Project, [string] $Target) {
    $base = [Uri]((Resolve-ProjectPath $Project) + '\')
    $uri = [Uri]([IO.Path]::GetFullPath($Target))
    return [Uri]::UnescapeDataString($base.MakeRelativeUri($uri).ToString()).Replace('/', '\')
}

function Get-MessageObjects([string] $RawText) {
    $markdownMatches = [regex]::Matches($RawText, '(?ms)^### Turn \d+ - (You|Codex)\r?\n\r?\n(.*?)(?=^### Turn \d+ - |\z)')
    if ($markdownMatches.Count -gt 0) {
        $markdownMessages = @()
        foreach ($match in $markdownMatches) {
            $role = if ($match.Groups[1].Value -eq 'You') { 'user' } else { 'assistant' }
            $content = $match.Groups[2].Value.Trim()
            if ($role -eq 'user' -and (Test-IsInjectedUserContent $content)) { continue }
            $markdownMessages += [pscustomobject]@{ role = $role; content = $content }
        }
        return $markdownMessages
    }

    $messages = @()
    $wholeParsed = $null
    try { $wholeParsed = $RawText | ConvertFrom-Json } catch { $wholeParsed = $null }
    if ($wholeParsed -is [Array]) {
        foreach ($entry in $wholeParsed) {
            if ($null -ne $entry.role -and $null -ne $entry.content) { $messages += $entry }
        }
    } elseif ($null -ne $wholeParsed -and $null -ne $wholeParsed.role -and $null -ne $wholeParsed.content) {
        $messages += $wholeParsed
    }
    if ($messages.Count -gt 0) { return $messages }

    foreach ($line in ($RawText -split "`r?`n")) {
        if ([String]::IsNullOrWhiteSpace($line)) { continue }
        try {
            $entry = $line | ConvertFrom-Json
            if ($null -ne $entry.role -and $null -ne $entry.content) { $messages += $entry }
        } catch { }
    }
    if ($messages.Count -eq 0 -and -not [String]::IsNullOrWhiteSpace($RawText)) {
        $messages += [pscustomobject]@{ role = 'unknown'; content = $RawText.Trim() }
    }
    return $messages
}

function Get-MessageText($Message) {
    if ($Message.content -is [String]) { return [string]$Message.content }
    try { return ($Message.content | ConvertTo-Json -Depth 8 -Compress) } catch { return [string]$Message.content }
}

function Test-IsInjectedUserContent([string] $Content) {
    return $Content.StartsWith('# AGENTS.md instructions') -or
        $Content.StartsWith('# Context from my IDE') -or
        $Content.StartsWith('<environment_context>') -or
        $Content.StartsWith('<codex_internal_context') -or
        $Content.StartsWith('<app-context>') -or
        $Content.StartsWith('<skills_instructions>') -or
        $Content.StartsWith('<permissions instructions>') -or
        $Content.StartsWith('<collaboration_mode>') -or
        $Content.StartsWith('<plugins_instructions>') -or
        $Content.StartsWith('<turn_aborted>')
}

function Get-TermHits([string] $Text, $Terms) {
    return @($Terms | Where-Object { $Text.IndexOf($_, [StringComparison]::OrdinalIgnoreCase) -ge 0 } | Select-Object -Unique)
}

function Get-Excerpt([string] $Text, $Terms, [int] $Limit) {
    $cleaned = $Text.Trim()
    if ($cleaned.Length -le $Limit) { return $cleaned }

    $firstHit = -1
    foreach ($term in @($Terms)) {
        $index = $cleaned.IndexOf($term, [StringComparison]::OrdinalIgnoreCase)
        if ($index -ge 0 -and ($firstHit -lt 0 -or $index -lt $firstHit)) { $firstHit = $index }
    }
    if ($firstHit -lt 0) { $firstHit = 0 }
    $start = [Math]::Max(0, $firstHit - [Math]::Floor($Limit / 3))
    if ($start + $Limit -gt $cleaned.Length) { $start = $cleaned.Length - $Limit }
    $excerpt = $cleaned.Substring($start, $Limit).Trim()
    if ($start -gt 0) { $excerpt = '[...省略...]' + $excerpt }
    if ($start + $Limit -lt $cleaned.Length) { $excerpt += '[...省略...]' }
    return $excerpt
}

$projectPath = Resolve-ProjectPath $ProjectRoot
if (-not (Test-Path -LiteralPath $projectPath -PathType Container)) {
    throw "当前项目目录不存在：$ProjectRoot"
}

$recordsRoot = if ([String]::IsNullOrWhiteSpace($SessionRecordsPath)) {
    Join-Path $projectPath 'session-records'
} else {
    Assert-InProject $projectPath $SessionRecordsPath
    [IO.Path]::GetFullPath($SessionRecordsPath)
}
$outputPath = Join-Path $projectPath '.project-session/context/current-context.md'
$outputDirectory = Split-Path -Parent $outputPath
New-Item -ItemType Directory -Force $outputDirectory | Out-Null

if (-not (Test-Path -LiteralPath $recordsRoot -PathType Container)) {
    @('# 新会话历史上下文', '', '无可用历史会话。') | Set-Content -LiteralPath $outputPath -Encoding UTF8
    return
}

$keywords = @()
$keywords += [regex]::Matches($Prompt, '[A-Za-z0-9][A-Za-z0-9_-]{1,}') | ForEach-Object { $_.Value.ToLowerInvariant() }
$stopTerms = @('请你', '帮我', '进行', '确保', '已经', '完全', '当前', '这个', '那个', '一个', '我们', '你们', '需要', '可以', '是否', '检查', '继续', '确认', '内容', '问题', '相关', '满足', '整理')
foreach ($match in [regex]::Matches($Prompt, '[\u4e00-\u9fff]{2,}')) {
    $sequence = $match.Value
    for ($size = 2; $size -le [Math]::Min(4, $sequence.Length); $size++) {
        for ($start = 0; $start -le $sequence.Length - $size; $start++) {
            $term = $sequence.Substring($start, $size)
            if ($term -notin $stopTerms) { $keywords += $term }
        }
    }
}
$keywords = @($keywords | Where-Object { -not [String]::IsNullOrWhiteSpace($_) } | Select-Object -Unique)
$files = @(Get-ChildItem -LiteralPath $recordsRoot -File -Recurse | Sort-Object LastWriteTimeUtc, Name)

if ($files.Count -eq 0) {
    @('# 新会话历史上下文', '', '无可用历史会话。') | Set-Content -LiteralPath $outputPath -Encoding UTF8
    return
}

$sessions = @()
foreach ($file in $files) {
    $raw = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
    $messages = @(Get-MessageObjects $raw)
    $source = Get-RelativePath $projectPath $file.FullName
    $messageRows = @()
    for ($index = 0; $index -lt $messages.Count; $index++) {
        $message = $messages[$index]
        $content = Get-MessageText $message
        if ([string]$message.role -eq 'user' -and (Test-IsInjectedUserContent $content)) { continue }
        $messageRows += [pscustomobject]@{
            Index = $index
            Role = [string]$message.role
            Content = $content
            HitTerms = @(Get-TermHits $content $keywords)
        }
    }

    $selectedIndexes = New-Object 'System.Collections.Generic.HashSet[int]'
    $hits = @()
    foreach ($row in $messageRows) {
        if ($row.HitTerms.Count -eq 0) { continue }
        [void]$selectedIndexes.Add([int]$row.Index)
        $hits += $row.HitTerms
        if ($row.Role -eq 'user') {
            $partner = $messageRows | Where-Object { $_.Index -gt $row.Index -and $_.Role -eq 'assistant' } | Select-Object -First 1
        } else {
            $partner = $messageRows | Where-Object { $_.Index -lt $row.Index -and $_.Role -eq 'user' } | Select-Object -Last 1
        }
        if ($null -ne $partner) { [void]$selectedIndexes.Add([int]$partner.Index) }
    }

    $selectedMessages = @($messageRows | Where-Object { $selectedIndexes.Contains([int]$_.Index) } | Sort-Object Index | Select-Object -First $MaxExcerptsPerSession)
    $sessions += [pscustomobject]@{
        Id = [IO.Path]::GetFileNameWithoutExtension($file.Name)
        Timestamp = $file.LastWriteTimeUtc.ToString('o')
        Source = $source
        Messages = $selectedMessages
        HitTerms = @($hits | Select-Object -Unique)
        HitCount = @($messageRows | Where-Object { $_.HitTerms.Count -gt 0 }).Count
    }
}

$related = @($sessions | Where-Object { $_.HitTerms.Count -gt 0 } | Sort-Object @{ Expression = 'HitCount'; Descending = $true }, @{ Expression = 'Timestamp'; Descending = $true } | Select-Object -First $MaxRelatedSessions)
$lines = @('# 新会话历史上下文', '', "当前 prompt：$Prompt", '', '## 使用说明', '', '以下内容只来自当前项目的历史归档。历史事实与当前推断必须分开；脚本不会替代当前 agent 对相关会话的总结。', '', '## 相关历史片段')
if ($related.Count -eq 0) {
    $lines += ''
    $lines += '没有命中当前 prompt 的历史片段。'
} else {
    foreach ($session in $related) {
        $lines += ''
        $lines += "### $($session.Id)"
        $lines += "来源：$($session.Source)"
        $lines += "命中术语：$([string]::Join(', ', $session.HitTerms))"
        foreach ($message in $session.Messages) {
            $role = [string]$message.Role
            $content = Get-Excerpt $message.Content $message.HitTerms $MaxExcerptChars
            $lines += "[$role]"
            $lines += $content
        }
    }
}

$lines += ''
$lines += '## 全部历史会话索引'
foreach ($session in $sessions) {
    $terms = if ($session.HitTerms.Count -gt 0) { [string]::Join(', ', $session.HitTerms) } else { '无命中' }
    $lines += "- $($session.Id) | 来源：$($session.Source) | 文件时间（UTC）：$($session.Timestamp) | 命中：$terms"
}
$lines += ''
$lines += '## 当前 agent 待整理字段'
$lines += '- 历史明确事实：'
$lines += '- 与当前 prompt 的关系：'
$lines += '- 冲突或不确定项：'
$lines += '- 未决研究问题：'

$lines | Set-Content -LiteralPath $outputPath -Encoding UTF8
