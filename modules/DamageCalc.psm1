# DamageCalc.psm1 -- Damage calculation and Layer 6 passive stat resolution

function Get-DamageEstimate {
    param(
        [float]$AttackerDmgStat,
        [float]$AbilityMultiplier,
        [float]$CritMultiplier       = 1.0,
        [float]$VulnerableStacks     = 0,
        [float]$ArmorStat            = 0,
        [float]$ArmorConstant        = 1500000,
        [switch]$IsPiercing,
        [switch]$DefenseUp,
        [switch]$OffenseUp,
        [float]$CrucibleVillainBonus = 0,
        [float]$IsoModifier          = 1.0
    )
    $vulnMult    = 1 + ([Math]::Min($VulnerableStacks, 5) * 0.1)
    $armorMit    = if (-not $IsPiercing -and $ArmorStat -gt 0) { $ArmorStat / ($ArmorStat + $ArmorConstant) } else { 0.0 }
    $offenseMult = if ($OffenseUp)  { 1.5 } else { 1.0 }
    $crucibleMult = 1 + $CrucibleVillainBonus
    $defMult     = if ($DefenseUp)  { 0.5 } else { 1.0 }

    return $AttackerDmgStat * $AbilityMultiplier * $CritMultiplier * $vulnMult `
           * $offenseMult * $crucibleMult * $IsoModifier * (1 - $armorMit) * $defMult
}

function Test-KillThreshold {
    param(
        [float]$Damage,
        [float]$TargetHP,
        [string]$TargetName = ""
    )
    $diff = $TargetHP - $Damage
    if ($diff -le 0) {
        if ($TargetName) {
            Write-Host ("  {0,-35} DEAD (overkill {1})" -f $TargetName, [Math]::Abs($diff).ToString('N0')) -ForegroundColor Green
        }
        return $true
    } else {
        if ($TargetName) {
            Write-Host ("  {0,-35} survives at {1}" -f $TargetName, $diff.ToString('N0')) -ForegroundColor Yellow
        }
        return $false
    }
}

function Get-PassivesData {
    $dataPath = Join-Path $PSScriptRoot "..\data\passives.json"
    if (-not (Test-Path $dataPath)) { return $null }
    try {
        return (Get-Content $dataPath -Raw -Encoding UTF8 | ConvertFrom-Json)
    } catch {
        return $null
    }
}

function Get-CharacterPassiveEntries {
    param(
        [string]$CharName,
        [object]$PassivesData,
        [string[]]$Types
    )
    if (-not $PassivesData -or -not $PassivesData.characters) { return @() }
    $entry = @($PassivesData.characters | Where-Object { $_.character -eq $CharName.ToUpper().Trim() })
    if ($entry.Count -eq 0 -or -not $entry[0].passives) { return @() }
    return @($entry[0].passives | Where-Object { $Types -contains $_.type })
}

function Test-PassiveApplies {
    param(
        [object]$Passive,
        [string]$RecipientName,
        [string[]]$RecipientTraits,
        [string]$SourceName
    )
    # Self-only passives only apply to the source character
    if ($Passive.scope -eq "self" -and $RecipientName -ne $SourceName) { return $false }
    # Conditional passives require runtime state -- skip
    if ($null -ne $Passive.condition -and $Passive.condition -ne "") { return $false }
    # trait_required: recipient must have that trait
    if ($null -ne $Passive.trait_required -and $Passive.trait_required -ne "") {
        if ($Passive.trait_required -notin $RecipientTraits) { return $false }
    }
    return $true
}

function Resolve-EffectiveStats {
    # Returns a canonical combat-start stat object for one character.
    # Applies ally passive stat modifiers (stat_multiplier, damage_bonus,
    # crit_chance_bonus, crit_damage_bonus) and an optional room stat bonus.
    # $Char must already be tier-scaled and ISO-applied (via Resolve-CharacterList
    # or Invoke-StatTier + Apply-IsoStats). Use for both attacker and defender side.
    param(
        [object]$Char,
        [array]$AllAllies,           # all characters on the same side (for passive grants)
        [object]$PassivesData,       # from Get-PassivesData
        [hashtable]$TraitIndex,
        [hashtable]$RoomStatBonus    # optional e.g. @{ HP = 0.20; DMG = 0.10 }
    )

    $baseHP    = [double](($Char.HEALTH        -replace '[,\s]',''))
    $baseDMG   = [double](($Char.DAMAGE        -replace '[,\s]',''))
    $baseArmor = [double](($Char.ARMOR         -replace '[,\s]',''))
    $baseFocus = [double](($Char.FOCUS         -replace '[,\s]',''))
    $baseResist= [double](($Char.RESIST        -replace '[,\s]',''))
    $baseCC    = [double](($Char.'CRIT CHANCE' -replace '[,\s]',''))
    $baseCD    = [double](($Char.'CRIT DAMAGE' -replace '[,\s]',''))
    $speed     = [int]($Char.SPEED)

    $hpMult           = 1.0
    $dmgMult          = 1.0
    $ccBonus          = 0.0
    $cdBonus          = 0.0
    $spawnBarrierPct  = 0.0   # fraction of recipient's own MaxHP (self-barriers)
    $flatBarrierAmt   = 0.0   # absolute HP from ally-source barriers (e.g. Magik → X-MEN)
    $sources = [System.Collections.Generic.List[string]]::new()

    if ($PassivesData -and $AllAllies) {
        $types = @("stat_multiplier","damage_bonus","crit_chance_bonus","crit_damage_bonus","barrier_grant")
        foreach ($ally in $AllAllies) {
            $allyName = $ally.CHARACTERS
            $passives = @(Get-CharacterPassiveEntries -CharName $allyName -PassivesData $PassivesData -Types $types)
            foreach ($p in $passives) {
                # barrier_grant uses pct not amount -- skip the amount guard for it
                if ($p.type -ne "barrier_grant" -and $null -eq $p.amount) { continue }
                $recipTraits = if ($TraitIndex -and $TraitIndex.ContainsKey($Char.CHARACTERS)) {
                    @($TraitIndex[$Char.CHARACTERS])
                } else { @() }
                if (-not (Test-PassiveApplies -Passive $p -RecipientName $Char.CHARACTERS -RecipientTraits $recipTraits -SourceName $allyName)) { continue }

                switch ($p.type) {
                    "stat_multiplier" {
                        if ($p.stat -eq "HP") {
                            $hpMult += [double]$p.amount
                            $sources.Add("${allyName}: +$([int]([double]$p.amount * 100))% HP") | Out-Null
                        } elseif ($p.stat -eq "DMG") {
                            $dmgMult += [double]$p.amount
                            $sources.Add("${allyName}: +$([int]([double]$p.amount * 100))% DMG") | Out-Null
                        }
                    }
                    "damage_bonus" {
                        $dmgMult += [double]$p.amount
                        $sources.Add("${allyName}: +$([int]([double]$p.amount * 100))% DMG") | Out-Null
                    }
                    "crit_chance_bonus" {
                        $ccBonus += [double]$p.amount
                        $sources.Add("${allyName}: +$([int][double]$p.amount)% CC") | Out-Null
                    }
                    "crit_damage_bonus" {
                        $cdBonus += [double]$p.amount
                        $sources.Add("${allyName}: +$([int][double]$p.amount) CD") | Out-Null
                    }
                    "barrier_grant" {
                        if ($p.trigger -eq "on_spawn" -and $p.pct) {
                            $recipTraitsForBarrier = if ($TraitIndex -and $TraitIndex.ContainsKey($Char.CHARACTERS)) {
                                @($TraitIndex[$Char.CHARACTERS])
                            } else { @() }
                            # Self-barrier: source and recipient are the same character
                            if ($allyName -eq $Char.CHARACTERS) {
                                $spawnBarrierPct += [double]$p.pct
                                $sources.Add("${allyName}: Spawn Barrier $([int]($p.pct * 100))% own MaxHP") | Out-Null
                            # Ally-source barrier: hp_source="self" means use source ally's HP, not recipient's
                            } elseif ($p.hp_source -eq "self" -and $p.trait_required) {
                                $traitMatch = $recipTraitsForBarrier | Where-Object { $_ -imatch [regex]::Escape($p.trait_required) }
                                if ($traitMatch) {
                                    # Use source ally's scaled base HP (conservative: no room bonus on ally)
                                    $sourceBaseHP = [double](($ally.HEALTH -replace '[,\s]',''))
                                    $barrierAbsAmt = [Math]::Round($sourceBaseHP * [double]$p.pct)
                                    $flatBarrierAmt += $barrierAbsAmt
                                    $sources.Add("${allyName}: Spawn Barrier $([int]($p.pct * 100))% ${allyName} MaxHP (+$($barrierAbsAmt.ToString('N0')))") | Out-Null
                                }
                            }
                        }
                    }
                }
            }
        }
    }

    # Room stat bonus applied after passives (multiplicative, defender-side only in most cases)
    $roomHPMult  = if ($RoomStatBonus -and $RoomStatBonus.ContainsKey('HP'))  { 1.0 + [double]$RoomStatBonus['HP']  } else { 1.0 }
    $roomDMGMult = if ($RoomStatBonus -and $RoomStatBonus.ContainsKey('DMG')) { 1.0 + [double]$RoomStatBonus['DMG'] } else { 1.0 }
    if ($roomHPMult  -ne 1.0) { $sources.Add("Room: +$([int](($roomHPMult  - 1) * 100))% HP")  | Out-Null }
    if ($roomDMGMult -ne 1.0) { $sources.Add("Room: +$([int](($roomDMGMult - 1) * 100))% DMG") | Out-Null }

    $effBaseHP = [Math]::Round($baseHP * $hpMult * $roomHPMult)
    # Spawn Barrier: self-barrier (% of own MaxHP) + flat ally-source barriers (e.g. Magik)
    $barrierOnRoomHP = [Math]::Round($effBaseHP * $spawnBarrierPct) + [Math]::Round($flatBarrierAmt)

    $baseBC    = [double](($Char.'BLOCK CHANCE' -replace '[,\s]',''))
    $baseBA    = [double](($Char.'BLOCK AMOUNT' -replace '[,\s]',''))

    return [PSCustomObject]@{
        Name           = $Char.CHARACTERS
        Speed          = $speed
        # Base stats (tier-scaled + ISO, before passives and room)
        BaseHP         = $baseHP
        BaseDMG        = $baseDMG
        BaseCC         = $baseCC
        BaseCD         = $baseCD
        Armor          = $baseArmor
        Focus          = $baseFocus
        Resist         = $baseResist
        BlockChance    = $baseBC   # % chance to block (0-100). Block is not scaled by tier.
        BlockAmount    = $baseBA   # % damage reduction when blocking (0-100).
        # Effective stats (post-passive + room bonus) — use these for damage math
        EffectiveHP    = $effBaseHP
        SpawnBarrier   = $barrierOnRoomHP   # extra HP absorbed before HP damage (Barrier)
        EffectiveTankHP = $effBaseHP + $barrierOnRoomHP  # total damage to kill under no-DefUp assumption
        EffectiveDMG   = [Math]::Round($baseDMG * $dmgMult * $roomDMGMult)
        EffectiveCC    = [Math]::Min($baseCC + $ccBonus, 100)
        EffectiveCD    = $baseCD + $cdBonus
        CritMultiplier = ($baseCD + $cdBonus) / 100.0
        # Applied multipliers (for audit)
        HPMultiplier   = $hpMult  * $roomHPMult
        DMGMultiplier  = $dmgMult * $roomDMGMult
        # Audit trail
        Sources        = @($sources)
    }
}

function Show-PassiveAdjustedStats {
    param(
        [array]$MyTeamChars,
        [array]$OpponentChars,
        [object]$PassivesData,
        [hashtable]$TraitIndex,
        [hashtable]$DefenderRoomBonus   # optional e.g. @{ HP = 0.20; DMG = 0.10 }
    )
    if (-not $PassivesData) {
        Write-Host "  [passives.json not loaded -- Layer 6 passive adjustments skipped]" -ForegroundColor DarkGray
        return
    }

    Write-Host ""
    Write-Host "  LAYER 6 -- PASSIVE ADJUSTMENTS" -ForegroundColor Cyan
    Write-Host "  -------------------------------------------------------------" -ForegroundColor DarkGray

    # Defender effective stats
    Write-Host "  Defenders (effective HP after passives + room bonus):" -ForegroundColor Yellow
    $oppSorted = @($OpponentChars | Sort-Object -Property @{Expression={[int]$_.SPEED}; Descending=$true})
    foreach ($def in $oppSorted) {
        $eff    = Resolve-EffectiveStats -Char $def -AllAllies $OpponentChars -PassivesData $PassivesData -TraitIndex $TraitIndex -RoomStatBonus $DefenderRoomBonus
        $hpStr  = $eff.EffectiveHP.ToString('N0')
        if ($eff.SpawnBarrier -gt 0) {
            $tankStr = $eff.EffectiveTankHP.ToString('N0')
            $barrStr = $eff.SpawnBarrier.ToString('N0')
            $srcStr  = if ($eff.Sources.Count -gt 0) { "($($eff.Sources -join '; '))" } else { "" }
            Write-Host ("    {0,-35} HP {1,15}  + Barrier {2,12}  = TankHP {3,15}  {4}" -f $eff.Name, $hpStr, $barrStr, $tankStr, $srcStr) -ForegroundColor Yellow
        } elseif ($eff.Sources.Count -gt 0) {
            $pctGain = [int](($eff.HPMultiplier - 1) * 100)
            $srcStr  = "(+${pctGain}% from $($eff.Sources -join '; '))"
            Write-Host ("    {0,-35} HP {1,15}  {2}" -f $eff.Name, $hpStr, $srcStr) -ForegroundColor White
        } else {
            Write-Host ("    {0,-35} HP {1,15}  [no modifier]" -f $eff.Name, $hpStr) -ForegroundColor DarkGray
        }
    }

    # Attacker effective stats
    Write-Host ""
    Write-Host "  Attackers (effective DMG / CC / CD after passives):" -ForegroundColor Yellow
    $atkSorted = @($MyTeamChars | Sort-Object -Property @{Expression={[int]$_.SPEED}; Descending=$true})
    foreach ($atk in $atkSorted) {
        $eff    = Resolve-EffectiveStats -Char $atk -AllAllies $MyTeamChars -PassivesData $PassivesData -TraitIndex $TraitIndex
        $dmgStr = $eff.EffectiveDMG.ToString('N0')
        $ccStr  = "$([int]$eff.EffectiveCC)%"
        $cdStr  = "$($eff.CritMultiplier.ToString('F2'))x"
        $srcStr = if ($eff.Sources.Count -gt 0) { "  ($($eff.Sources -join '; '))" } else { "" }
        $col    = if ($eff.Sources.Count -gt 0) { "Green" } else { "DarkGray" }
        Write-Host ("    {0,-35} DMG {1,13}  CC {2,4}  CD {3,5}{4}" -f $eff.Name, $dmgStr, $ccStr, $cdStr, $srcStr) -ForegroundColor $col
    }
}

# ─────────────────────────────────────────────────────────────────
# Layer 7 — Damage Threshold Analysis
# ─────────────────────────────────────────────────────────────────

$script:_abilityData = $null

function Load-AbilityData {
    if ($script:_abilityData) { return $script:_abilityData }
    $path = Join-Path $PSScriptRoot "..\data\character_abilities.json"
    if (-not (Test-Path $path)) { return $null }
    try {
        $script:_abilityData = Get-Content $path -Raw -Encoding UTF8 | ConvertFrom-Json
        return $script:_abilityData
    } catch { return $null }
}

function Get-CharacterAbilityEntry {
    param([string]$CharName, [object]$AbilityData)
    if (-not $AbilityData -or -not $AbilityData.characters) { return $null }
    return @($AbilityData.characters | Where-Object { $_.character -eq $CharName.ToUpper().Trim() })[0]
}

function Parse-CharacterAbilityBlock {
    # Parses a character's block from character_abilities.md.
    # Returns @{ StartingEnergy, Abilities: [ @{name,cost,text} ] } or $null if not found.
    param([string]$CharName)

    $mdPath = Join-Path $PSScriptRoot "..\data\character_abilities.md"
    if (-not (Test-Path $mdPath)) { return $null }

    $lines = Get-Content $mdPath -Encoding UTF8
    $upperName = $CharName.Trim().ToUpper()

    # Locate the ## header for this character (case-insensitive match on name portion)
    $startIdx     = -1
    $startEnergy  = 0
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+(.+?)(?:\s+\((\d+)\))?\s*$') {
            if ($Matches[1].Trim().ToUpper() -eq $upperName) {
                $startIdx    = $i
                $startEnergy = if ($Matches[2]) { [int]$Matches[2] } else { 0 }
                break
            }
        }
    }
    if ($startIdx -lt 0) { return $null }

    # Collect block lines up to the next ## header
    $blockLines = for ($i = $startIdx + 1; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -match '^##\s+') { break }
        $lines[$i]
    }

    # Split block into per-ability sections
    $abilities   = [System.Collections.Generic.List[hashtable]]::new()
    $curName     = $null
    $curCost     = 0
    $curText     = [System.Collections.Generic.List[string]]::new()

    foreach ($line in $blockLines) {
        if ($line -match '^\s*\*\*(.+?)\*\*\s*$') {
            if ($curName -ne $null) {
                $abilities.Add(@{ name = $curName; cost = $curCost; text = ($curText -join "`n") }) | Out-Null
            }
            $h = $Matches[1].Trim()
            $c = 0
            if ($h -match '^(.+?)\s+\((\d+)\)\s*$') { $h = $Matches[1].Trim(); $c = [int]$Matches[2] }
            $curName = $h; $curCost = $c
            $curText = [System.Collections.Generic.List[string]]::new()
        } elseif ($curName -ne $null) {
            $curText.Add($line) | Out-Null
        }
    }
    if ($curName -ne $null) {
        $abilities.Add(@{ name = $curName; cost = $curCost; text = ($curText -join "`n") }) | Out-Null
    }

    return @{ StartingEnergy = $startEnergy; Abilities = @($abilities) }
}

function Convert-MdAbilityToEntry {
    # Converts a parsed MD ability hashtable into the character_abilities.json schema.
    param([hashtable]$Ab)
    if (-not $Ab) { return $null }

    $text    = $Ab['text']
    $dmgHits = [System.Collections.Generic.List[object]]::new()
    $hpHits  = [System.Collections.Generic.List[object]]::new()
    $flags   = [System.Collections.Generic.List[string]]::new()

    # Target scope: inspect first line containing an attack verb
    $scope = "primary"
    if ($text -imatch '(?:all|each)\s+enem')       { $scope = "all_enemies" }
    elseif ($text -imatch 'chain\s+to')             { $scope = "chain_adjacent" }
    elseif ($text -imatch 'adjacent')               { $scope = "primary_and_adjacent" }
    elseif ($text -imatch 'random\s+enem')          { $scope = "random" }

    $isPiercing = $text -imatch 'Piercing'

    # Flags
    if ($text -imatch 'cannot be counterattacked')  { $flags.Add("cannot_be_counterattacked") | Out-Null }
    if ($text -imatch 'Unavoidable')                { $flags.Add("unavoidable") | Out-Null }
    if ($text -imatch 'cannot be revived|no_revive'){ $flags.Add("no_revive_on_kill") | Out-Null }
    if ($text -imatch 'ignores.*[Dd]efense [Uu]p') { $flags.Add("ignores_defense_up") | Out-Null }

    $onKillRepeat = [bool]($text -imatch 'On Kill,?\s+repeat this attack')

    # Damage hits: lines that have "Attack ... for N%" or "N% damage|Piercing"
    # Use each Attack line individually to respect multi-hit patterns
    foreach ($attackLine in ($text -split "`n" | Where-Object { $_ -imatch 'Attack.+?for\s+\d+%|^\s*\d+%\s+(?:damage|Piercing)' })) {
        $lineTarget = $scope
        if ($attackLine -imatch '(?:all|each)\s+enem') { $lineTarget = "all_enemies" }
        elseif ($attackLine -imatch 'adjacent')        { $lineTarget = "primary_and_adjacent" }
        elseif ($attackLine -imatch 'chain')           { $lineTarget = "chain_adjacent" }
        elseif ($attackLine -imatch 'random\s+enem')   { $lineTarget = "random" }
        $linePiercing = $attackLine -imatch 'Piercing'

        $pctMatches = [regex]::Matches($attackLine, '(\d+)%')
        foreach ($pm in $pctMatches) {
            $pct = [double]$pm.Groups[1].Value / 100.0
            if ($pct -ge 0.5) {
                $dmgHits.Add([PSCustomObject]@{
                    pct = $pct; target = $lineTarget; is_piercing = $linePiercing
                }) | Out-Null
            }
        }
    }

    # HP% hits: "N% of (the target's|this character's) Max Health"
    $hpMatches = [regex]::Matches($text, '(\d+)%\s+of\s+(?:the\s+)?(?:target.s|this character.s)?\s*[Mm]ax\s+[Hh]ealth', 'IgnoreCase')
    foreach ($m in $hpMatches) {
        $pct      = [double]$m.Groups[1].Value / 100.0
        $hpSource = if ($text -imatch "this character'?s max health") { "attacker" } else { "target" }
        $hpHits.Add([PSCustomObject]@{
            pct = $pct; target = $scope; hp_source = $hpSource
            note = "auto-parsed — verify scope and hp_source"
        }) | Out-Null
    }

    return [PSCustomObject]@{
        name           = $Ab['name']
        energy_cost    = $Ab['cost']
        damage_hits    = @($dmgHits)
        hp_pct_hits    = @($hpHits)
        flags          = @($flags)
        on_kill_repeat = $onKillRepeat
        conditions     = @()
        confidence     = "likely"
        notes          = "Auto-parsed from character_abilities.md — verify damage_hits pcts, target scope, and flags before treating as confirmed."
    }
}

function Add-CharacterToAbilityJson {
    # Parses character_abilities.md for CharName and writes a "likely" entry into
    # character_abilities.json. Returns the new entry, or $null if the MD has no block.
    param([string]$CharName)

    $parsed = Parse-CharacterAbilityBlock -CharName $CharName
    if (-not $parsed) {
        Write-Host ("  [auto-populate] No block found in character_abilities.md for '{0}' — skipping." -f $CharName) -ForegroundColor DarkGray
        return $null
    }

    $abilities = $parsed.Abilities

    # "Assist/Counter" is a TRIGGERED ability (fires on assist/counterattack), not a selectable basic.
    # Passives are identified by their FIRST real content line starting with a trigger keyword.
    # Always skip both for slot assignment. The real basic is the lowest-cost active ability.
    $passiveTriggers = '^(On Spawn|On Turn|On Kill|On Death|On Revive|On Summon|At the (start|end)|When |While |Gain \+\d|Enemies killed|In [A-Z]+,)'
    $activeAbilities = @($abilities | Where-Object {
        $name = $_['name']
        $text = [string]$_['text']
        # Skip Assist/Counter placeholder
        if ($name -match '(?i)^Assist(/Counter)?$') { return $false }
        # Skip passives: first real content line matches a passive trigger
        $firstLine = ($text -split "`n" | Where-Object { $_.Trim() -ne '' } | Select-Object -First 1)
        if ($firstLine -and $firstLine.Trim() -match $passiveTriggers) { return $false }
        # Must contain damage text somewhere
        return $text -imatch 'Attack|for\s+\d+%|Piercing|\d+%\s+of.*[Mm]ax\s+[Hh]ealth'
    })
    $byCost = @($activeAbilities | Sort-Object { $_['cost'] })

    # Slot assignment: basic = lowest cost, ultimate = highest cost, special = middle
    $basic = if ($byCost.Count -gt 0) { $byCost[0]  } else { $null }
    $ult   = if ($byCost.Count -gt 1) { $byCost[-1] } else { $null }
    $spec  = if ($byCost.Count -gt 2) { $byCost[-2] } else { $null }

    $entry = [PSCustomObject]@{
        character      = $CharName.ToUpper().Trim()
        starting_energy = $parsed.StartingEnergy
        abilities      = [PSCustomObject]@{
            basic    = if ($basic)   { Convert-MdAbilityToEntry -Ab $basic }   else { $null }
            special  = if ($spec)    { Convert-MdAbilityToEntry -Ab $spec }    else { $null }
            ultimate = if ($ult)     { Convert-MdAbilityToEntry -Ab $ult }     else { $null }
        }
    }

    # Load current JSON, update existing entry or append new one
    $jsonPath = Join-Path $PSScriptRoot "..\data\character_abilities.json"
    $data     = Get-Content $jsonPath -Raw -Encoding UTF8 | ConvertFrom-Json

    $list = [System.Collections.Generic.List[object]]::new()
    $replaced = $false
    foreach ($c in $data.characters) {
        if ([string]$c.character -ieq $entry.character) {
            $list.Add($entry) | Out-Null   # replace existing entry
            $replaced = $true
        } else {
            $list.Add($c) | Out-Null
        }
    }
    if (-not $replaced) { $list.Add($entry) | Out-Null }
    $data.characters = @($list)

    # Write back — Depth 15 required to preserve nested effects[] arrays
    $json = $data | ConvertTo-Json -Depth 15
    Set-Content -Path $jsonPath -Value $json -Encoding UTF8

    # Invalidate in-memory cache so the new entry is picked up immediately
    $script:_abilityData = $null

    Write-Host ("  [auto-populate] Added '{0}' to character_abilities.json (confidence: likely)" -f $CharName) -ForegroundColor Yellow

    return $entry
}

function Select-PrimaryOffensiveAbility {
    # Returns hashtable {type, ability} for the best damage-bearing ability.
    # Priority: Ultimate > Special > Basic. Skips abilities with no damage/hp-pct hits.
    param([object]$CharEntry)
    $hasDmg = {
        param($ab)
        ($ab.damage_hits -and @($ab.damage_hits).Count -gt 0) -or
        ($ab.hp_pct_hits -and @($ab.hp_pct_hits).Count -gt 0)
    }
    $ult  = $CharEntry.abilities.ultimate
    $spec = $CharEntry.abilities.special
    $bas  = $CharEntry.abilities.basic
    if ($ult  -and (& $hasDmg $ult))  { return @{ type = "ultimate"; ability = $ult } }
    if ($spec -and (& $hasDmg $spec)) { return @{ type = "special";  ability = $spec } }
    if ($bas  -and (& $hasDmg $bas))  { return @{ type = "basic";    ability = $bas } }
    return $null
}

# Conditions that are always active in Crucible offense analysis (best-case)
$script:_activeConditions = @("any_target_has_exposed", "primary_target_has_exposed", "crucible")

function Resolve-AbilityBestCase {
    # Merges always-active conditions into the ability hit arrays and flags.
    # Returns a resolved PSCustomObject ready for damage computation.
    param([object]$Ability)

    $dmgHits       = [System.Collections.Generic.List[object]]::new()
    $hpHits        = [System.Collections.Generic.List[object]]::new()   # per-target hits
    $hpHitsSingle  = [System.Collections.Generic.List[object]]::new()   # once-only random hits
    $flags         = [System.Collections.Generic.List[string]]::new()
    $applied       = [System.Collections.Generic.List[string]]::new()

    $addHpHit = {
        param($h)
        # Hits targeting a specific random enemy fire once total, not per-defender.
        if ([string]$h.target -match 'random') { $hpHitsSingle.Add($h) | Out-Null }
        else                                   { $hpHits.Add($h)        | Out-Null }
    }

    if ($Ability.damage_hits) { foreach ($h in $Ability.damage_hits) { $dmgHits.Add($h) | Out-Null } }
    if ($Ability.hp_pct_hits) { foreach ($h in $Ability.hp_pct_hits) { & $addHpHit $h } }
    if ($Ability.flags)       { foreach ($f in $Ability.flags)       { $flags.Add([string]$f) | Out-Null } }

    foreach ($cond in $Ability.conditions) {
        $req = if ($cond.requires) { $cond.requires.ToLower() } else { "" }
        $active = $false
        foreach ($aa in $script:_activeConditions) { if ($req.Contains($aa)) { $active = $true; break } }
        if (-not $active) { continue }
        $applied.Add($cond.requires) | Out-Null

        if ($cond.override_damage_hits) {
            $dmgHits.Clear()
            foreach ($h in $cond.override_damage_hits) { $dmgHits.Add($h) | Out-Null }
        }
        if ($cond.additional_damage_hits) {
            foreach ($h in $cond.additional_damage_hits) { $dmgHits.Add($h) | Out-Null }
        }
        if ($cond.override_hp_pct_hits) {
            $hpHits.Clear(); $hpHitsSingle.Clear()
            foreach ($h in $cond.override_hp_pct_hits) { & $addHpHit $h }
        }
        if ($cond.additional_hp_pct_hits) {
            foreach ($h in $cond.additional_hp_pct_hits) { & $addHpHit $h }
        }
        if ($cond.flags_added) {
            foreach ($f in $cond.flags_added) { $flags.Add([string]$f) | Out-Null }
        }
    }

    # Determine targeting scope: AoE if any hit targets all_enemies
    $scope = "primary"
    foreach ($h in @($dmgHits) + @($hpHits)) {
        if ($h -and $h.target -eq "all_enemies") { $scope = "all_enemies"; break }
    }

    return [PSCustomObject]@{
        Name              = $Ability.name
        EnergyCost        = $Ability.energy_cost
        DamageHits        = @($dmgHits)
        HpPctHits         = @($hpHits)
        HpPctSingleHits   = @($hpHitsSingle)   # fires once total on a random target
        Flags             = @($flags)
        OnKillRepeat      = [bool]$Ability.on_kill_repeat
        TargetScope       = $scope
        ConditionsApplied = @($applied)
    }
}

function Compute-SingleTargetDamage {
    # Computes total damage from a resolved ability vs one defender.
    # Stat-based hits use attacker EffectiveDMG via Get-DamageEstimate.
    # HP%-based hits use defender EffectiveHP directly (bypass armor/tier scaling).
    param(
        [object]$ResolvedAbility,
        [object]$AtkStats,          # PSCustomObject from Resolve-EffectiveStats
        [object]$DefStats,          # PSCustomObject from Resolve-EffectiveStats
        [int]$VulnerableStacks = 0
    )
    $total = 0.0
    $ignoreDefUp = $ResolvedAbility.Flags -contains "ignores_defense_up"

    foreach ($hit in $ResolvedAbility.DamageHits) {
        $isPiercing = [bool]$hit.is_piercing
        $armorStat  = if ($isPiercing) { 0.0 } else { [float]$DefStats.Armor }
        $total += Get-DamageEstimate `
            -AttackerDmgStat      ([float]$AtkStats.EffectiveDMG) `
            -AbilityMultiplier    ([float]$hit.pct) `
            -CritMultiplier       ([float]$AtkStats.CritMultiplier) `
            -VulnerableStacks     $VulnerableStacks `
            -ArmorStat            $armorStat `
            -IsPiercing:$isPiercing `
            -DefenseUp:$false `
            -OffenseUp:$false `
            -CrucibleVillainBonus 0.50 `
            -IsoModifier          1.0
    }

    # HpPctHits: per-target hits (target = all_enemies, primary, etc.)
    # HpPctSingleHits: fires once on a random target — excluded from per-defender totals
    foreach ($hit in $ResolvedAbility.HpPctHits) {
        $repeat   = if ($hit.repeat -and [int]$hit.repeat -gt 0) { [int]$hit.repeat } else { 1 }
        # hp_source: "attacker" = use attacker MaxHP (e.g. Jeff Ult, Magneto PF bonus hits)
        # hp_source: "target" or absent = use defender MaxHP (default, e.g. Satana, Hellverine)
        $hpBase   = if ($hit.hp_source -eq "attacker" -and $AtkStats.EffectiveHP) {
            [float]$AtkStats.EffectiveHP
        } else {
            [float]$DefStats.EffectiveHP
        }
        $total += $hpBase * [float]$hit.pct * $repeat
    }

    return [Math]::Round($total)
}

function Invoke-LayerSevenAnalysis {
    param(
        [array]$AttackerStats,        # PSCustomObject[] from Resolve-EffectiveStats
        [array]$DefenderStats,        # PSCustomObject[] from Resolve-EffectiveStats
        [object]$AbilityData,
        [hashtable]$VulnerableIndex = @{}   # defenderName -> stacks (not currently used in UI)
    )

    $results  = [System.Collections.Generic.List[object]]::new()
    $noEntry  = [System.Collections.Generic.List[string]]::new()

    foreach ($atk in $AttackerStats) {
        $entry = Get-CharacterAbilityEntry -CharName $atk.Name -AbilityData $AbilityData
        if (-not $entry) {
            # Self-populate: parse character_abilities.md and write a "likely" entry
            $newEntry = Add-CharacterToAbilityJson -CharName $atk.Name
            if ($newEntry) {
                # Reload from disk after write
                $AbilityData = Load-AbilityData
                $entry = Get-CharacterAbilityEntry -CharName $atk.Name -AbilityData $AbilityData
            }
            if (-not $entry) { $noEntry.Add($atk.Name) | Out-Null; continue }
        }

        $selected = Select-PrimaryOffensiveAbility -CharEntry $entry
        if (-not $selected) { $noEntry.Add($atk.Name) | Out-Null; continue }

        $resolved   = Resolve-AbilityBestCase -Ability $selected.ability
        $vulnStacks = if ($VulnerableIndex.ContainsKey($atk.Name)) { [int]$VulnerableIndex[$atk.Name] } else { 0 }

        # Phase 1 — initial damage vs each defender
        $threshRows = [System.Collections.Generic.List[object]]::new()
        foreach ($def in $DefenderStats) {
            $dmg = Compute-SingleTargetDamage -ResolvedAbility $resolved -AtkStats $atk -DefStats $def -VulnerableStacks $vulnStacks
            $tankHP = if ($def.EffectiveTankHP -and $def.EffectiveTankHP -gt $def.EffectiveHP) { $def.EffectiveTankHP } else { $def.EffectiveHP }
            $threshRows.Add([PSCustomObject]@{
                DefenderName = $def.Name
                EffectiveHP  = $tankHP
                SpawnBarrier = if ($def.SpawnBarrier) { $def.SpawnBarrier } else { 0 }
                Damage       = $dmg
                Dead         = ($dmg -ge $tankHP)
                HPRemaining  = [Math]::Max(0, $tankHP - $dmg)
                Overkill     = [Math]::Max(0, $dmg - $tankHP)
            }) | Out-Null
        }

        # Phase 2 — On Kill chain simulation (AoE abilities with on_kill_repeat only)
        # Model: each wave fires the ability once vs all current survivors.
        # Survivors carry their REMAINING HP from the prior wave (not full HP).
        # Wave is triggered by kills from the prior wave (shown as context).
        $chainWaves = [System.Collections.Generic.List[object]]::new()
        if ($resolved.OnKillRepeat -and $resolved.TargetScope -eq "all_enemies") {
            # Build survivors with reduced HP after initial wave
            $survivors = [System.Collections.Generic.List[object]]::new()
            foreach ($def in $DefenderStats) {
                $row = @($threshRows | Where-Object { $_.DefenderName -eq $def.Name })[0]
                if (-not $row.Dead) {
                    # Clone with remaining HP as the new EffectiveHP (Barrier already consumed in wave 1)
                    $reduced = $def.PSObject.Copy()
                    $reduced.EffectiveHP    = $row.HPRemaining
                    $reduced.SpawnBarrier   = 0
                    $reduced.EffectiveTankHP = $row.HPRemaining
                    $survivors.Add($reduced) | Out-Null
                }
            }
            $pendingKills = @($threshRows | Where-Object { $_.Dead }).Count

            $waveNum = 1
            while ($pendingKills -gt 0 -and $survivors.Count -gt 0 -and $waveNum -le 6) {
                $waveRows      = [System.Collections.Generic.List[object]]::new()
                $nextSurvivors = [System.Collections.Generic.List[object]]::new()
                $waveKills     = 0

                foreach ($def in $survivors) {
                    $dmg  = Compute-SingleTargetDamage -ResolvedAbility $resolved -AtkStats $atk -DefStats $def -VulnerableStacks $vulnStacks
                    $dead = ($dmg -ge $def.EffectiveHP)
                    if ($dead) {
                        $waveKills++
                    } else {
                        $reduced = $def.PSObject.Copy()
                        $reduced.EffectiveHP = $def.EffectiveHP - $dmg
                        $nextSurvivors.Add($reduced) | Out-Null
                    }
                    $waveRows.Add([PSCustomObject]@{
                        DefenderName = $def.Name
                        Damage       = $dmg
                        Dead         = $dead
                        HPRemaining  = [Math]::Max(0, $def.EffectiveHP - $dmg)
                    }) | Out-Null
                }

                $chainWaves.Add([PSCustomObject]@{
                    WaveNumber    = $waveNum
                    TriggerKills  = $pendingKills
                    Rows          = @($waveRows)
                    KillsThisWave = $waveKills
                }) | Out-Null

                $pendingKills = $waveKills
                $survivors    = $nextSurvivors
                $waveNum++
            }
        }

        $results.Add([PSCustomObject]@{
            AttackerName      = $atk.Name
            AbilityName       = $resolved.Name
            AbilityType       = $selected.type
            TargetScope       = $resolved.TargetScope
            OnKillRepeat      = $resolved.OnKillRepeat
            Flags             = $resolved.Flags
            ConditionsApplied = $resolved.ConditionsApplied
            VulnerableStacks  = $vulnStacks
            ThresholdRows     = @($threshRows)
            ChainWaves        = @($chainWaves)
            HpPctSingleHits   = $resolved.HpPctSingleHits
        }) | Out-Null
    }

    return [PSCustomObject]@{
        AttackerResults = @($results)
        NoEntryNames    = @($noEntry)
    }
}

function Show-LayerSevenReport {
    param([object]$Analysis)   # output of Invoke-LayerSevenAnalysis

    if (-not $Analysis) { return }

    Write-Host ""
    Write-Host "  LAYER 7 -- DAMAGE THRESHOLDS" -ForegroundColor Cyan
    Write-Host ("  " + ("=" * 61)) -ForegroundColor DarkGray
    Write-Host "  (best-case: full crit, x1.50 Crucible, no DefUp on attackers, 0 Vuln)" -ForegroundColor DarkGray

    foreach ($res in $Analysis.AttackerResults) {
        $scopeStr  = if ($res.TargetScope -eq "all_enemies") { "AoE" } else { "Single" }
        $flagStr   = if ($res.Flags.Count -gt 0) { " | " + ($res.Flags -join ", ") } else { "" }
        $repeatStr = if ($res.OnKillRepeat) { " | On Kill: repeats" } else { "" }
        $condStr   = if ($res.ConditionsApplied.Count -gt 0) { " [cond: " + ($res.ConditionsApplied -join "; ") + "]" } else { "" }
        $vulnStr   = if ($res.VulnerableStacks -gt 0) { " | $($res.VulnerableStacks) Vuln" } else { "" }

        Write-Host ""
        Write-Host ("  {0} -- {1} ({2}) | {3}{4}{5}{6}{7}" -f `
            $res.AttackerName, $res.AbilityName, $res.AbilityType, $scopeStr, $flagStr, $repeatStr, $condStr, $vulnStr) -ForegroundColor White
        Write-Host ("  " + ("-" * 61)) -ForegroundColor DarkGray

        foreach ($row in $res.ThresholdRows) {
            $hpStr  = $row.EffectiveHP.ToString('N0')
            $dmgStr = $row.Damage.ToString('N0')
            $barrNote = if ($row.SpawnBarrier -gt 0) { " [incl. $($row.SpawnBarrier.ToString('N0')) Barrier]" } else { "" }
            if ($row.Dead) {
                Write-Host ("    {0,-35} HP {1,13}{2}  ->  DMG {3,13}   DEAD  (+{4} overkill)" -f `
                    $row.DefenderName, $hpStr, $barrNote, $dmgStr, $row.Overkill.ToString('N0')) -ForegroundColor Green
            } else {
                Write-Host ("    {0,-35} HP {1,13}{2}  ->  DMG {3,13}   SURVIVES +{4}" -f `
                    $row.DefenderName, $hpStr, $barrNote, $dmgStr, $row.HPRemaining.ToString('N0')) -ForegroundColor Yellow
            }
        }

        if ($res.OnKillRepeat -and $res.ChainWaves.Count -gt 0) {
            Write-Host ""
            Write-Host ("  ON KILL CHAIN ({0}):" -f $res.AttackerName) -ForegroundColor Cyan
            foreach ($wave in $res.ChainWaves) {
                $trig = if ($wave.TriggerKills -eq 1) { "1 kill triggers" } else { "$($wave.TriggerKills) kills trigger" }
                Write-Host ("    Wave {0} ({1} On Kill repeat):" -f $wave.WaveNumber, $trig) -ForegroundColor DarkGray
                foreach ($row in $wave.Rows) {
                    if ($row.Dead) {
                        Write-Host ("      {0,-35} DEAD" -f $row.DefenderName) -ForegroundColor Green
                    } else {
                        Write-Host ("      {0,-35} SURVIVES +{1}" -f $row.DefenderName, $row.HPRemaining.ToString('N0')) -ForegroundColor Yellow
                    }
                }
            }
            # Final outcome summary
            $totalDead = @($res.ThresholdRows | Where-Object { $_.Dead }).Count
            foreach ($wave in $res.ChainWaves) {
                $totalDead += @($wave.Rows | Where-Object { $_.Dead }).Count
            }
            $alive = $res.ThresholdRows.Count - $totalDead
            if ($alive -le 0) {
                Write-Host ("    -> FULL WIPE on {0} rotation" -f $res.AbilityName) -ForegroundColor Green
            } else {
                Write-Host ("    -> {0}/{1} dead after chain; {2} survive" -f $totalDead, $res.ThresholdRows.Count, $alive) -ForegroundColor Yellow
            }
        } elseif ($res.OnKillRepeat -and $res.TargetScope -eq "all_enemies") {
            Write-Host ("  On Kill chain: no survivors to chain into (initial wave kills all).") -ForegroundColor DarkGray
        }

        # Single-fire HP% bonus hits (random target) — shown once, not baked into per-defender totals
        if ($res.HpPctSingleHits -and @($res.HpPctSingleHits).Count -gt 0) {
            foreach ($sh in $res.HpPctSingleHits) {
                $pctDisp = [int]([float]$sh.pct * 100)
                Write-Host ("  + Bonus hit (once, random target): {0}% MaxHP of the Exposed target [not in per-defender totals above]" -f $pctDisp) -ForegroundColor DarkGray
            }
        }

        if ($res.TargetScope -ne "all_enemies") {
            Write-Host ("  NOTE: {0} is single-target -- damage shown vs each defender as if primary." -f $res.AttackerName) -ForegroundColor DarkGray
        }
    }

    if ($Analysis.NoEntryNames.Count -gt 0) {
        Write-Host ""
        Write-Host ("  No ability data: {0}" -f ($Analysis.NoEntryNames -join ", ")) -ForegroundColor DarkGray
        Write-Host "  Add entries to data\character_abilities.json to enable Layer 7 for these characters." -ForegroundColor DarkGray
    }

    Write-Host ""
    Write-Host "  ASSUMPTIONS: full crit; 0 Vuln stacks; no DefUp; Crucible x1.50 applied" -ForegroundColor DarkGray
}

function Invoke-IncomingDamageAnalysis {
    # For each opponent character, determine their best turn-1 ability and compute
    # damage vs each attacker. Returns structured results grouped by opponent.
    # Used in Layer 8 to answer: "can any opponent kill one of my characters before
    # my counter completes?" — including whether a killed character breaks a condition cliff.
    param(
        [array]$OpponentChars,      # resolved PSCustomObjects (tier-scaled, ISO-applied)
        [array]$MyTeamChars,        # resolved PSCustomObjects (attacker side = the defenders here)
        [object]$AbilityData,       # from Load-AbilityData
        [object]$PassivesData,
        [hashtable]$TraitIndex,
        [hashtable]$AttackerRoomBonus   # optional room HP bonus for attacker side (usually null)
    )

    $results = [System.Collections.Generic.List[object]]::new()

    foreach ($opp in $OpponentChars) {
        $oppName  = $opp.CHARACTERS
        $oppEntry = $null
        if ($AbilityData -and $AbilityData.characters) {
            $oppEntry = @($AbilityData.characters | Where-Object { $_.character -eq $oppName })[0]
        }
        if (-not $oppEntry) { continue }

        # Resolve opponent as attacker
        $oppStats = Resolve-EffectiveStats -Char $opp -AllAllies $OpponentChars `
            -PassivesData $PassivesData -TraitIndex $TraitIndex

        # Determine best turn-1 ability
        # Priority: highest damage potential available (ultimate > special > basic)
        # Available if starting_energy >= ability_cost
        $startE = [int]$oppEntry.starting_energy
        $sel    = $null
        $selType = "basic"
        foreach ($abilType in @("ultimate","special","basic")) {
            $ab = $oppEntry.abilities.$abilType
            if (-not $ab) { continue }
            $cost = if ($ab.energy_cost) { [int]$ab.energy_cost } else { 0 }
            if ($startE -ge $cost) {
                $sel = $ab; $selType = $abilType; break
            }
        }
        if (-not $sel) { $sel = $oppEntry.abilities.basic; $selType = "basic" }
        if (-not $sel) { continue }

        # Resolve ability — same logic as Resolve-AbilityBestCase but for the opponent
        $dmgHits = @($sel.damage_hits | Where-Object { $_ })
        $hpHits  = @($sel.hp_pct_hits | Where-Object { $_ })
        $flags   = @($sel.flags       | Where-Object { $_ })
        $isPiercing = ($dmgHits | Where-Object { $_.is_piercing } | Measure-Object).Count -gt 0
        $ignoresDefUp = "ignores_defense_up" -in $flags

        # Hit rows vs each attacker character (now acting as defenders)
        $hitRows = [System.Collections.Generic.List[object]]::new()
        foreach ($atk in $MyTeamChars) {
            $atkStats = Resolve-EffectiveStats -Char $atk -AllAllies $MyTeamChars `
                -PassivesData $PassivesData -TraitIndex $TraitIndex -RoomStatBonus $AttackerRoomBonus

            $totalDmg = 0.0
            foreach ($hit in $dmgHits) {
                $pierce    = [bool]$hit.is_piercing
                $armorStat = if ($pierce -or $ignoresDefUp) { 0.0 } else { [float]$atkStats.Armor }
                $repeat    = if ($hit.repeat -and [int]$hit.repeat -gt 0) { [int]$hit.repeat } else { 1 }
                # Scope: if all_enemies or primary_and_adjacent count all hits; single = 1 hit
                $hitCount  = switch ($hit.target) {
                    "all_enemies"          { $repeat }
                    "primary_and_adjacent" { $repeat }  # conservative: assume attacker is adjacent
                    "chain"                { $repeat }
                    default                { $repeat }   # single-target: 1 hit
                }
                $dmg = Get-DamageEstimate `
                    -AttackerDmgStat   ([float]$oppStats.EffectiveDMG) `
                    -AbilityMultiplier ([float]$hit.pct) `
                    -CritMultiplier    ([float]$oppStats.CritMultiplier) `
                    -ArmorStat         $armorStat `
                    -IsPiercing:$pierce `
                    -DefenseUp:$false `
                    -OffenseUp:$false `
                    -IsoModifier       1.0
                $totalDmg += $dmg * $hitCount
            }
            # HP% hits
            foreach ($hh in $hpHits) {
                $hpBase = if ($hh.hp_source -eq "attacker") { [float]$oppStats.EffectiveHP } else { [float]$atkStats.EffectiveHP }
                $totalDmg += $hpBase * [float]$hh.pct
            }

            $atkTankHP = if ($atkStats.EffectiveTankHP -and $atkStats.EffectiveTankHP -gt $atkStats.EffectiveHP) {
                $atkStats.EffectiveTankHP } else { $atkStats.EffectiveHP }
            $dead = ($totalDmg -ge $atkTankHP)

            $hitRows.Add([PSCustomObject]@{
                AttackerName  = $atk.CHARACTERS
                AttackerHP    = $atkTankHP
                Damage        = [Math]::Round($totalDmg)
                Dead          = $dead
                HPRemaining   = [Math]::Max(0, $atkTankHP - [Math]::Round($totalDmg))
                Overkill      = [Math]::Max(0, [Math]::Round($totalDmg) - $atkTankHP)
            }) | Out-Null
        }

        $results.Add([PSCustomObject]@{
            OpponentName  = $oppName
            OpponentSpeed = [int]$opp.SPEED
            AbilityName   = $sel.name
            AbilityType   = $selType
            EnergyCost    = if ($sel.energy_cost) { [int]$sel.energy_cost } else { 0 }
            StartingEnergy = $startE
            IsPiercing    = $isPiercing
            IgnoresDefUp  = $ignoresDefUp
            HitRows       = @($hitRows)
            AnyKill       = ($hitRows | Where-Object { $_.Dead } | Measure-Object).Count -gt 0
        }) | Out-Null
    }

    return @($results | Sort-Object -Property OpponentSpeed -Descending)
}

function Show-IncomingDamageReport {
    # Displays the incoming damage analysis within Layer 8.
    # OpponentResults: output of Invoke-IncomingDamageAnalysis
    # MyFastestSpeed: fastest attacker speed — opponents above this act before anyone on your team
    # PassivesData + TraitIndex: for condition cliff cross-reference
    param(
        [array]$OpponentResults,
        [array]$MyTeamChars,
        [int]$MyFastestSpeed,
        [int]$MySlowestSpeed,
        [object]$PassivesData,
        [hashtable]$TraitIndex
    )

    if (-not $OpponentResults -or $OpponentResults.Count -eq 0) {
        Write-Host "  [No opponent ability data loaded -- incoming damage check skipped]" -ForegroundColor DarkGray
        return
    }

    Write-Host ""
    Write-Host "  INCOMING DAMAGE (opponent turn-1 vs your team):" -ForegroundColor White
    Write-Host ("  " + ("-" * 61)) -ForegroundColor DarkGray

    # Build condition cliff map: which attacker chars are load-bearing for active conditions
    $cliffChars = [System.Collections.Generic.HashSet[string]]::new()
    if ($PassivesData -and $PassivesData.characters) {
        foreach ($atk in $MyTeamChars) {
            $entry = @($PassivesData.characters | Where-Object { $_.character -eq $atk.CHARACTERS })[0]
            if (-not $entry) { continue }
            $cliffPassives = @($entry.passives | Where-Object { $_.condition -and $_.condition -match '\d_or_more' })
            if ($cliffPassives.Count -gt 0) {
                $cliffChars.Add($atk.CHARACTERS) | Out-Null
            }
        }
    }
    # Also flag characters whose death affects ally count conditions (any Accursed/HFC member)
    foreach ($atk in $MyTeamChars) {
        $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($atk.CHARACTERS)) { $TraitIndex[$atk.CHARACTERS] } else { @() }
        if ($traits -imatch 'Accursed|HellfireClub|NewMutant|PhoenixForce|Starjammer|Illuminati') {
            $cliffChars.Add($atk.CHARACTERS) | Out-Null
        }
    }

    foreach ($res in $OpponentResults) {
        $tier = if ($res.OpponentSpeed -gt $MyFastestSpeed) {
            "ACTS FIRST"
        } elseif ($res.OpponentSpeed -gt $MySlowestSpeed) {
            "INTERLEAVED"
        } else {
            "ACTS LAST"
        }
        $tierColor = switch ($tier) {
            "ACTS FIRST"   { "Red" }
            "INTERLEAVED"  { "Yellow" }
            "ACTS LAST"    { "DarkGray" }
        }
        $pierceNote  = if ($res.IsPiercing)   { " Piercing" } else { "" }
        $defUpNote   = if ($res.IgnoresDefUp) { " IgnoresDefUp" } else { "" }
        $abilNote    = "$($res.AbilityName) ($($res.AbilityType), $($res.EnergyCost)E/$($res.StartingEnergy)E start)$pierceNote$defUpNote"

        Write-Host ""
        Write-Host ("  [{0}] {1,-30} SPD {2}  ->  {3}" -f $tier, $res.OpponentName, $res.OpponentSpeed, $abilNote) -ForegroundColor $tierColor

        foreach ($row in $res.HitRows) {
            $isCliff   = $cliffChars.Contains($row.AttackerName)
            $cliffNote = if ($isCliff -and $row.Dead) { "  !! BREAKS CONDITION CLIFF" } else { "" }
            if ($row.Dead) {
                Write-Host ("    {0,-35} HP {1,13}  <-  DMG {2,13}   KILLED{3}" -f `
                    $row.AttackerName, $row.AttackerHP.ToString('N0'), $row.Damage.ToString('N0'), $cliffNote) -ForegroundColor Red
            } else {
                $pctLeft = [int](($row.HPRemaining / $row.AttackerHP) * 100)
                Write-Host ("    {0,-35} HP {1,13}  <-  DMG {2,13}   survives ({3}% HP left)" -f `
                    $row.AttackerName, $row.AttackerHP.ToString('N0'), $row.Damage.ToString('N0'), $pctLeft) -ForegroundColor Green
            }
        }

        if ($tier -eq "INTERLEAVED") {
            Write-Host ("    ^ fires only if not yet dead when turn arrives -- kill order matters") -ForegroundColor DarkGray
        }
    }

    Write-Host ""
    Write-Host "  ASSUMPTIONS: full crit (worst-case for you); no DefUp on opponents; 0 Vuln" -ForegroundColor DarkGray
}

Export-ModuleMember -Function Get-DamageEstimate, Test-KillThreshold, Get-PassivesData, `
    Resolve-EffectiveStats, Get-CharacterPassiveEntries, Test-PassiveApplies, `
    Show-PassiveAdjustedStats, Load-AbilityData, Invoke-LayerSevenAnalysis, Show-LayerSevenReport, `
    Parse-CharacterAbilityBlock, Add-CharacterToAbilityJson, `
    Invoke-IncomingDamageAnalysis, Show-IncomingDamageReport, `
    Get-CharacterAbilityEntry, Resolve-AbilityBestCase, Select-PrimaryOffensiveAbility
