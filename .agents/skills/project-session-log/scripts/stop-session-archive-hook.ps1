param(
    [string]$ProjectRoot,
    [string]$ArchiveScript,
    [string]$LogScript,
    [string]$SyncScript = 'C:\Users\Smart_Chen\.codex\scripts\sync-codex-session-records.ps1',
    [string[]]$SearchRoot,
    [switch]$SkipSync
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'
[Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
[Console]::InputEncoding = [Text.UTF8Encoding]::new($false)

function Write-HookResult {
    param([string]$Message)

    $json = [pscustomobject]@{ systemMessage = $Message } | ConvertTo-Json -Compress
    [Console]::Out.Write($json)
}

function Get-InputField {
    param($Object, [string]$Name)

    $property = $Object.PSObject.Properties[$Name]
    if ($null -eq $property -or $null -eq $property.Value) {
        return ''
    }

    return [string]$property.Value
}

try {
    $archiveJson = ''
    $rawInput = ''
    $rawInput = [Console]::In.ReadToEnd().TrimStart([char]0xFEFF).Trim()
    if ([string]::IsNullOrWhiteSpace($rawInput)) {
        throw 'Hook input is empty.'
    }

    $hookInput = $rawInput | ConvertFrom-Json
    if ((Get-InputField -Object $hookInput -Name 'hook_event_name') -ne 'Stop') {
        throw 'Unexpected hook event.'
    }

    if ([string]::IsNullOrWhiteSpace($ProjectRoot)) {
        $ProjectRoot = [IO.Path]::GetFullPath((Join-Path $PSScriptRoot '..\..\..\..'))
    }

    if ([string]::IsNullOrWhiteSpace($ArchiveScript)) {
        $ArchiveScript = Join-Path $PSScriptRoot 'ensure-project-session-archive.ps1'
    }
    if ([string]::IsNullOrWhiteSpace($LogScript)) {
        $LogScript = Join-Path $PSScriptRoot 'build-session-log.ps1'
    }
    $sessionId = Get-InputField -Object $hookInput -Name 'session_id'
    $transcriptPath = Get-InputField -Object $hookInput -Name 'transcript_path'
    $lastAssistantMessage = Get-InputField -Object $hookInput -Name 'last_assistant_message'
    $arguments = @(
        '-NoProfile',
        '-ExecutionPolicy', 'Bypass',
        '-File', $ArchiveScript,
        '-ProjectRoot', $ProjectRoot,
        '-SessionId', $sessionId,
        '-SyncScript', $SyncScript
    )
    if (-not [string]::IsNullOrWhiteSpace($transcriptPath)) {
        $arguments += @('-TranscriptPath', $transcriptPath)
    }
    if (-not [string]::IsNullOrWhiteSpace($lastAssistantMessage)) {
        $messageBytes = [Text.Encoding]::UTF8.GetBytes($lastAssistantMessage)
        $arguments += @('-LastAssistantMessageBase64', [Convert]::ToBase64String($messageBytes))
    }
    if ($SkipSync) {
        $arguments += '-SkipSync'
    }
    if ($null -ne $SearchRoot -and $SearchRoot.Count -gt 0) {
        $arguments += '-SearchRoot'
        $arguments += $SearchRoot[0]
    }

    $archiveJson = & powershell.exe @arguments | Out-String
    $archive = $archiveJson | ConvertFrom-Json
    $timelineError = ''
    if ($archive.messageVerified -and $archive.status -in @('healthy', 'degraded')) {
        if (-not (Test-Path -LiteralPath $LogScript -PathType Leaf)) {
            $timelineError = '时间线脚本不存在。'
        } else {
            $logOutput = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $LogScript -ProjectRoot $ProjectRoot 2>&1 | Out-String
            if ($LASTEXITCODE -ne 0) { $timelineError = $logOutput.Trim() }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($timelineError) -and $archive.messageVerified) {
        Write-HookResult -Message ("会话归档已落盘（时间线更新异常）：" + [string]$archive.targetFile + "；" + $timelineError)
    } elseif ($archive.status -eq 'healthy') {
        Write-HookResult -Message ("会话归档已落盘：" + [string]$archive.targetFile)
    } elseif ($archive.status -eq 'degraded' -and $archive.messageVerified) {
        Write-HookResult -Message ("会话归档已落盘（全局同步异常）：" + [string]$archive.targetFile)
    } else {
        Write-HookResult -Message ("会话归档未确认：" + [string]$archive.error)
    }
} catch {
    Write-HookResult -Message ("会话归档未确认：" + $_.Exception.Message)
}
