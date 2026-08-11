param(
    [Parameter(Mandatory = $true)]
    [string] $ProjectRoot,
    [string] $SessionRecordsPath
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
            if ($role -eq 'user' -and (Test-IsInjectedUserContent $content)) {
                continue
            }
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

function Get-MessageTimestamp($Messages, [DateTime] $Fallback) {
    foreach ($message in $Messages) {
        if ($null -eq $message.timestamp) { continue }
        $parsed = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse([string]$message.timestamp, [ref]$parsed)) {
            return $parsed.UtcDateTime
        }
    }
    return $Fallback
}

function Get-ArchiveSessionId([string] $RawText, [string] $Fallback) {
    $match = [regex]::Match($RawText, '(?m)^- Session ID:\s*(\S+)\s*$')
    if ($match.Success) { return $match.Groups[1].Value }
    return $Fallback
}

function Get-ArchiveTimestamp([string] $RawText, [DateTime] $Fallback) {
    foreach ($field in @('Created At', 'Updated At')) {
        $match = [regex]::Match($RawText, '(?m)^- ' + [regex]::Escape($field) + ':\s*(.+?)\s*$')
        if (-not $match.Success -or $match.Groups[1].Value -eq 'Not Recorded') { continue }
        $parsed = [DateTime]::MinValue
        if ([DateTime]::TryParse($match.Groups[1].Value, [ref]$parsed)) { return $parsed.ToUniversalTime() }
    }
    return $Fallback
}

function Get-FirstUserExcerpt($Messages) {
    foreach ($message in $Messages) {
        if ([string]$message.role -ne 'user') { continue }
        if (Test-IsInjectedUserContent (Get-MessageText $message)) { continue }
        $text = (Get-MessageText $message) -replace '\s+', ' '
        $text = $text.Trim()
        if ($text.Length -gt 80) { return $text.Substring(0, 80) + '...' }
        return $text
    }
    return '未找到用户输入'
}

function Get-ArchiveTitle([string] $RawText, $Messages) {
    $heading = [regex]::Match($RawText, '(?m)^#\s+(.+?)\s*$')
    if ($heading.Success) { return $heading.Groups[1].Value.Trim() }

    foreach ($message in $Messages) {
        if ([string]$message.role -ne 'user') { continue }
        if (Test-IsInjectedUserContent (Get-MessageText $message)) { continue }
        foreach ($line in ((Get-MessageText $message) -split "`r?`n")) {
            if (-not [String]::IsNullOrWhiteSpace($line)) { return $line.Trim() }
        }
    }

    return '未命名会话'
}

function Get-SafeFileNamePart([string] $Value) {
    $builder = New-Object Text.StringBuilder
    $invalidChars = [IO.Path]::GetInvalidFileNameChars()
    foreach ($char in $Value.Trim().ToCharArray()) {
        if ($invalidChars -contains $char) {
            [void]$builder.Append('-')
        } elseif (-not [char]::IsControl($char)) {
            [void]$builder.Append($char)
        }
    }

    $cleaned = [regex]::Replace($builder.ToString(), '\s+', ' ').Trim(' ', '.', '-')
    $cleaned = [regex]::Replace($cleaned, '-{2,}', '-')
    if ($cleaned.Length -gt 80) { $cleaned = $cleaned.Substring(0, 80).Trim(' ', '.', '-') }
    if ([String]::IsNullOrWhiteSpace($cleaned)) { return '未命名会话' }
    return $cleaned
}

function Get-AvailablePath([string] $Directory, [string] $BaseName) {
    for ($number = 1; $number -le 999; $number++) {
        $suffix = if ($number -eq 1) { '' } else { " ($number)" }
        $candidate = Join-Path $Directory ($BaseName + $suffix + '.md')
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    throw "无法为会话记录分配文件名：$BaseName"
}

function Get-MarkdownLinkFileName([string] $FileName) {
    return $FileName.Replace('%', '%25').Replace(' ', '%20').Replace('(', '%28').Replace(')', '%29').Replace('#', '%23').Replace('?', '%3F')
}

function Get-LegacyRecordTitle([string] $RawText, $Messages) {
    $sourceMatch = [regex]::Match($RawText, '(?m)^- 原始来源：.*[\\/](.+?)\.(?:md|jsonl)\s*$')
    if ($sourceMatch.Success) {
        $sourceTitle = $sourceMatch.Groups[1].Value.Trim()
        if ($sourceTitle -notmatch '^[0-9a-f]{8}-[0-9a-f-]{27,}') { return $sourceTitle }
    }

    $userMatch = [regex]::Match($RawText, '(?ms)^## 用户输入（原文）\s*\r?\n\r?\n(.+?)(?=^## |\z)')
    if ($userMatch.Success) {
        foreach ($line in ($userMatch.Groups[1].Value -split "`r?`n")) {
            if (-not [String]::IsNullOrWhiteSpace($line)) { return $line.Trim() }
        }
    }

    $importedUserMatch = [regex]::Match($RawText, '(?ms)^#### 用户\s*\r?\n\r?\n(.+?)(?=^#### |^### Turn |\z)')
    if ($importedUserMatch.Success) {
        foreach ($line in ($importedUserMatch.Groups[1].Value -split "`r?`n")) {
            if (-not [String]::IsNullOrWhiteSpace($line)) { return $line.Trim() }
        }
    }

    $excerpt = Get-FirstUserExcerpt $Messages
    if ($excerpt -ne '未找到用户输入') { return $excerpt }
    return '历史会话'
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
$logRoot = Join-Path $projectPath '.project-session/log'
$sessionsDirectory = Join-Path $logRoot 'sessions'
$timelinePath = Join-Path $logRoot 'timeline.md'
New-Item -ItemType Directory -Force $sessionsDirectory | Out-Null

$files = @()
if (Test-Path -LiteralPath $recordsRoot -PathType Container) {
    $files = @(Get-ChildItem -LiteralPath $recordsRoot -File -Recurse | Sort-Object LastWriteTimeUtc, Name)
}

$sessions = @()
$usedNames = @{}
$expectedSessionPaths = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
foreach ($file in $files) {
    $raw = Get-Content -LiteralPath $file.FullName -Raw -Encoding UTF8
    $messages = @(Get-MessageObjects $raw)
    $timestamp = Get-ArchiveTimestamp $raw (Get-MessageTimestamp $messages $file.LastWriteTimeUtc)
    $id = Get-ArchiveSessionId $raw ([IO.Path]::GetFileNameWithoutExtension($file.Name))
    $title = Get-ArchiveTitle $raw $messages
    $baseName = Get-SafeFileNamePart $title
    $nameKey = $baseName.ToLowerInvariant()
    $nameNumber = if ($usedNames.ContainsKey($nameKey)) { [int]$usedNames[$nameKey] + 1 } else { 1 }
    $usedNames[$nameKey] = $nameNumber
    $fileName = $baseName + $(if ($nameNumber -eq 1) { '' } else { " ($nameNumber)" }) + '.md'
    $sessionPath = Join-Path $sessionsDirectory $fileName
    [void]$expectedSessionPaths.Add([IO.Path]::GetFullPath($sessionPath))
    $source = Get-RelativePath $projectPath $file.FullName
    $recordLines = @(
        "# 会话：$title",
        '',
        "- 时间（UTC）：$($timestamp.ToString('o'))",
        "- 会话标识：$id",
        "- 原始来源：$source",
        '- 记录范围：原始归档未包含工具调用、命令输出及内部事件。',
        ''
    )
    foreach ($message in $messages) {
        $role = [string]$message.role
        if ($role -eq 'user' -and (Test-IsInjectedUserContent (Get-MessageText $message))) { continue }
        $heading = switch ($role) {
            'user' { '## 用户输入（原文）' }
            'assistant' { '## AI 行动与回答（原文）' }
            default { '## 未分类可见记录（原文）' }
        }
        $recordLines += $heading
        $recordLines += ''
        $recordLines += Get-MessageText $message
        $recordLines += ''
    }
    $recordLines += '## 研究索引'
    $recordLines += ''
    $recordLines += '- 用户目标：由本会话首条用户输入界定。'
    $recordLines += '- 使用的资料/依据：仅以原始归档可见内容为准。'
    $recordLines += '- 形成的理解或结论：由后续研究整理补充，不替代原文。'
    $recordLines += '- 不确定性与错误修正：以用户确认或纠正的原文为准。'
    $recordLines += '- 下一步研究问题：由后续用户输入或明确计划补充。'
    $recordLines | Set-Content -LiteralPath $sessionPath -Encoding UTF8
    $sessions += [pscustomobject]@{
        Id = $id
        Title = $title
        FileName = $fileName
        Timestamp = $timestamp
        FirstUserExcerpt = Get-FirstUserExcerpt $messages
    }
}

$legacyDirectory = Join-Path $projectPath '.project-session/legacy-imports'
foreach ($oldFile in @(Get-ChildItem -LiteralPath $sessionsDirectory -File -Filter '*.md')) {
    if ($expectedSessionPaths.Contains([IO.Path]::GetFullPath($oldFile.FullName))) { continue }
    if (-not (Test-Path -LiteralPath $legacyDirectory)) {
        New-Item -ItemType Directory -Force $legacyDirectory | Out-Null
    }
    $oldRaw = Get-Content -LiteralPath $oldFile.FullName -Raw -Encoding UTF8
    $oldMessages = @(Get-MessageObjects $oldRaw)
    $legacyBaseName = Get-SafeFileNamePart ((Get-LegacyRecordTitle $oldRaw $oldMessages) + '-旧时间线副本')
    $legacyPath = Get-AvailablePath $legacyDirectory $legacyBaseName
    Move-Item -LiteralPath $oldFile.FullName -Destination $legacyPath
}


if (Test-Path -LiteralPath $legacyDirectory) {
    foreach ($legacyFile in @(Get-ChildItem -LiteralPath $legacyDirectory -File -Filter '*.md')) {
        if ($legacyFile.BaseName -notmatch '^(?:[0-9a-f]{8}-[0-9a-f-]{27,}|未找到用户输入-旧时间线副本)') { continue }
        $legacyRaw = Get-Content -LiteralPath $legacyFile.FullName -Raw -Encoding UTF8
        $legacyMessages = @(Get-MessageObjects $legacyRaw)
        $readableBaseName = Get-SafeFileNamePart ((Get-LegacyRecordTitle $legacyRaw $legacyMessages) + '-旧时间线副本')
        $readablePath = Get-AvailablePath $legacyDirectory $readableBaseName
        Move-Item -LiteralPath $legacyFile.FullName -Destination $readablePath
    }
}

$timelineLines = @(
    '# 项目会话研究时间线',
    '',
    '> 范围：原始归档未包含工具调用、命令输出及内部事件。',
    '> 原文记录位于 `sessions/`；本时间线只提供按时间顺序的研究索引。',
    ''
)
if ($sessions.Count -eq 0) {
    $timelineLines += '当前没有可整理的历史会话。'
} else {
    foreach ($session in ($sessions | Sort-Object Timestamp, Id)) {
        $linkFileName = Get-MarkdownLinkFileName $session.FileName
        $timelineLines += "- [$($session.Title)](sessions/$linkFileName) | $($session.Timestamp.ToString('o')) | 会话标识：$($session.Id) | 状态：已从归档整理 | $($session.FirstUserExcerpt)"
    }
}
$timelineLines | Set-Content -LiteralPath $timelinePath -Encoding UTF8
