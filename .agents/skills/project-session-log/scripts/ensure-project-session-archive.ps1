param(
    [Parameter(Mandatory = $true)]
    [string]$ProjectRoot,

    [Parameter(Mandatory = $true)]
    [string]$SessionId,

    [string]$TranscriptPath,
    [string]$LastAssistantMessage,
    [string]$LastAssistantMessageBase64,
    [string]$SourceArchivePath,
    [string[]]$SearchRoot,
    [string]$SyncScript = 'C:\Users\Smart_Chen\.codex\scripts\sync-codex-session-records.ps1',
    [int]$WaitSeconds = 8,
    [switch]$SkipSync
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

if (-not [string]::IsNullOrWhiteSpace($LastAssistantMessageBase64)) {
    $LastAssistantMessage = [Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($LastAssistantMessageBase64))
}

function Get-MessageText {
    param($Content)

    $parts = New-Object System.Collections.Generic.List[string]
    foreach ($item in @($Content)) {
        if ($null -eq $item) {
            continue
        }

        $property = $item.PSObject.Properties['text']
        if ($null -ne $property -and -not [string]::IsNullOrWhiteSpace([string]$property.Value)) {
            [void]$parts.Add(([string]$property.Value).Replace("`0", '').TrimEnd())
        }
    }

    return ($parts -join [Environment]::NewLine).Trim()
}

function Test-IsInjectedUserText {
    param([string]$Text)

    return $Text.StartsWith('# AGENTS.md instructions') -or
        $Text.StartsWith('# Context from my IDE') -or
        $Text.StartsWith('<environment_context>') -or
        $Text.StartsWith('<codex_internal_context') -or
        $Text.StartsWith('<app-context>') -or
        $Text.StartsWith('<skills_instructions>') -or
        $Text.StartsWith('<permissions instructions>') -or
        $Text.StartsWith('<collaboration_mode>') -or
        $Text.StartsWith('<plugins_instructions>') -or
        $Text.StartsWith('<turn_aborted>')
}

function Get-ThreadTitle {
    param([string]$Id)

    $indexPath = Join-Path $env:USERPROFILE '.codex\session_index.jsonl'
    if (-not (Test-Path -LiteralPath $indexPath)) {
        return ''
    }

    foreach ($line in Get-Content -LiteralPath $indexPath -Encoding UTF8) {
        if ([string]::IsNullOrWhiteSpace($line) -or $line.IndexOf($Id, [StringComparison]::OrdinalIgnoreCase) -lt 0) {
            continue
        }

        try {
            $item = $line | ConvertFrom-Json
            if ([string]$item.id -eq $Id -and -not [string]::IsNullOrWhiteSpace([string]$item.thread_name)) {
                return [string]$item.thread_name
            }
        } catch {
            continue
        }
    }

    return ''
}

function Get-FirstContentLine {
    param([string]$Text)

    foreach ($line in $Text -split "\r?\n") {
        $trimmed = $line.Trim()
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
            return $trimmed
        }
    }

    return 'untitled-session'
}

function Get-SafeFileNamePart {
    param([string]$Value)

    if ([string]::IsNullOrWhiteSpace($Value)) {
        return 'untitled-session'
    }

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
    if ($cleaned.Length -gt 80) {
        $cleaned = $cleaned.Substring(0, 80).Trim(' ', '.', '-')
    }

    if ([string]::IsNullOrWhiteSpace($cleaned)) {
        return 'untitled-session'
    }

    return $cleaned
}

function Get-ArchiveSessionId {
    param([string]$Path)

    if (-not (Test-Path -LiteralPath $Path)) {
        return ''
    }

    $header = (Get-Content -LiteralPath $Path -Encoding UTF8 -TotalCount 15) -join "`n"
    $match = [regex]::Match($header, '(?m)^- Session ID:\s*(\S+)\s*$')
    if ($match.Success) {
        return $match.Groups[1].Value
    }

    return ''
}

function Get-VisibleTurnCount {
    param([string]$Content)

    if ([string]::IsNullOrWhiteSpace($Content)) {
        return 0
    }

    $count = 0
    foreach ($match in [regex]::Matches($Content, '(?ms)^### Turn \d+ - (You|Codex)\r?\n\r?\n(.*?)(?=^### Turn \d+ - |\z)')) {
        if ($match.Groups[1].Value -eq 'You' -and (Test-IsInjectedUserText -Text $match.Groups[2].Value.Trim())) { continue }
        $count++
    }
    return $count
}

function Get-CanonicalTarget {
    param(
        [string]$Directory,
        [string]$Title,
        [string]$Id
    )

    $baseName = Get-SafeFileNamePart -Value $Title
    for ($number = 1; $number -le 999; $number++) {
        $suffix = if ($number -eq 1) { '' } else { " ($number)" }
        $candidate = Join-Path $Directory ($baseName + $suffix + '.md')
        if (-not (Test-Path -LiteralPath $candidate)) {
            return $candidate
        }

        if ((Get-ArchiveSessionId -Path $candidate) -eq $Id) {
            return $candidate
        }
    }

    throw 'No available title-based archive filename was found.'
}

function Get-ProjectSessionArchives {
    param([string]$Directory, [string]$Id)

    if (-not (Test-Path -LiteralPath $Directory)) { return @() }
    return @(Get-ChildItem -LiteralPath $Directory -File -Filter '*.md' | Where-Object {
        (Get-ArchiveSessionId -Path $_.FullName) -eq $Id
    })
}

function Get-AvailableLegacyPath {
    param([string]$Directory, [string]$BaseName)

    for ($number = 1; $number -le 999; $number++) {
        $suffix = if ($number -eq 1) { '' } else { " ($number)" }
        $candidate = Join-Path $Directory ($BaseName + $suffix + '.md')
        if (-not (Test-Path -LiteralPath $candidate)) { return $candidate }
    }
    throw 'No available legacy archive filename was found.'
}

function Move-SupersededProjectArchives {
    param([string]$Directory, [string]$CanonicalPath, [string]$Id, [string]$Project)

    $legacyDirectory = Join-Path $Project '.project-session\legacy-imports'
    foreach ($archive in @(Get-ProjectSessionArchives -Directory $Directory -Id $Id)) {
        if ($archive.FullName -eq $CanonicalPath) { continue }
        if (-not (Test-Path -LiteralPath $legacyDirectory)) {
            New-Item -ItemType Directory -Path $legacyDirectory -Force | Out-Null
        }
        $content = Get-Content -LiteralPath $archive.FullName -Raw -Encoding UTF8
        $heading = [regex]::Match($content, '(?m)^#\s+(.+)$')
        $oldTitle = if ($heading.Success) { $heading.Groups[1].Value.Trim() } else { $archive.BaseName }
        $legacyBaseName = (Get-SafeFileNamePart -Value $oldTitle) + '-旧标题归档'
        $legacyPath = Get-AvailableLegacyPath -Directory $legacyDirectory -BaseName $legacyBaseName
        Move-Item -LiteralPath $archive.FullName -Destination $legacyPath
    }
}

function Convert-TranscriptToMarkdown {
    param(
        [string]$Path,
        [string]$Id
    )

    $sessionMeta = $null
    $messages = New-Object System.Collections.Generic.List[object]

    foreach ($line in Get-Content -LiteralPath $Path -Encoding UTF8) {
        if ([string]::IsNullOrWhiteSpace($line)) {
            continue
        }

        try {
            $entry = $line | ConvertFrom-Json
        } catch {
            continue
        }

        if ($entry.type -eq 'session_meta') {
            $sessionMeta = $entry.payload
            continue
        }

        if ($entry.type -eq 'compacted') {
            $summary = [string]$entry.payload.message
            if ($messages.Count -gt 0) {
                $previous = $messages[$messages.Count - 1]
                if ($previous.role -eq 'assistant' -and
                    -not [string]::IsNullOrWhiteSpace($summary) -and
                    $summary.IndexOf([string]$previous.text, [StringComparison]::Ordinal) -ge 0) {
                    $messages.RemoveAt($messages.Count - 1)
                }
            }
            continue
        }

        if ($entry.type -ne 'response_item' -or $null -eq $entry.payload -or $entry.payload.type -ne 'message') {
            continue
        }

        $role = [string]$entry.payload.role
        if ($role -notin @('user', 'assistant')) {
            continue
        }

        $text = Get-MessageText -Content $entry.payload.content
        if ([string]::IsNullOrWhiteSpace($text)) {
            continue
        }

        if ($role -eq 'user' -and (Test-IsInjectedUserText -Text $text)) {
            continue
        }

        [void]$messages.Add([pscustomobject]@{ role = $role; text = $text })
    }

    if ($null -eq $sessionMeta -or $messages.Count -eq 0) {
        throw 'The transcript does not contain session metadata and visible messages.'
    }

    $title = Get-ThreadTitle -Id $Id
    if ([string]::IsNullOrWhiteSpace($title)) {
        $firstUser = $messages | Where-Object role -eq 'user' | Select-Object -First 1
        $title = if ($null -eq $firstUser) { 'untitled-session' } else { Get-FirstContentLine -Text $firstUser.text }
    }

    $cwd = [string]$sessionMeta.cwd
    $createdAt = [string]$sessionMeta.timestamp
    $updatedAt = (Get-Item -LiteralPath $Path).LastWriteTime.ToString('yyyy-MM-dd HH:mm:ss')
    $lines = New-Object System.Collections.Generic.List[string]
    [void]$lines.Add('# ' + $title)
    [void]$lines.Add('')
    [void]$lines.Add('## Session Info')
    [void]$lines.Add("- Session ID: $Id")
    [void]$lines.Add('- Created At: ' + $(if ([string]::IsNullOrWhiteSpace($createdAt)) { 'Not Recorded' } else { $createdAt }))
    [void]$lines.Add("- Updated At: $updatedAt")
    [void]$lines.Add('- Working Directory: ' + $(if ([string]::IsNullOrWhiteSpace($cwd)) { 'Not Recorded' } else { $cwd }))
    [void]$lines.Add('')
    [void]$lines.Add('## Transcript')
    [void]$lines.Add('')

    $turn = 0
    foreach ($message in $messages) {
        $turn++
        $label = if ($message.role -eq 'user') { 'You' } else { 'Codex' }
        [void]$lines.Add("### Turn $turn - $label")
        [void]$lines.Add('')
        [void]$lines.Add($message.text.TrimEnd())
        [void]$lines.Add('')
    }

    return [pscustomobject]@{
        Title = $title
        Content = (($lines -join [Environment]::NewLine).TrimEnd() + [Environment]::NewLine)
    }
}

function Find-SourceArchive {
    param([string]$Id)

    if (-not [string]::IsNullOrWhiteSpace($SourceArchivePath) -and (Test-Path -LiteralPath $SourceArchivePath)) {
        return (Resolve-Path -LiteralPath $SourceArchivePath).Path
    }

    foreach ($root in @($SearchRoot)) {
        if ([string]::IsNullOrWhiteSpace($root) -or -not (Test-Path -LiteralPath $root)) {
            continue
        }

        foreach ($file in Get-ChildItem -LiteralPath $root -File -Filter '*.md') {
            if ((Get-ArchiveSessionId -Path $file.FullName) -eq $Id) {
                return $file.FullName
            }
        }
    }

    return ''
}

$resolvedProject = [IO.Path]::GetFullPath($ProjectRoot).TrimEnd('\')
if (-not (Test-Path -LiteralPath $resolvedProject -PathType Container)) {
    throw "Project root does not exist: $resolvedProject"
}

$syncFailed = $false
$syncError = ''
if (-not $SkipSync) {
    if (-not (Test-Path -LiteralPath $SyncScript -PathType Leaf)) {
        $syncFailed = $true
        $syncError = 'The global sync script is missing.'
    } else {
        $syncOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $SyncScript -Force 2>&1 | Out-String
        if ($LASTEXITCODE -ne 0) {
            $syncFailed = $true
            $syncError = $syncOutput.Trim()
        }
    }
}

$recordsRoot = Join-Path $resolvedProject 'session-records'
if (-not (Test-Path -LiteralPath $recordsRoot)) {
    New-Item -ItemType Directory -Path $recordsRoot -Force | Out-Null
}

if ([string]::IsNullOrWhiteSpace($TranscriptPath) -or -not (Test-Path -LiteralPath $TranscriptPath)) {
    $sessionsRoot = Join-Path $env:USERPROFILE '.codex\sessions'
    if (Test-Path -LiteralPath $sessionsRoot) {
        $match = Get-ChildItem -LiteralPath $sessionsRoot -Recurse -File -Filter ('*' + $SessionId + '*.jsonl') | Select-Object -First 1
        if ($null -ne $match) {
            $TranscriptPath = $match.FullName
        }
    }
}

$deadline = [DateTime]::UtcNow.AddSeconds([Math]::Max(0, $WaitSeconds))
$result = $null
$targetFile = $null
$preservedExisting = $false
do {
    $sourceMarkdown = Find-SourceArchive -Id $SessionId
    $usedNativeTranscript = -not [string]::IsNullOrWhiteSpace($TranscriptPath) -and (Test-Path -LiteralPath $TranscriptPath)
    if ($usedNativeTranscript) {
        $result = Convert-TranscriptToMarkdown -Path $TranscriptPath -Id $SessionId
    } elseif (-not [string]::IsNullOrWhiteSpace($sourceMarkdown)) {
        $content = Get-Content -LiteralPath $sourceMarkdown -Raw -Encoding UTF8
        $heading = [regex]::Match($content, '(?m)^#\s+(.+)$')
        if (-not $heading.Success) {
            throw 'The source archive has no title heading.'
        }
        $result = [pscustomobject]@{ Title = $heading.Groups[1].Value.Trim(); Content = $content }
    }

    if ($null -eq $result) {
        break
    }

    $desiredTitle = $result.Title
    $preservedExisting = $false
    if (-not $usedNativeTranscript) {
        $candidateTurnCount = Get-VisibleTurnCount -Content $result.Content
        $bestExistingContent = $null
        $bestExistingTurnCount = -1
        foreach ($archive in @(Get-ProjectSessionArchives -Directory $recordsRoot -Id $SessionId)) {
            $existingContent = Get-Content -LiteralPath $archive.FullName -Raw -Encoding UTF8
            $existingTurnCount = Get-VisibleTurnCount -Content $existingContent
            if ($existingTurnCount -gt $bestExistingTurnCount) {
                $bestExistingContent = $existingContent
                $bestExistingTurnCount = $existingTurnCount
            }
        }
        if ($bestExistingTurnCount -gt $candidateTurnCount) {
            $result = [pscustomobject]@{ Title = $desiredTitle; Content = $bestExistingContent }
            $preservedExisting = $true
        }
    }
    $targetFile = Get-CanonicalTarget -Directory $recordsRoot -Title $desiredTitle -Id $SessionId

    if ([string]::IsNullOrWhiteSpace($LastAssistantMessage) -or $result.Content.IndexOf($LastAssistantMessage.Trim(), [StringComparison]::Ordinal) -ge 0) {
        break
    }

    if ([DateTime]::UtcNow -lt $deadline) {
        Start-Sleep -Milliseconds 250
    }
} while ([DateTime]::UtcNow -lt $deadline)

if ($null -eq $result) {
    [pscustomobject]@{
        status = 'failed'
        sessionId = $SessionId
        targetFile = $null
        messageVerified = $false
        preservedExisting = $false
        error = 'No transcript or source archive was found for this session.'
    } | ConvertTo-Json -Compress
    exit 0
}

$targetFile = Get-CanonicalTarget -Directory $recordsRoot -Title $result.Title -Id $SessionId
$verified = [string]::IsNullOrWhiteSpace($LastAssistantMessage) -or $result.Content.IndexOf($LastAssistantMessage.Trim(), [StringComparison]::Ordinal) -ge 0
if ($verified) {
    [IO.File]::WriteAllText($targetFile, $result.Content, [Text.UTF8Encoding]::new($false))
    Move-SupersededProjectArchives -Directory $recordsRoot -CanonicalPath $targetFile -Id $SessionId -Project $resolvedProject
}
$status = if (-not $verified) { 'failed' } elseif ($syncFailed) { 'degraded' } else { 'healthy' }
$errorMessage = if (-not $verified) { 'The latest assistant message was not found in the archive.' } elseif ($syncFailed) { $syncError } else { $null }

[pscustomobject]@{
    status = $status
    sessionId = $SessionId
    targetFile = $targetFile
    messageVerified = $verified
    preservedExisting = $preservedExisting
    error = $errorMessage
} | ConvertTo-Json -Compress
