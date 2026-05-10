$utf8bom = [System.Text.UTF8Encoding]::new($true)
$files = @(
    'C:\Users\micke\MSFClaude\msf.ps1',
    'C:\Users\micke\MSFClaude\modules\Stats.psm1',
    'C:\Users\micke\MSFClaude\modules\Offense.psm1',
    'C:\Users\micke\MSFClaude\modules\DamageCalc.psm1',
    'C:\Users\micke\MSFClaude\modules\SpeedMechanics.psm1',
    'C:\Users\micke\MSFClaude\modules\SeasonPlan.psm1',
    'C:\Users\micke\MSFClaude\modules\PalApi.psm1',
    'C:\Users\micke\MSFClaude\modules\Sandbox.psm1'
)
foreach ($f in $files) {
    $content = [System.IO.File]::ReadAllText($f, [System.Text.Encoding]::UTF8)
    [System.IO.File]::WriteAllText($f, $content, $utf8bom)
    Write-Host "BOM added: $f"
}
Write-Host 'Done.'