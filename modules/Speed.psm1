# Speed.psm1 -- Speed analysis: stat comparison, threat rating, nuke viability

function Get-SpeedThreatLevel {
    # Returns "EXTREME" / "HIGH" / "MEDIUM" / "LOW" based on base speed stat
    param([int]$Speed)
    if ($Speed -ge 135) { return "EXTREME" }
    if ($Speed -ge 125) { return "HIGH" }
    if ($Speed -ge 115) { return "MEDIUM" }
    return "LOW"
}

function Analyze-OpponentSpeeds {
    param([array]$OpponentChars)
    $speeds = $OpponentChars | ForEach-Object { [int]$_.SPEED }
    $maxSpeed   = ($speeds | Measure-Object -Maximum).Maximum
    $minSpeed   = ($speeds | Measure-Object -Minimum).Minimum
    $avgSpeed   = [math]::Round(($speeds | Measure-Object -Average).Average, 1)
    $fastest    = $OpponentChars | Where-Object { [int]$_.SPEED -eq $maxSpeed }

    [PSCustomObject]@{
        MaxSpeed  = $maxSpeed
        MinSpeed  = $minSpeed
        AvgSpeed  = $avgSpeed
        Fastest   = $fastest
        Threat    = Get-SpeedThreatLevel -Speed $maxSpeed
        SpeedBand = "$minSpeed-$maxSpeed"
    }
}

function Get-SpeedAdvantage {
    # Returns how many roster characters beat the given threshold speed
    param([array]$Roster, [int]$ThresholdSpeed, [array]$ExcludeNames = @())
    $Roster | Where-Object {
        [int]$_.SPEED -gt $ThresholdSpeed -and
        $_.CHARACTERS -notin $ExcludeNames
    } | Sort-Object { [int]$_.SPEED } -Descending
}

function Get-FastPlugins {
    # Returns all characters at or above MinSpeed, excluding locked/used names.
    # Primary use: finding plug-and-play fast characters for CC mode teams
    # (e.g. Blastaar+Thunderstrike need 3 more chars with base Speed > opponent fastest)
    param(
        [array]$Roster,
        [int]$MinSpeed      = 120,
        [array]$ExcludeNames = @(),   # CSV-format UPPERCASE names to exclude
        [int]$Top           = 0       # 0 = return all results
    )
    # Normalise exclude list to upper for case-insensitive comparison
    $excludeUpper = @($ExcludeNames | Where-Object { $_ } | ForEach-Object { $_.ToUpper().Trim() })

    $results = @($Roster | Where-Object {
        [int]$_.SPEED -ge $MinSpeed -and
        $_.CHARACTERS.ToUpper().Trim() -notin $excludeUpper
    } | Sort-Object { [int]$_.SPEED } -Descending)

    if ($Top -gt 0) { return $results | Select-Object -First $Top }
    return $results
}

function Show-SpeedAnalysis {
    param([object]$Analysis, [string]$Label = "Opponent")
    Write-Host ""
    Write-Host "  Speed Analysis -- $Label" -ForegroundColor Cyan
    Write-Host "  -----------------------------------------" -ForegroundColor DarkGray
    Write-Host ("  Band: {0}    Avg: {1}    Threat: {2}" -f $Analysis.SpeedBand, $Analysis.AvgSpeed, $Analysis.Threat) -ForegroundColor White
    Write-Host "  Fastest:" -ForegroundColor White
    foreach ($c in @($Analysis.Fastest)) {
        Write-Host ("    {0,-35} SPD {1}" -f $c.CHARACTERS, $c.SPEED) -ForegroundColor Yellow
    }
}

Export-ModuleMember -Function Get-SpeedThreatLevel, Analyze-OpponentSpeeds, Get-SpeedAdvantage, Show-SpeedAnalysis, Get-FastPlugins
