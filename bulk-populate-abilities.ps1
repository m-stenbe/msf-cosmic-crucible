param([switch]$DryRun)

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Import-Module (Join-Path $scriptDir "modules\DamageCalc.psm1") -Force

$mdPath   = Join-Path $scriptDir "data\character_abilities.md"
$jsonPath = Join-Path $scriptDir "data\character_abilities.json"

$md   = Get-Content $mdPath -Encoding UTF8
$json = Get-Content $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json

$inJson = @($json.characters | ForEach-Object { $_.character.ToUpper().Trim() })

$inMd = @($md | Where-Object { $_ -match '^## (.+) \(\d+\)' } | ForEach-Object {
    $null = $_ -match '^## (.+) \(\d+\)'
    $Matches[1].Trim()
})

$missing = @($inMd | Where-Object { $_.ToUpper().Trim() -notin $inJson })

Write-Host "Found $($missing.Count) characters to add." -ForegroundColor Cyan

$ok = 0; $fail = 0
foreach ($name in $missing) {
    if ($DryRun) { Write-Host "  [DRY] Would add: $name" -ForegroundColor DarkGray; continue }
    try {
        Add-CharacterToAbilityJson -CharName $name -MdPath $mdPath -JsonPath $jsonPath
        Write-Host "  [OK]  $name" -ForegroundColor Green
        $ok++
    } catch {
        Write-Host "  [ERR] $name -- $($_.Exception.Message)" -ForegroundColor Red
        $fail++
    }
}

Write-Host ""
Write-Host "Done. Added: $ok  Failed: $fail" -ForegroundColor Cyan
