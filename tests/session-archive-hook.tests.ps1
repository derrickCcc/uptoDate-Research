$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$archiveScript = Join-Path $projectRoot '.agents\skills\project-session-log\scripts\ensure-project-session-archive.ps1'
$hookScript = Join-Path $projectRoot '.agents\skills\project-session-log\scripts\stop-session-archive-hook.ps1'
$hooksConfigPath = Join-Path $projectRoot '.codex\hooks.json'

function Assert-True {
    param([bool]$Condition, [string]$Message)
    if (-not $Condition) {
        throw $Message
    }
}

function New-TestRoot {
    $path = Join-Path ([IO.Path]::GetTempPath()) ('project-session-hook-' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path (Join-Path $path 'session-records') -Force | Out-Null
    return $path
}

function Invoke-ArchiveTest {
    param([string]$Root, [string]$SessionId, [string]$SearchRoot)
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $archiveScript `
        -ProjectRoot $Root -SessionId $SessionId -LastAssistantMessage '本轮结果已记录。' `
        -SearchRoot $SearchRoot -SkipSync | Out-String | ConvertFrom-Json
}

try {
    Assert-True (Test-Path -LiteralPath $archiveScript) 'archive script is missing'
    Assert-True (Test-Path -LiteralPath $hookScript) 'hook script is missing'
    Assert-True (Test-Path -LiteralPath $hooksConfigPath) 'hooks config is missing'

    $hooksConfig = Get-Content -LiteralPath $hooksConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($hooksConfig.PSObject.Properties.Name -contains 'hooks') 'hooks config root must contain hooks'
    Assert-True ($hooksConfig.PSObject.Properties.Name -notcontains 'Stop') 'Stop must be nested under hooks'
    Assert-True ($hooksConfig.hooks.Stop.Count -eq 1) 'hooks config must define one Stop matcher group'
    $configuredHandler = $hooksConfig.hooks.Stop[0].hooks[0]
    Assert-True ($configuredHandler.type -eq 'command') 'Stop hook handler must use command type'
    Assert-True ($configuredHandler.async -eq $false) 'Stop hook must run synchronously'
    Assert-True ($configuredHandler.timeoutSec -eq 60) 'Stop hook timeoutSec must be 60 seconds'
    Assert-True ($configuredHandler.command -match [regex]::Escape($projectRoot)) 'Stop hook command must target this project'
    Assert-True ($configuredHandler.command -match '(?:^|\s)-SkipSync(?:\s|$)') 'Stop hook must not run the global synchronizer'

    $root = New-TestRoot
    $sessionId = '019fffffffffffffffffffffffffffff'
    $externalRoot = Join-Path $root 'external-records'
    New-Item -ItemType Directory -Path $externalRoot -Force | Out-Null
    $source = Join-Path $externalRoot 'raw.md'
    @(
        '# 研究 UpToDate 的会议与知识治理',
        '## Session Info',
        "- Session ID: $sessionId",
        '- Updated At: 2026-08-10 09:00:00',
        '- Working Directory: C:\Users\Smart_Chen\Documents\Codex\2026-08-09\yi-x',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '研究 UpToDate 的知识治理体系',
        '',
        '### Turn 2 - Codex',
        '',
        '本轮结果已记录。'
    ) | Set-Content -LiteralPath $source -Encoding UTF8

    $result = Invoke-ArchiveTest -Root $root -SessionId $sessionId -SearchRoot $externalRoot
    $expected = Join-Path $root 'session-records\研究 UpToDate 的会议与知识治理.md'
    Assert-True ($result.status -eq 'healthy') 'project archive should be healthy'
    Assert-True ($result.targetFile -eq $expected) 'archive should use title name in project session-records'
    Assert-True (Test-Path -LiteralPath $expected) 'canonical project archive is missing'
    Assert-True ((Get-Content -LiteralPath $expected -Raw -Encoding UTF8) -match '本轮结果已记录。') 'latest assistant message is missing'

    $transcriptSessionId = '019aaaaaaaaaaaaaaaaaaaaaaaaaaaaa'
    $transcript = Join-Path $root 'native-transcript.jsonl'
    @(
        [pscustomobject]@{ type = 'session_meta'; payload = [pscustomobject]@{ cwd = $root; timestamp = '2026-08-08T01:02:03Z' } },
        [pscustomobject]@{ type = 'response_item'; payload = [pscustomobject]@{ type = 'message'; role = 'user'; content = @([pscustomobject]@{ type = 'input_text'; text = '# AGENTS.md instructions`ninternal rules' }) } },
        [pscustomobject]@{ type = 'response_item'; payload = [pscustomobject]@{ type = 'message'; role = 'user'; content = @([pscustomobject]@{ type = 'input_text'; text = '<codex_internal_context source="goal">hidden state</codex_internal_context>' }) } },
        [pscustomobject]@{ type = 'response_item'; payload = [pscustomobject]@{ type = 'message'; role = 'user'; content = @([pscustomobject]@{ type = 'input_text'; text = '真正问题' }) } },
        [pscustomobject]@{ type = 'response_item'; payload = [pscustomobject]@{ type = 'message'; role = 'assistant'; content = @([pscustomobject]@{ type = 'output_text'; text = '真正回答' }) } },
        [pscustomobject]@{ type = 'response_item'; payload = [pscustomobject]@{ type = 'message'; role = 'assistant'; phase = 'final_answer'; content = @([pscustomobject]@{ type = 'output_text'; text = '内部压缩摘要不应归档' }) } },
        [pscustomobject]@{ type = 'compacted'; payload = [pscustomobject]@{ message = 'Another language model summary: 内部压缩摘要不应归档' } }
    ) | ForEach-Object { $_ | ConvertTo-Json -Depth 8 -Compress } | Set-Content -LiteralPath $transcript -Encoding UTF8
    $transcriptResult = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $archiveScript `
        -ProjectRoot $root -SessionId $transcriptSessionId -TranscriptPath $transcript `
        -LastAssistantMessage '真正回答' -SkipSync | Out-String | ConvertFrom-Json
    $transcriptContent = Get-Content -LiteralPath $transcriptResult.targetFile -Raw -Encoding UTF8
    Assert-True ($transcriptResult.status -eq 'healthy') 'native transcript archive should be healthy'
    Assert-True ($transcriptContent -match '真正问题') 'visible user input is missing from native transcript archive'
    Assert-True ($transcriptContent -match '真正回答') 'visible assistant output is missing from native transcript archive'
    Assert-True ($transcriptContent -match '(?m)^- Created At: 2026-08-08T01:02:03') 'native session creation time is missing'
    Assert-True ($transcriptContent -notmatch '# AGENTS\.md instructions') 'AGENTS injection leaked into visible archive'
    Assert-True ($transcriptContent -notmatch '<codex_internal_context') 'internal goal context leaked into visible archive'
    Assert-True ($transcriptContent -notmatch '内部压缩摘要不应归档') 'internal compaction summary leaked into visible archive'

    $contaminatedContent = $transcriptContent.Replace(
        '### Turn 2 - Codex',
        "### Turn 2 - You`r`n`r`n<codex_internal_context source=`"goal`">hidden state</codex_internal_context>`r`n`r`n### Turn 3 - Codex"
    ) + "`r`n### Turn 4 - Codex`r`n`r`nAnother language model summary: internal only`r`n"
    [IO.File]::WriteAllText($transcriptResult.targetFile, $contaminatedContent, [Text.UTF8Encoding]::new($false))
    $cleanedResult = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $archiveScript `
        -ProjectRoot $root -SessionId $transcriptSessionId -TranscriptPath $transcript `
        -LastAssistantMessage '真正回答' -SkipSync | Out-String | ConvertFrom-Json
    $cleanedContent = Get-Content -LiteralPath $cleanedResult.targetFile -Raw -Encoding UTF8
    Assert-True ($cleanedContent -notmatch '<codex_internal_context') 'internal turns incorrectly won completeness comparison'
    Assert-True ($cleanedContent -notmatch 'Another language model summary') 'internal assistant summary incorrectly won completeness comparison'

    $completeContent = @(
        '# 研究 UpToDate 的会议与知识治理',
        '## Session Info',
        "- Session ID: $sessionId",
        '- Updated At: 2026-08-10 10:00:00',
        '- Working Directory: C:\project',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '第一问',
        '',
        '### Turn 2 - Codex',
        '',
        '第一答',
        '',
        '### Turn 3 - You',
        '',
        '第二问',
        '',
        '### Turn 4 - Codex',
        '',
        '完整归档中的最后回答。'
    ) -join [Environment]::NewLine
    [IO.File]::WriteAllText($expected, $completeContent + [Environment]::NewLine, [Text.UTF8Encoding]::new($false))

    $preserved = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $archiveScript `
        -ProjectRoot $root -SessionId $sessionId -LastAssistantMessage '完整归档中的最后回答。' `
        -SearchRoot $externalRoot -SkipSync | Out-String | ConvertFrom-Json
    $preservedContent = Get-Content -LiteralPath $expected -Raw -Encoding UTF8
    Assert-True ($preserved.status -eq 'healthy') 'a complete existing archive should remain healthy'
    Assert-True ($preserved.preservedExisting -eq $true) 'a shorter candidate should preserve the existing archive'
    Assert-True ($preservedContent -match '### Turn 4 - Codex') 'the complete existing archive was overwritten'
    Assert-True ($preservedContent -match '完整归档中的最后回答。') 'the last message in the complete archive was lost'

    $renamedSessionId = '019bbbbbbbbbbbbbbbbbbbbbbbbbbbbb'
    $oldTitleArchive = Join-Path $root 'session-records/旧会话标题.md'
    @(
        '# 旧会话标题',
        '## Session Info',
        "- Session ID: $renamedSessionId",
        '- Updated At: 2026-08-10 10:00:00',
        '',
        '## Transcript',
        '',
        '### Turn 1 - You',
        '',
        '重命名问题',
        '',
        '### Turn 2 - Codex',
        '',
        '重命名回答'
    ) | Set-Content -LiteralPath $oldTitleArchive -Encoding UTF8
    $renamedSource = Join-Path $externalRoot 'renamed.md'
    (Get-Content -LiteralPath $oldTitleArchive -Raw -Encoding UTF8).Replace('# 旧会话标题', '# 新会话标题') |
        Set-Content -LiteralPath $renamedSource -Encoding UTF8
    $renamed = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $archiveScript `
        -ProjectRoot $root -SessionId $renamedSessionId -LastAssistantMessage '重命名回答' `
        -SearchRoot $externalRoot -SkipSync | Out-String | ConvertFrom-Json
    $renamedMainArchives = @(Get-ChildItem -LiteralPath (Join-Path $root 'session-records') -File | Where-Object {
        ((Get-Content -LiteralPath $_.FullName -Encoding UTF8 -TotalCount 15) -join "`n") -match [regex]::Escape($renamedSessionId)
    })
    Assert-True ($renamed.targetFile -eq (Join-Path $root 'session-records/新会话标题.md')) 'renamed session should use the current title'
    Assert-True ($renamedMainArchives.Count -eq 1) 'renaming left duplicate main archives for one session'
    Assert-True (Test-Path -LiteralPath (Join-Path $root '.project-session/legacy-imports/旧会话标题-旧标题归档.md')) 'old title archive was not preserved as history'

    $hookInput = @{ session_id = $sessionId; cwd = $root; hook_event_name = 'Stop' } | ConvertTo-Json -Compress
    $hookOutput = $hookInput | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hookScript -ProjectRoot $root -SearchRoot $externalRoot -SkipSync | Out-String | ConvertFrom-Json
    Assert-True ($hookOutput.systemMessage -match '已落盘') ('hook should report a successful archive: ' + ($hookOutput | ConvertTo-Json -Compress))
    $hookTimeline = Join-Path $root '.project-session/log/timeline.md'
    Assert-True (Test-Path -LiteralPath $hookTimeline) 'successful Stop hook did not rebuild the chronological timeline'
    Assert-True ((Get-Content -LiteralPath $hookTimeline -Raw -Encoding UTF8) -match '研究 UpToDate 的会议与知识治理') 'timeline does not include the archived session'

    $missingInput = @{ session_id = '019fffffffffffffffffffffffffffef'; cwd = $root; hook_event_name = 'Stop' } | ConvertTo-Json -Compress
    $missingOutput = $missingInput | & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $hookScript -ProjectRoot $root -SearchRoot $externalRoot -SkipSync | Out-String | ConvertFrom-Json
    Assert-True ($missingOutput.systemMessage -match '未确认') 'hook should report an unconfirmed archive'

    Write-Output 'PASS: session archive hook tests'
} finally {
    if ($root -and (Test-Path -LiteralPath $root)) {
        Remove-Item -LiteralPath $root -Recurse -Force
    }
}
