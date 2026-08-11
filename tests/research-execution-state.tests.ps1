$ErrorActionPreference = 'Stop'

$projectRoot = Split-Path -Parent $PSScriptRoot
$workRoot = Join-Path $projectRoot 'research-work'
$planFiles = @(Get-ChildItem -LiteralPath $workRoot -Filter '00-*.md' -File)
$agentsPath = Join-Path $projectRoot 'AGENTS.md'
$recordsRoot = Join-Path $workRoot 'stage-records'
$recordsReadme = Join-Path $recordsRoot 'README.md'
$s0Records = @(Get-ChildItem -LiteralPath $recordsRoot -Filter 'S0-*.md' -File)
$artifactsReadme = Join-Path $workRoot 'artifacts\README.md'

function Assert-True {
    param(
        [bool]$Condition,
        [string]$Message
    )

    if (-not $Condition) {
        throw $Message
    }
}

Assert-True ($planFiles.Count -eq 1) 'Expected exactly one authoritative 00-*.md execution plan.'
Assert-True (Test-Path -LiteralPath $recordsReadme) 'Missing stage-record rules.'
Assert-True ($s0Records.Count -eq 1) 'Expected exactly one S0 completion record.'
Assert-True (Test-Path -LiteralPath $artifactsReadme) 'Missing formal-artifact rules.'

$plan = Get-Content -Raw -Encoding UTF8 $planFiles[0].FullName
$agents = Get-Content -Raw -Encoding UTF8 $agentsPath

Assert-True (([regex]::Matches($plan, '(?m)^current_stage: ')).Count -eq 1) 'Plan must define current_stage exactly once.'
Assert-True (([regex]::Matches($plan, '(?m)^current_stage_status: ')).Count -eq 1) 'Plan must define current_stage_status exactly once.'
Assert-True ($plan.Contains('current_stage: S1')) 'After plan setup, S1 must be the current stage.'
Assert-True ($plan.Contains('current_stage_status: ready')) 'After plan setup, S1 must be ready.'
Assert-True ($plan.Contains('last_completed_stage: S0')) 'S0 must be recorded as completed.'
Assert-True ($plan.Contains('formal_artifact_root: research-work/artifacts')) 'Plan must define the formal artifact root.'
Assert-True ($plan.Contains('stage_record_root: research-work/stage-records')) 'Plan must define the stage record root.'
Assert-True ($plan.Contains('legacy_material_policy: reference_only')) 'Plan must classify legacy material as reference-only.'
Assert-True ([regex]::IsMatch($plan, '(?m)^\| S0 [^|]+ \| completed \| `stage-records/S0-[^`]+\.md` \|')) 'S0 state row must reference its completion record.'
Assert-True ([regex]::IsMatch($plan, '(?m)^\| S1 [^|]+ \| ready \|')) 'S1 state row must be ready.'

foreach ($stage in 1..8) {
    $stageId = "S$stage"
    Assert-True ($plan.Contains("| $stageId |")) "Missing stage row: $stageId"
    Assert-True ($plan.Contains("### $stageId ")) "Missing stage definition: $stageId"
}

Assert-True ($plan.Contains('research-work/artifacts/01-')) 'S1 output must use the formal artifact directory.'
Assert-True ($agents.Contains('research-work/00-')) 'AGENTS.md must require the authoritative execution plan.'
Assert-True ($agents.Contains('research-work/artifacts/')) 'AGENTS.md must enforce the formal artifact directory.'

$s0 = Get-Content -Raw -Encoding UTF8 $s0Records[0].FullName
Assert-True ($s0.Contains('stage: S0')) 'S0 record must identify its stage.'
Assert-True ($s0.Contains('status: completed')) 'S0 record must be completed.'
Assert-True ($s0.Contains('verification: 11/11')) 'S0 record must preserve its verification result.'
Assert-True ($s0.Contains('legacy_material_policy: reference_only')) 'S0 record must preserve the reference-only decision.'
Assert-True ($s0.Contains('next_stage: S1')) 'S0 record must transition to S1.'

Write-Output 'PASS: research execution state tests'
