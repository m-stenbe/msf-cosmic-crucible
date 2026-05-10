# SpeedMechanics.psm1 -- Speed mechanic conflict inference and reporting

# Blocker map: mechanic type → what blocks it
$script:_blockerMap = @{
    'speed_bar_fill'        = 'blocks_speed_bar_fill'
    'speed_up_buff'         = 'blocks_speed_up_buff'
    'speed_stat_increase'   = 'blocks_speed_stat_increase'
}
# Reverse map: blocker type → what mechanic it blocks
$script:_blockedByMap = @{
    'blocks_speed_bar_fill'         = 'speed_bar_fill'
    'blocks_speed_up_buff'          = 'speed_up_buff'
    'blocks_speed_stat_increase'    = 'speed_stat_increase'
}

$script:_kitData = $null

function Get-KitMechanics {
    # Returns the full kit-mechanics.json characters array (cached).
    if ($script:_kitData) { return $script:_kitData }
    $path = Join-Path $PSScriptRoot "..\data\kit-mechanics.json"
    if (-not (Test-Path $path)) { return @() }
    try {
        $script:_kitData = (Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json).characters
        return $script:_kitData
    } catch {
        return @()
    }
}

function Get-CharacterMechanics {
    # Returns the mechanics array for a single character name, or empty array.
    param([string]$CharName, [array]$KitData = $null)
    if (-not $KitData) { $KitData = Get-KitMechanics }
    $entry = @($KitData | Where-Object { $_.character -eq $CharName.ToUpper().Trim() })
    if ($entry.Count -eq 0 -or -not $entry[0].mechanics) { return @() }
    return @($entry[0].mechanics)
}

function Resolve-SpeedConflicts {
    # Cross-team conflict inference.
    # Returns a report object with two arrays:
    #   AttackerFlags  — your team's mechanics, each flagged ACTIVE or DEGRADED
    #   DefenderFlags  — opponent mechanics, each flagged ACTIVE or NEUTRALIZED
    #
    # DEGRADED:    your mechanic is blocked by an opponent character
    # NEUTRALIZED: opponent mechanic is blocked by your team character
    param(
        [string[]]$AttackerNames,    # your team character names (UPPER)
        [string[]]$DefenderNames,    # opponent character names (UPPER)
        [array]$KitData = $null
    )
    if (-not $KitData) { $KitData = Get-KitMechanics }

    # Collect all attacker mechanics keyed by blocker type they emit
    $atkBlockersActive   = [System.Collections.Generic.HashSet[string]]::new()  # blocker types your team has
    $atkMechanicsByChar  = @{}   # charName -> @(mechanic objects)
    foreach ($name in $AttackerNames) {
        $mechs = Get-CharacterMechanics -CharName $name -KitData $KitData
        $atkMechanicsByChar[$name] = $mechs
        foreach ($m in $mechs) {
            if ($m.type -like 'blocks_*') { $atkBlockersActive.Add($m.type) | Out-Null }
        }
    }

    # Collect all defender mechanics and blocker types
    $defBlockersActive   = [System.Collections.Generic.HashSet[string]]::new()  # blocker types opponent has
    $defMechanicsByChar  = @{}
    foreach ($name in $DefenderNames) {
        $mechs = Get-CharacterMechanics -CharName $name -KitData $KitData
        $defMechanicsByChar[$name] = $mechs
        foreach ($m in $mechs) {
            if ($m.type -like 'blocks_*') { $defBlockersActive.Add($m.type) | Out-Null }
        }
    }

    # Build attacker flags — your mechanics vs. opponent blockers
    $attackerFlags = [System.Collections.Generic.List[object]]::new()
    foreach ($name in $AttackerNames) {
        $mechs = $atkMechanicsByChar[$name]
        foreach ($m in $mechs) {
            $blockerNeeded = $script:_blockerMap[$m.type]
            $status = 'ACTIVE'
            $blockedBy = $null
            if ($blockerNeeded -and $defBlockersActive.Contains($blockerNeeded)) {
                $status = 'DEGRADED'
                # Find which defender provides the block
                $blockedBy = @($DefenderNames | Where-Object {
                    $dm = $defMechanicsByChar[$_]
                    $dm | Where-Object { $_.type -eq $blockerNeeded }
                })[0]
            }
            $attackerFlags.Add([PSCustomObject]@{
                CharName  = $name
                Mechanic  = $m
                Status    = $status
                BlockedBy = $blockedBy
            }) | Out-Null
        }
    }

    # Build defender flags — opponent mechanics vs. your blockers
    $defenderFlags = [System.Collections.Generic.List[object]]::new()
    foreach ($name in $DefenderNames) {
        $mechs = $defMechanicsByChar[$name]
        foreach ($m in $mechs) {
            $blockerNeeded = $script:_blockerMap[$m.type]
            $status = 'ACTIVE'
            $neutralizedBy = $null
            if ($blockerNeeded -and $atkBlockersActive.Contains($blockerNeeded)) {
                $status = 'NEUTRALIZED'
                $neutralizedBy = @($AttackerNames | Where-Object {
                    $am = $atkMechanicsByChar[$_]
                    $am | Where-Object { $_.type -eq $blockerNeeded }
                })[0]
            }
            $defenderFlags.Add([PSCustomObject]@{
                CharName      = $name
                Mechanic      = $m
                Status        = $status
                NeutralizedBy = $neutralizedBy
            }) | Out-Null
        }
    }

    return [PSCustomObject]@{
        AttackerFlags = @($attackerFlags)
        DefenderFlags = @($defenderFlags)
    }
}

function Show-SpeedConflictReport {
    # Prints the conflict report produced by Resolve-SpeedConflicts.
    # SpeedIndex is a hashtable { charName => speedValue } for display.
    param(
        [object]$ConflictReport,
        [hashtable]$SpeedIndex = @{}
    )

    if (-not $ConflictReport) { return }

    $atkFlags = @($ConflictReport.AttackerFlags)
    $defFlags = @($ConflictReport.DefenderFlags)

    # ---- Opponent mechanic flags ---
    Write-Host ""
    Write-Host "  SPEED MECHANIC ANALYSIS" -ForegroundColor Cyan
    Write-Host "  -------------------------------------------------------------" -ForegroundColor DarkGray

    if ($defFlags.Count -eq 0) {
        Write-Host "  Opponents: no speed mechanics in kit-mechanics.json." -ForegroundColor DarkGray
    } else {
        Write-Host "  Opponent mechanics:" -ForegroundColor Yellow
        # Group by character for cleaner output
        $defByChar = $defFlags | Group-Object -Property CharName
        foreach ($grp in $defByChar) {
            $charName = $grp.Name
            $spd      = if ($SpeedIndex.ContainsKey($charName)) { $SpeedIndex[$charName] } else { "?" }
            Write-Host ("    {0} (SPD {1})" -f $charName, $spd) -ForegroundColor White
            foreach ($flag in $grp.Group) {
                $m       = $flag.Mechanic
                $conf    = if ($m.confidence -eq 'likely') { ' [likely]' } else { '' }
                $cond    = if ($m.condition)  { " (cond: $($m.condition))"   } else { '' }
                $note    = if ($m.note)       { " -- $($m.note)"             } else { '' }
                $isWarn  = ($m.type -like 'blocks_*') -or ($m.type -eq 'speed_bar_drain')

                if ($flag.Status -eq 'NEUTRALIZED') {
                    $line = "      > [$($m.type)] scope=$($m.scope) trigger=$($m.trigger)${cond}${conf}${note}"
                    $line += "  -> NEUTRALIZED by $($flag.NeutralizedBy)"
                    Write-Host $line -ForegroundColor DarkGreen
                } else {
                    $prefix = if ($isWarn) { "      ! " } else { "      > " }
                    $line   = "${prefix}[$($m.type)] scope=$($m.scope) trigger=$($m.trigger)${cond}${conf}${note}"
                    $col    = if ($isWarn) { 'Yellow' } else { 'White' }
                    Write-Host $line -ForegroundColor $col
                }
            }
        }
    }

    # ---- Your team mechanic flags ---
    if ($atkFlags.Count -gt 0) {
        Write-Host ""
        Write-Host "  Your team mechanics:" -ForegroundColor Yellow
        $atkByChar = $atkFlags | Group-Object -Property CharName
        foreach ($grp in $atkByChar) {
            $charName = $grp.Name
            $spd      = if ($SpeedIndex.ContainsKey($charName)) { $SpeedIndex[$charName] } else { "?" }
            Write-Host ("    {0} (SPD {1})" -f $charName, $spd) -ForegroundColor White
            foreach ($flag in $grp.Group) {
                $m    = $flag.Mechanic
                $conf = if ($m.confidence -eq 'likely') { ' [likely]' } else { '' }
                $cond = if ($m.condition) { " (cond: $($m.condition))" } else { '' }
                $note = if ($m.note)     { " -- $($m.note)"            } else { '' }

                if ($flag.Status -eq 'DEGRADED') {
                    $line = "      ! [$($m.type)] scope=$($m.scope) trigger=$($m.trigger)${cond}${conf}${note}"
                    $line += "  -> DEGRADED by $($flag.BlockedBy)"
                    Write-Host $line -ForegroundColor Red
                } else {
                    $line = "      > [$($m.type)] scope=$($m.scope) trigger=$($m.trigger)${cond}${conf}${note}"
                    Write-Host $line -ForegroundColor Green
                }
            }
        }
    }
}

function Add-KitMechanicsEntry {
    # Adds or updates a character entry in kit-mechanics.json with confidence "likely".
    # AbilityLines is the raw ability text to extract mechanics from.
    # This is the self-populate step — call when a character has no entry.
    param(
        [string]$CharName,
        [string[]]$AbilityLines,
        [array]$KitData = $null
    )
    $path = Join-Path $PSScriptRoot "..\data\kit-mechanics.json"
    if (-not (Test-Path $path)) {
        Write-Host "  ERROR: kit-mechanics.json not found." -ForegroundColor Red
        return
    }

    if (-not $KitData) { $KitData = Get-KitMechanics }

    # Keyword → tag extraction
    $mechanics = [System.Collections.Generic.List[object]]::new()
    $combinedText = ($AbilityLines -join ' ').ToLower()

    $extractRules = @(
        @{ keyword = 'fill speed bar';           type = 'speed_bar_fill';              scope = 'ally' }
        @{ keyword = 'gain speed up';            type = 'speed_up_buff';               scope = 'ally' }
        @{ keyword = 'increase speed';           type = 'speed_stat_increase';         scope = 'ally' }
        @{ keyword = 'reduce speed bar';         type = 'speed_bar_drain';             scope = 'enemy' }
        @{ keyword = 'drain speed bar';          type = 'speed_bar_drain';             scope = 'enemy' }
        @{ keyword = 'cannot fill speed bar';    type = 'blocks_speed_bar_fill';       scope = 'enemy' }
        @{ keyword = "enemies can't fill";       type = 'blocks_speed_bar_fill';       scope = 'enemy' }
        @{ keyword = 'cannot gain speed up';     type = 'blocks_speed_up_buff';        scope = 'enemy' }
        @{ keyword = "enemies can't gain speed"; type = 'blocks_speed_up_buff';        scope = 'enemy' }
        @{ keyword = 'speed bar cannot be reduced'; type = 'speed_bar_immune';        scope = 'ally' }
        @{ keyword = 'cannot have speed bar reduced'; type = 'speed_bar_immune';      scope = 'ally' }
    )

    foreach ($rule in $extractRules) {
        if ($combinedText -like "*$($rule.keyword)*") {
            $mechanics.Add([PSCustomObject]@{
                type        = $rule.type
                scope       = $rule.scope
                trigger     = 'passive_permanent'
                condition   = $null
                confidence  = 'likely'
                note        = "auto-extracted from ability text"
            }) | Out-Null
        }
    }

    if ($mechanics.Count -eq 0) {
        Write-Host ("  [{0}] No speed mechanics found in provided ability text." -f $CharName) -ForegroundColor DarkGray
        return
    }

    # Load raw JSON, add or update entry
    $raw = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $upperName = $CharName.ToUpper().Trim()
    $existing = @($raw.characters | Where-Object { $_.character -eq $upperName })
    if ($existing.Count -gt 0) {
        # Merge: add mechanics not already present
        foreach ($m in $mechanics) {
            $alreadyHas = @($existing[0].mechanics | Where-Object { $_.type -eq $m.type }).Count -gt 0
            if (-not $alreadyHas) {
                $existing[0].mechanics += $m
            }
        }
    } else {
        $newEntry = [PSCustomObject]@{
            character = $upperName
            mechanics = @($mechanics)
        }
        $raw.characters += $newEntry
    }

    $raw | ConvertTo-Json -Depth 10 | Set-Content $path -Encoding UTF8
    Write-Host ("  [{0}] Added {1} mechanic(s) to kit-mechanics.json [confidence: likely]" -f $CharName, $mechanics.Count) -ForegroundColor Yellow
    $script:_kitData = $null  # clear cache so next call reloads
}

Export-ModuleMember -Function Get-KitMechanics, Get-CharacterMechanics, Resolve-SpeedConflicts, `
    Show-SpeedConflictReport, Add-KitMechanicsEntry
