# RoomRules.psm1 -- Room rule loading and eligibility filtering
#
# JSON structure: array of tournaments, each with global_rules + rooms[].rules
# Get-RoomRules merges global_rules + room-specific rules into a single .rules array
# so all downstream functions (Resolve-TraitGrants, Test-CharacterEligible, etc.)
# continue to operate on a flat .rules array with no changes.
#
# Tournament selection:
#   -Tournament "active"       -> tournament with active:true  (default)
#   -Tournament "u32"          -> specific tournament_id
#   -Tournament "cc_season_21" -> specific tournament_id

function Get-RoomRules {
    param(
        [int]$Room,
        [string]$Tournament = "active"
    )
    $path = Join-Path $PSScriptRoot "..\data\room-rules.json"
    if (-not (Test-Path $path)) {
        Write-Host "WARNING: room-rules.json not found. No room restrictions applied." -ForegroundColor Yellow
        return $null
    }
    $data = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json

    # Select tournament
    if ($Tournament -eq "active") {
        $t = $data | Where-Object { $_.active -eq $true } | Select-Object -First 1
    } else {
        $t = $data | Where-Object { $_.tournament_id -eq $Tournament } | Select-Object -First 1
    }
    if (-not $t) {
        Write-Host "WARNING: Tournament '$Tournament' not found in room-rules.json." -ForegroundColor Yellow
        return $null
    }

    # Select room (empty rules = valid, means no room-specific rules beyond global)
    $roomEntry = $t.rooms | Where-Object { $_.room -eq $Room } | Select-Object -First 1
    $roomRules  = if ($roomEntry -and $roomEntry.rules) { @($roomEntry.rules) } else { @() }
    $globalRules = if ($t.global_rules) { @($t.global_rules) } else { @() }

    # Merge: global rules first, then room-specific rules
    $merged = $globalRules + $roomRules

    return [PSCustomObject]@{
        tournament_id   = $t.tournament_id
        tournament_name = $t.tournament_name
        room            = $Room
        name            = if ($roomEntry) { $roomEntry.name } else { "Room $Room" }
        rules           = $merged
    }
}

function Get-AllTournaments {
    # Returns the list of tournaments with id, name, active status
    $path = Join-Path $PSScriptRoot "..\data\room-rules.json"
    if (-not (Test-Path $path)) { return @() }
    $data = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
    $data | Select-Object tournament_id, tournament_name, active, status
}

function Resolve-TraitGrants {
    # Expand a character's trait list by applying trait_grant rules from the room.
    # Checks both source_traits (any match qualifies) and source_characters (exact name match).
    param(
        [array]$Traits,
        [object]$RoomRules,
        [string]$CharName = ""
    )
    if (-not $RoomRules -or -not $RoomRules.rules) { return $Traits }
    $grants = @($RoomRules.rules | Where-Object { $_.type -eq "trait_grant" })
    if ($grants.Count -eq 0) { return $Traits }

    $effective = [System.Collections.Generic.HashSet[string]]::new([string[]]@($Traits))
    foreach ($grant in $grants) {
        $sources  = @($grant.source_traits)
        $granted  = @($grant.granted_traits)

        $qualifies = $false

        # Check source_traits
        if ($sources.Count -gt 0) {
            $qualifies = ($sources | Where-Object { $effective.Contains($_) }).Count -gt 0
        }

        # Check source_characters (character name in the explicit list)
        if (-not $qualifies -and $CharName -and $grant.source_characters) {
            $srcChars = @($grant.source_characters)
            $qualifies = $CharName -in $srcChars
        }

        if ($qualifies) {
            foreach ($t in $granted) { $effective.Add($t) | Out-Null }
        }
    }
    return @($effective)
}

function Test-CharacterEligible {
    param(
        [string]$CharName,
        [array]$Traits,
        [object]$RoomRules
    )
    if (-not $RoomRules -or -not $RoomRules.rules -or $RoomRules.rules.Count -eq 0) {
        return $true
    }

    $effective = Resolve-TraitGrants -Traits $Traits -RoomRules $RoomRules -CharName $CharName

    $required = $RoomRules.rules | Where-Object { $_.type -eq "trait_required" }
    $excluded = $RoomRules.rules | Where-Object { $_.type -eq "trait_excluded" }

    foreach ($req in $required) {
        if ($req.value -notin $effective) { return $false }
    }
    foreach ($exc in $excluded) {
        if ($exc.value -in $effective) { return $false }
    }
    return $true
}

function Get-EligibleCharacters {
    param(
        [array]$Roster,
        [object]$RoomRules,
        [hashtable]$TraitIndex
    )
    if (-not $RoomRules -or -not $RoomRules.rules -or $RoomRules.rules.Count -eq 0) {
        return $Roster
    }
    $Roster | Where-Object {
        $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($_.CHARACTERS)) { $TraitIndex[$_.CHARACTERS] } else { @() }
        Test-CharacterEligible -CharName $_.CHARACTERS -Traits $traits -RoomRules $RoomRules
    }
}

function Get-EffectiveTraits {
    param([string]$CharName, [hashtable]$TraitIndex, [object]$RoomRules)
    $base = if ($TraitIndex -and $TraitIndex.ContainsKey($CharName)) { @($TraitIndex[$CharName]) } else { @() }
    return Resolve-TraitGrants -Traits $base -RoomRules $RoomRules -CharName $CharName
}

function Get-TraitBonuses {
    param([string]$CharName, [array]$Traits, [object]$RoomRules)
    if (-not $RoomRules -or -not $RoomRules.rules) { return @() }
    $effective = Resolve-TraitGrants -Traits $Traits -RoomRules $RoomRules -CharName $CharName
    $bonuses = $RoomRules.rules | Where-Object { $_.type -eq "trait_bonus" -and $_.value -in $effective }
    return $bonuses
}

Export-ModuleMember -Function Get-RoomRules, Get-AllTournaments, Test-CharacterEligible, `
    Get-EligibleCharacters, Get-TraitBonuses, Get-EffectiveTraits, Resolve-TraitGrants
