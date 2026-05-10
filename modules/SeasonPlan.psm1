# SeasonPlan.psm1 -- 6-room season defense/offense budget management
# Hard constraint: each character may appear exactly once across all defense + offense_used slots.
# Defense: exactly 5 per room, max 30 total across 6 rooms.
# Offense: tracks which characters have been used (permanently gone for the season).

function Get-PlanPath {
    return Join-Path $PSScriptRoot "..\data\season-plan.json"
}

function New-EmptyPlan {
    param([string]$Season = "")
    return [PSCustomObject]@{
        _schema = [PSCustomObject]@{
            version     = "1.0"
            description = "Season plan: 30 defense slots (5 per room) and used offense teams."
            rule        = "Each character appears exactly once across defense + offense_used. Duplicate = hard error."
        }
        season       = $Season
        defense      = [PSCustomObject]@{
            room1 = @(); room2 = @(); room3 = @()
            room4 = @(); room5 = @(); room6 = @()
        }
        offense_used = [PSCustomObject]@{
            room1 = @(); room2 = @(); room3 = @()
            room4 = @(); room5 = @(); room6 = @()
        }
    }
}

function Get-SeasonPlan {
    $path = Get-PlanPath
    if (-not (Test-Path $path)) { return $null }
    try {
        return (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        Write-Host ("  ERROR: Cannot parse season-plan.json: {0}" -f $_.Exception.Message) -ForegroundColor Red
        return $null
    }
}

function Find-PlanDuplicates {
    # Returns list of character names that appear more than once across all plan slots.
    param([object]$Plan)
    $seen  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $dupes = [System.Collections.Generic.List[string]]::new()

    foreach ($room in 1..6) {
        $key = "room$room"
        foreach ($c in @($Plan.defense.$key      | Where-Object { $_ -and $_.ToString().Trim() })) {
            $name = $c.ToString().ToUpper().Trim()
            if (-not $seen.Add($name)) { $dupes.Add($name) | Out-Null }
        }
        foreach ($c in @($Plan.offense_used.$key | Where-Object { $_ -and $_.ToString().Trim() })) {
            $name = $c.ToString().ToUpper().Trim()
            if (-not $seen.Add($name)) { $dupes.Add($name) | Out-Null }
        }
    }
    return @($dupes | Select-Object -Unique)
}

function Save-SeasonPlan {
    param([object]$Plan)
    $dupes = @(Find-PlanDuplicates -Plan $Plan)
    if ($dupes.Count -gt 0) {
        Write-Host "  HARD ERROR: Duplicate characters in plan -- save aborted." -ForegroundColor Red
        foreach ($d in $dupes) {
            Write-Host ("    '{0}' appears in multiple slots" -f $d) -ForegroundColor Red
        }
        return $false
    }
    $path = Get-PlanPath
    $json = $Plan | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($path, $json)
    return $true
}

function Initialize-SeasonPlan {
    param([string]$Season = "")
    $path = Get-PlanPath
    if (Test-Path $path) {
        Write-Host "  season-plan.json already exists. Use 'plan show' to view it." -ForegroundColor Yellow
        Write-Host "  To start a new season, delete data\season-plan.json manually first." -ForegroundColor DarkGray
        return
    }
    $plan = New-EmptyPlan -Season $Season
    $json = $plan | ConvertTo-Json -Depth 6
    [System.IO.File]::WriteAllText($path, $json)
    Write-Host "  Created data\season-plan.json" -ForegroundColor Green
    if ($Season) { Write-Host ("  Season: {0}" -f $Season) -ForegroundColor White }
    Write-Host "  Next: plan set-defense -Room N -Roster 'A,B,C,D,E'" -ForegroundColor DarkGray
}

function Set-DefenseRoom {
    param([int]$RoomNum, [string[]]$Chars)
    if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
        Write-Host "  ERROR: Room must be 1-6." -ForegroundColor Red; return
    }
    $names = @($Chars | Where-Object { $_.Trim() } | ForEach-Object { $_.ToUpper().Trim() })
    if ($names.Count -ne 5) {
        Write-Host ("  ERROR: Defense room requires exactly 5 characters. Got {0}." -f $names.Count) -ForegroundColor Red; return
    }

    $plan = Get-SeasonPlan
    if (-not $plan) { $plan = New-EmptyPlan }
    $key = "room$RoomNum"
    $plan.defense.$key = $names

    # Verify total defense budget
    $totalDef = 0
    foreach ($r in 1..6) { $totalDef += @($plan.defense."room$r" | Where-Object { $_ }).Count }
    if ($totalDef -gt 30) {
        Write-Host ("  ERROR: Defense budget exceeded ({0}/30). Clear another room first." -f $totalDef) -ForegroundColor Red; return
    }

    $ok = Save-SeasonPlan -Plan $plan
    if ($ok) {
        Write-Host ("  Room {0} defense set: {1}" -f $RoomNum, ($names -join " · ")) -ForegroundColor Green
        Write-Host ("  Defense budget: {0}/30" -f $totalDef) -ForegroundColor DarkGray
    }
}

function Clear-DefenseRoom {
    param([int]$RoomNum)
    if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
        Write-Host "  ERROR: Room must be 1-6." -ForegroundColor Red; return
    }
    $plan = Get-SeasonPlan
    if (-not $plan) { Write-Host "  No season plan found. Run 'plan init' first." -ForegroundColor Yellow; return }
    $key = "room$RoomNum"
    $plan.defense.$key = @()
    $ok = Save-SeasonPlan -Plan $plan
    if ($ok) { Write-Host ("  Room {0} defense cleared." -f $RoomNum) -ForegroundColor Yellow }
}

function Add-OffenseUsed {
    param([int]$RoomNum, [string[]]$Chars)
    if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
        Write-Host "  ERROR: Room must be 1-6." -ForegroundColor Red; return
    }
    $names = @($Chars | Where-Object { $_.Trim() } | ForEach-Object { $_.ToUpper().Trim() })
    if ($names.Count -eq 0) {
        Write-Host "  ERROR: No characters specified." -ForegroundColor Red; return
    }

    $plan = Get-SeasonPlan
    if (-not $plan) { $plan = New-EmptyPlan }
    $key      = "room$RoomNum"
    $existing = @($plan.offense_used.$key | Where-Object { $_ -and $_.ToString().Trim() })
    # Merge without duplicates (case-insensitive)
    $merged   = [System.Collections.Generic.List[string]]::new()
    $seen     = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($c in ($existing + $names)) {
        $n = $c.ToString().ToUpper().Trim()
        if ($seen.Add($n)) { $merged.Add($n) | Out-Null }
    }
    $plan.offense_used.$key = @($merged)

    $ok = Save-SeasonPlan -Plan $plan
    if ($ok) {
        Write-Host ("  Room {0} offense used: {1}" -f $RoomNum, ($names -join " · ")) -ForegroundColor Green
        $roomTotal = @($plan.offense_used.$key).Count
        Write-Host ("  Room {0} total: {1} chars used" -f $RoomNum, $roomTotal) -ForegroundColor DarkGray
    }
}

function Reset-OffenseUsed {
    param([int]$RoomNum = 0)
    $plan = Get-SeasonPlan
    if (-not $plan) { Write-Host "  No season plan found. Run 'plan init' first." -ForegroundColor Yellow; return }

    if ($RoomNum -gt 0) {
        if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
            Write-Host "  ERROR: Room must be 1-6." -ForegroundColor Red; return
        }
        $plan.offense_used."room$RoomNum" = @()
        $ok = Save-SeasonPlan -Plan $plan
        if ($ok) { Write-Host ("  Room {0} offense tracking reset." -f $RoomNum) -ForegroundColor Yellow }
    } else {
        foreach ($r in 1..6) { $plan.offense_used."room$r" = @() }
        $ok = Save-SeasonPlan -Plan $plan
        if ($ok) { Write-Host "  All offense tracking reset." -ForegroundColor Yellow }
    }
}

function Show-SeasonPlan {
    $plan = Get-SeasonPlan
    if (-not $plan) {
        Write-Host "  No season plan found. Run '.\msf.ps1 plan init' to create one." -ForegroundColor Yellow; return
    }

    $seasonStr = if ($plan.season -and $plan.season.Trim()) { $plan.season } else { "(unnamed)" }
    Write-Host ""
    Write-Host ("  SEASON PLAN  --  {0}" -f $seasonStr) -ForegroundColor Cyan
    Write-Host "  ----------------------------------------------------------------" -ForegroundColor DarkGray

    # Defense
    $totalDef = 0
    Write-Host ""
    Write-Host "  DEFENSE  (30 slots, 5 per room)" -ForegroundColor Yellow
    foreach ($r in 1..6) {
        $key   = "room$r"
        $chars = @($plan.defense.$key | Where-Object { $_ -and $_.ToString().Trim() })
        $count = $chars.Count
        $totalDef += $count
        $slots = if ($count -gt 0) { $chars -join " · " } else { "(empty)" }
        $col   = if ($count -eq 5) { "Green" } elseif ($count -gt 0) { "Yellow" } else { "DarkGray" }
        Write-Host ("    Room {0}  [{1}/5]  {2}" -f $r, $count, $slots) -ForegroundColor $col
    }
    $defColor = if ($totalDef -eq 30) { "Green" } elseif ($totalDef -gt 30) { "Red" } else { "Yellow" }
    Write-Host ("    ─── Total: {0}/30" -f $totalDef) -ForegroundColor $defColor
    Write-Host ""

    # Offense used
    Write-Host "  OFFENSE USED  (permanently consumed this season)" -ForegroundColor Yellow
    $totalOff  = 0
    $offAny    = $false
    $roomsUsed = 0
    foreach ($r in 1..6) {
        $key   = "room$r"
        $chars = @($plan.offense_used.$key | Where-Object { $_ -and $_.ToString().Trim() })
        if ($chars.Count -gt 0) {
            $offAny = $true
            $roomsUsed++
            $totalOff += $chars.Count
            Write-Host ("    Room {0}  [{1} chars]  {2}" -f $r, $chars.Count, ($chars -join " · ")) -ForegroundColor White
        }
    }
    if (-not $offAny) {
        Write-Host "    (no offense teams recorded yet)" -ForegroundColor DarkGray
    }
    Write-Host ("    ─── Total: {0} chars across {1} room(s)" -f $totalOff, $roomsUsed) -ForegroundColor DarkGray
    Write-Host ""

    # Budget summary
    Write-Host "  BUDGET" -ForegroundColor Yellow
    $offRemaining = if ($totalDef -gt 0) { "~$(95 - $totalOff) competitive chars remain for offense" } else { "assign defense first" }
    Write-Host ("    Defense assigned:     {0}/30" -f $totalDef) -ForegroundColor White
    Write-Host ("    Offense consumed:     {0} chars" -f $totalOff) -ForegroundColor White
    Write-Host ("    Approx. remaining:    {0}" -f $offRemaining) -ForegroundColor DarkGray

    # Duplicate check
    $dupes = @(Find-PlanDuplicates -Plan $plan)
    if ($dupes.Count -gt 0) {
        Write-Host ""
        Write-Host ("  WARNING: {0} duplicate(s) in plan:" -f $dupes.Count) -ForegroundColor Red
        foreach ($d in $dupes) { Write-Host ("    '{0}'" -f $d) -ForegroundColor Red }
    }
    Write-Host ""
}

Export-ModuleMember -Function Initialize-SeasonPlan, Get-SeasonPlan, Save-SeasonPlan, `
    Find-PlanDuplicates, Set-DefenseRoom, Clear-DefenseRoom, `
    Add-OffenseUsed, Reset-OffenseUsed, Show-SeasonPlan
