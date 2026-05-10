$teams = Get-Content 'data/teams.json' -Raw -Encoding UTF8 | ConvertFrom-Json
$names = @('Executioner','High Evolutionary','Sylvie','Malekith','Thanos','Thanos (Empowered)')
foreach ($n in $names) {
    $e = $teams.PSObject.Properties[$n]
    if ($e) { Write-Host ($n + ': ' + ($e.Value.traits -join ', ')) }
    else { Write-Host ('NOT IN TEAMS.JSON: ' + $n) }
}
