# Sandbox.psm1 -- Turn-based combat sandbox simulator
# Reuses DamageCalc.psm1 and Stats.psm1 infrastructure.
# Import-Module order in msf.ps1 must load DamageCalc before Sandbox.

# ==========================================
# INITIALIZATION
# ==========================================

function Get-StartingEnergyForChar {
    param([string]$CharName, [object]$AbilityEntry)
    if ($AbilityEntry -and $null -ne $AbilityEntry.starting_energy) {
        return [int]$AbilityEntry.starting_energy
    }
    return 4
}

function Test-HasDeathproof {
    # Only true Deathproof (survive at 1 HP, not threshold triggers like Deflect+Safeguard at 50%)
    # Cannonball's death_prevention is a threshold passive (Deflect+Safeguard), not Deathproof.
    # Only flag if the passive value explicitly mentions "Deathproof".
    param([string]$CharName, [object]$PassivesData)
    if (-not $PassivesData) { return $false }
    $entries = @(Get-CharacterPassiveEntries -CharName $CharName -PassivesData $PassivesData -Types @("death_prevention"))
    foreach ($e in $entries) {
        $val = [string]$e.value
        if ($val -imatch '\bDeathproof\b') { return $true }
    }
    return $false
}

function Initialize-CombatState {
    param(
        [array]$MyTeamStats,      # PSCustomObject[] from Resolve-EffectiveStats
        [array]$OpponentStats,    # PSCustomObject[] from Resolve-EffectiveStats
        [object]$AbilityData,
        [object]$PassivesData,
        [string]$Mode       = "interactive",
        [int]$MaxTurns      = 40,
        [hashtable]$TraitLookup = @{}   # CSV_NAME (UPPERCASE) -> string[] of traits
    )

    $chars = [ordered]@{}

    $registerTeam = {
        param($teamStats, $teamName)
        for ($i = 0; $i -lt $teamStats.Count; $i++) {
            $s = $teamStats[$i]
            # Auto-populate ability entry if missing
            $abilityEntry = Get-CharacterAbilityEntry -CharName $s.Name -AbilityData $AbilityData
            if (-not $abilityEntry) {
                Write-Host "  [sandbox] $($s.Name) not in JSON -- parsing from MD..." -ForegroundColor Yellow
                $abilityEntry = Add-CharacterToAbilityJson -CharName $s.Name
                if (-not $abilityEntry) {
                    Write-Host "  [sandbox] No ability data for $($s.Name) -- will skip their turns" -ForegroundColor Yellow
                }
            } elseif ($abilityEntry.abilities.basic -and
                      [string]$abilityEntry.abilities.basic.name -eq "Assist/Counter" -and
                      @($abilityEntry.abilities.basic.damage_hits).Count -eq 0) {
                # Entry exists but basic is the auto-parse placeholder with no damage data.
                # Re-parse from MD so the basic is usable in the sandbox.
                Write-Host "  [sandbox] $($s.Name) basic has no damage data -- re-parsing from MD..." -ForegroundColor Yellow
                $reparsed = Add-CharacterToAbilityJson -CharName $s.Name
                if ($reparsed -and $reparsed.abilities.basic -and
                    @($reparsed.abilities.basic.damage_hits).Count -gt 0) {
                    $abilityEntry = $reparsed
                    Write-Host "  [sandbox] $($s.Name) basic updated from MD" -ForegroundColor Green
                } else {
                    Write-Host "  [sandbox] $($s.Name) basic still missing after re-parse -- will do 0 damage on Basic" -ForegroundColor Yellow
                }
            }
            # Normalize CamelCase traits from teams.json to UPPER CASE WITH SPACES
            # e.g. "DaringWarrior" -> "DARING WARRIOR", "NewMutant" -> "NEW MUTANT"
            $rawTraits  = if ($TraitLookup -and $TraitLookup.Contains($s.Name)) { @($TraitLookup[$s.Name]) } else { @() }
            $charTraits = @($rawTraits | ForEach-Object {
                ([regex]::Replace($_, '(?<=[a-z])(?=[A-Z])', ' ')).ToUpper()
            })

            # Permanent effect immunity from passives.json (effect_immunity type)
            $permImmune = @()
            if ($PassivesData) {
                $charPassiveEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $s.Name })[0]
                if ($charPassiveEntry) {
                    $immEntries = @($charPassiveEntry.passives | Where-Object { $_.type -eq 'effect_immunity' })
                    foreach ($ie in $immEntries) {
                        if ($ie.blocked_effects) { $permImmune += @($ie.blocked_effects) }
                    }
                }
            }

            $chars[$s.Name] = @{
                Team              = $teamName
                Position          = $i + 1
                MaxHP             = [long]$s.EffectiveHP
                CurrentHP         = [long]$s.EffectiveHP
                MaxBarrier        = [long]$s.SpawnBarrier
                CurrentBarrier    = [long]$s.SpawnBarrier
                Energy            = (Get-StartingEnergyForChar -CharName $s.Name -AbilityEntry $abilityEntry)
                SpeedBar          = 0.0
                SpeedMod          = 1.0   # multiplicative speed modifier (passive speed reductions applied here)
                Buffs             = [System.Collections.Generic.List[hashtable]]::new()
                Debuffs           = [System.Collections.Generic.List[hashtable]]::new()
                HasDeathproof     = (Test-HasDeathproof -CharName $s.Name -PassivesData $PassivesData)
                Dead              = $false
                Traits            = $charTraits
                PermanentImmunity = $permImmune   # effect names this char can never receive
                ProtectionWindows = [System.Collections.Generic.List[hashtable]]::new()  # {Source, BlockedEffects[]}
                HasActed          = $false
                TurnsActed        = 0             # number of turns this char has completed (used for timed windows)
                BlockChance       = if ($s.BlockChance) { [double]$s.BlockChance } else { 0.0 }  # effective % (base + window mods)
                BlockAmount       = if ($s.BlockAmount) { [double]$s.BlockAmount } else { 0.0 }  # effective % damage reduction when blocking
                BlockWindows      = [System.Collections.Generic.List[hashtable]]::new()  # {Source, OrigBC, OrigBA, ExpiresAfterTurns}
                ReviveOnce        = $null   # int HP% to revive at on death, or $null
                CannotBeRevived   = $false  # true for chars with permanent no-revive self-flag
                ThresholdFired    = @{}     # tracks which HP thresholds have already fired (for first_time passives)
                CosmicControlRod  = $false  # Annihilus: CCR active flag
                Stats             = $s
                AbilityEntry      = $abilityEntry
            }
        }
    }
    & $registerTeam $MyTeamStats  "attacker"
    & $registerTeam $OpponentStats "defender"

    # Build lockdown data FIRST so spawn buff application can respect it.
    $knownBuffs = @('Defense Up','Deathproof','Speed Up','Charged','Offense Up',
                    'Taunt','Immunity','Stealth','Safeguard','Minor Defense Up')
    $lockdowns     = [System.Collections.Generic.List[hashtable]]::new()
    $spawnBlockLog = [System.Collections.Generic.List[string]]::new()
    if ($PassivesData) {
        foreach ($cName in @($chars.Keys)) {
            $cTeam  = $chars[$cName].Team
            $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $cName })[0]
            if (-not $pEntry) { continue }
            $tiPsvs = @($pEntry.passives | Where-Object { $_.type -eq 'team_immunity' -and $_.scope -eq 'all_enemies' })
            foreach ($ti in $tiPsvs) {
                $val   = [string]$ti.value
                $cond  = [string]$ti.condition
                $locked = @($knownBuffs | Where-Object { $val -imatch "\b$([regex]::Escape($_))\b" })
                if ($locked.Count -eq 0) { continue }
                $condType = "always"
                if ($cond -imatch '3_or_more_accursed')  { $condType = "3_accursed" }
                elseif ($cond -imatch '3_or_more_new.?mutant') { $condType = "3_NM" }
                elseif ($cond -imatch '3_or_more_(\w+)') { $condType = "3_$($Matches[1].ToLower())" }
                $lockdowns.Add(@{ CharName=$cName; Team=$cTeam; LockedBuffs=$locked; Condition=$condType; UntilFirstTurn=$false }) | Out-Null
            }
        }
    }

    # blocks_speed_up_buff passives (e.g. Night Thrasher until_first_turn).
    # Add to lockdowns with UntilFirstTurn=$true so Test-BuffBlocked can expire the block.
    $sbFillBlocks = [System.Collections.Generic.List[hashtable]]::new()
    if ($PassivesData) {
        foreach ($cName in @($chars.Keys)) {
            $cTeam  = $chars[$cName].Team
            $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $cName })[0]
            if (-not $pEntry) { continue }
            # blocks_speed_up_buff
            foreach ($bsub in @($pEntry.passives | Where-Object { $_.type -eq 'blocks_speed_up_buff' -and $_.scope -eq 'all_enemies' })) {
                $cond = [string]$bsub.condition
                $condType = "always"
                if ($cond -imatch '3_or_more_(\w+)') { $condType = "3_$($Matches[1].ToLower())" }
                $untilFirst = ([string]$bsub.trigger -eq 'until_first_turn')
                $lockdowns.Add(@{
                    CharName       = $cName
                    Team           = $cTeam
                    LockedBuffs    = @('Speed Up')
                    Condition      = $condType
                    UntilFirstTurn = $untilFirst
                }) | Out-Null
            }
            # blocks_speed_bar_fill
            foreach ($sbf in @($pEntry.passives | Where-Object { $_.type -eq 'blocks_speed_bar_fill' })) {
                $cond = [string]$sbf.condition
                $condType = "always"
                if ($cond -imatch '3_daring_warrior')   { $condType = "3_daringwarrior" }
                elseif ($cond -imatch '3_or_more_(\w+)') { $condType = "3_$($Matches[1].ToLower())" }
                $untilFirst = ([string]$sbf.trigger -eq 'until_first_turn')
                $sbFillBlocks.Add(@{
                    CharName       = $cName
                    Team           = $cTeam
                    Condition      = $condType
                    UntilFirstTurn = $untilFirst
                }) | Out-Null
            }
        }
    }

    # Apply block windows from passive_triggers (when=block_window).
    # These temporarily raise BlockChance and BlockAmount for the source + qualifying allies
    # until the source character has taken N turns (tracked via TurnsActed).
    foreach ($sourceName in @($chars.Keys)) {
        $sourceChar  = $chars[$sourceName]
        $abilityEntry = $sourceChar.AbilityEntry
        if (-not $abilityEntry -or -not $abilityEntry.PSObject.Properties['passive_triggers']) { continue }
        foreach ($t in @($abilityEntry.passive_triggers)) {
            if ([string]$t.when -ne 'block_window') { continue }

            # Check ally-count condition (e.g. "requires 3 DARING WARRIOR allies")
            $condTrait = if ($t.value -and $t.value.PSObject.Properties['conditionTrait']) { [string]$t.value.conditionTrait } else { $null }
            $condCount = if ($t.value -and $t.value.PSObject.Properties['conditionCount']) { [int]$t.value.conditionCount } else { 0 }
            if ($condTrait -and $condCount -gt 0) {
                $allyCount = @($chars.Values | Where-Object {
                    $_.Team -eq $sourceChar.Team -and $_ -ne $sourceChar -and $_.Traits -icontains $condTrait
                }).Count
                if ($allyCount -lt $condCount) { continue }
            }

            $bcMod         = if ($t.value.PSObject.Properties['blockChanceMod'])    { [double]$t.value.blockChanceMod }    else { 0.0 }
            $baMod         = if ($t.value.PSObject.Properties['blockAmountMod'])    { [double]$t.value.blockAmountMod }    else { 0.0 }
            $baMax         = if ($t.value.PSObject.Properties['blockAmountMax'])    { [double]$t.value.blockAmountMax }    else { 100.0 }
            $expiresTurns  = if ($t.value.PSObject.Properties['expiresAfterTurns']) { [int]$t.value.expiresAfterTurns }    else { 1 }
            $targetTrait   = if ($t.value.PSObject.Properties['conditionTrait'])    { [string]$t.value.conditionTrait }    else { $null }

            # Apply to all qualifying chars on the same team (source + allies with the trait)
            foreach ($tName in @($chars.Keys)) {
                $tChar = $chars[$tName]
                if ($tChar.Team -ne $sourceChar.Team) { continue }
                if ($targetTrait -and $tChar.Traits -notcontains $targetTrait) { continue }

                $origBC = $tChar.BlockChance
                $origBA = $tChar.BlockAmount
                $tChar.BlockChance = [Math]::Min($tChar.BlockChance + $bcMod, 100.0)
                $tChar.BlockAmount = [Math]::Min($tChar.BlockAmount + $baMod, $baMax)
                $tChar.BlockWindows.Add(@{
                    Source           = $sourceName
                    OrigBC           = $origBC
                    OrigBA           = $origBA
                    ExpiresAfterTurns = $expiresTurns
                }) | Out-Null
            }
            $nTargets = @($chars.Keys | Where-Object { $chars[$_].Team -eq $sourceChar.Team -and (-not $targetTrait -or $chars[$_].Traits -icontains $targetTrait) }).Count
            Write-Host ("  [BLOCK WINDOW] {0}: +{1}% Block Chance / +{2}% Block Amount (max {3}%) for {4} chars, expires after {5} turns" -f `
                $sourceName, $bcMod, $baMod, $baMax, $nTargets, $expiresTurns) -ForegroundColor Yellow
        }
    }

    # Apply 'always' passive triggers — permanent effects active for the whole fight.
    # Applied once at combat start: speed_mod reductions, always-on stat penalties, etc.
    foreach ($cName in @($chars.Keys)) {
        $cEntry = $chars[$cName].AbilityEntry
        if (-not $cEntry -or -not $cEntry.PSObject.Properties['passive_triggers']) { continue }
        $cTeam  = $chars[$cName].Team
        $eTeam  = if ($cTeam -eq 'attacker') { 'defender' } else { 'attacker' }
        foreach ($t in @($cEntry.passive_triggers)) {
            if ([string]$t.when -ne 'always') { continue }
            if ([string]$t.action -eq 'speed_mod') {
                $pct  = [double]$t.value   # e.g. -10
                $mult = 1.0 + ($pct / 100.0)
                $tgt  = [string]$t.target
                $targets = if ($tgt -eq 'all_enemies') { @($chars.Keys | Where-Object { $chars[$_].Team -eq $eTeam }) }
                           elseif ($tgt -eq 'all_allies') { @($chars.Keys | Where-Object { $chars[$_].Team -eq $cTeam }) }
                           else { @() }
                foreach ($tName in $targets) {
                    $chars[$tName].SpeedMod = [Math]::Max(0.1, $chars[$tName].SpeedMod * $mult)
                }
            }
        }
    }

    # Add trigger-based spawn blocks (e.g. Apocalypse: "enemy characters cannot spawn with Safeguard")
    # Stored at character entry level as passive_triggers[] (not in abilities.passive)
    foreach ($cName in @($chars.Keys)) {
        $cEntry = $chars[$cName].AbilityEntry
        if (-not $cEntry -or -not $cEntry.PSObject.Properties['passive_triggers']) { continue }
        foreach ($t in @($cEntry.passive_triggers)) {
            if ([string]$t.when -ne 'enemy_spawn' -or [string]$t.action -ne 'block_buff') { continue }
            $blockedBuffs = @($t.value)
            if ($blockedBuffs.Count -eq 0) { continue }
            $lockdowns.Add(@{
                CharName       = $cName
                Team           = $chars[$cName].Team
                LockedBuffs    = $blockedBuffs
                Condition      = "always"
                UntilFirstTurn = $false
            }) | Out-Null
        }
    }

    # Helper: check lockdowns at spawn time (all chars alive)
    $TestSpawnBuffBlocked = {
        param([string]$TargetTeam, [string]$BuffName)
        foreach ($ld in @($lockdowns)) {
            if ($ld.Team -eq $TargetTeam) { continue }
            if ($ld.LockedBuffs -notcontains $BuffName) { continue }
            # At spawn, source char always alive. Check condition.
            $condMet = $false
            switch ($ld.Condition) {
                "always" { $condMet = $true }
                "3_accursed" {
                    $n = @($chars.Values | Where-Object { $_.Team -eq $ld.Team -and $_.Traits -icontains 'ACCURSED' }).Count
                    $condMet = $n -ge 3
                }
                "3_NM" {
                    $n = @($chars.Values | Where-Object { $_.Team -eq $ld.Team -and $_.Traits -icontains 'NEW MUTANT' }).Count
                    $condMet = $n -ge 3
                }
                default {
                    if ($ld.Condition -match '^3_(.+)$') {
                        $t = $Matches[1].Replace('_',' ').ToUpper()
                        $n = @($chars.Values | Where-Object { $_.Team -eq $ld.Team -and $_.Traits -icontains $t }).Count
                        $condMet = $n -ge 3
                    }
                }
            }
            if ($condMet) { return $ld.CharName }
        }
        return $null
    }

    # Apply spawn buffs (Defense Up, Offense Up, Speed Up, Immunity, Stealth) from passives.json.
    # Checks both spawn_buff_grant and barrier_grant types (BM has Defense Up inside barrier_grant).
    # Lockdown passives (e.g. Hellverine blocks Defense Up on enemies) are respected.
    #
    # Cross-character grants: some passives grant buffs to allies (e.g. Hank Pym → Speed Up to
    # all ILLUMINATI allies). We resolve scope → recipient list, then apply + lockdown-check per recipient.
    #
    # Scope mapping (from passives.json scope field):
    #   self                        → source only
    #   self_and_X_allies           → source + teammates with trait X
    #   X_allies                    → teammates with trait X (not source)
    #   all_allies / self_and_allies → all teammates including source
    #   (anything else)             → source only
    function Get-SpawnBuffRecipients {
        param([string]$SourceName, [string]$Scope, [hashtable]$Chars)
        $sourceChar = $Chars[$SourceName]
        $team       = $sourceChar.Team
        $recipients = [System.Collections.Generic.List[string]]::new()

        if ($Scope -imatch '^self_and_(\w+)_allies$') {
            $trait = $Matches[1].ToUpper()  # e.g. ILLUMINATI, HERO, MUTANT
            foreach ($n in @($Chars.Keys)) {
                $ch = $Chars[$n]
                if ($ch.Team -ne $team) { continue }
                if ($n -eq $SourceName -or $ch.Traits -icontains $trait) {
                    $recipients.Add($n) | Out-Null
                }
            }
        } elseif ($Scope -imatch '^(\w+)_allies$') {
            $trait = $Matches[1].ToUpper()
            foreach ($n in @($Chars.Keys)) {
                $ch = $Chars[$n]
                if ($ch.Team -ne $team -or $n -eq $SourceName) { continue }
                if ($ch.Traits -icontains $trait) { $recipients.Add($n) | Out-Null }
            }
        } elseif ($Scope -imatch '^(all_allies|self_and_allies)$') {
            foreach ($n in @($Chars.Keys)) {
                if ($Chars[$n].Team -eq $team) { $recipients.Add($n) | Out-Null }
            }
        } else {
            # Default: self only
            $recipients.Add($SourceName) | Out-Null
        }
        return @($recipients)
    }

    if ($PassivesData) {
        foreach ($sourceName in @($chars.Keys)) {
            $sourceChar = $chars[$sourceName]
            $spawnEntries = @(Get-CharacterPassiveEntries -CharName $sourceName -PassivesData $PassivesData `
                -Types @("spawn_buff_grant","barrier_grant","spawn_buff"))
            foreach ($sb in $spawnEntries) {
                $trig  = [string]$sb.trigger
                $val   = [string]$sb.value
                $scope = if ($sb.PSObject.Properties['scope'] -and $sb.scope) { [string]$sb.scope } else { 'self' }
                if ($trig -ne "on_spawn" -and $trig -ne "spawn") { continue }
                if (-not $val) { continue }

                $recipients = Get-SpawnBuffRecipients -SourceName $sourceName -Scope $scope -Chars $chars
                Write-Debug "[SpawnBuff] $sourceName scope=$scope recips=$($recipients -join ',') val=$($val.Substring(0,[Math]::Min(60,$val.Length)))"

                foreach ($buffName in @("Defense Up","Offense Up","Speed Up","Immunity","Stealth","Deathproof","Safeguard")) {
                    if ($val -inotmatch "\b$([regex]::Escape($buffName))\b") { continue }
                    $dur = 2
                    if ($val -imatch "$([regex]::Escape($buffName))\s+(\d+)T") { $dur = [int]$Matches[1] }
                    elseif ($val -imatch "$([regex]::Escape($buffName))\s+for\s+(\d+)") { $dur = [int]$Matches[1] }

                    foreach ($recip in $recipients) {
                        $rc = $chars[$recip]
                        $blockedBy = & $TestSpawnBuffBlocked $rc.Team $buffName
                        Write-Debug "[SpawnBuff]   $buffName -> $recip (team=$($rc.Team)) blockedBy=$blockedBy"
                        if ($blockedBy) {
                            $spawnBlockLog.Add("  [SPAWN BLOCK] $sourceName tried to grant $buffName to $recip -- blocked by $blockedBy") | Out-Null
                            continue
                        }
                        $alreadyHas = $rc.Buffs | Where-Object { $_.Name -eq $buffName }
                        if (-not $alreadyHas) {
                            $rc.Buffs.Add(@{ Name = $buffName; Duration = $dur }) | Out-Null
                        }
                    }
                }
            }
        }
    }

    # Apply protection windows from passives.json (protection_window type).
    # Each ally with a protection_window passive adds their protection to qualifying teammates.
    if ($PassivesData) {
        foreach ($sourceName in @($chars.Keys)) {
            $sourceChar = $chars[$sourceName]
            $sourcePassiveEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $sourceName })[0]
            if (-not $sourcePassiveEntry) { continue }
            $pwEntries = @($sourcePassiveEntry.passives | Where-Object { $_.type -eq 'protection_window' })
            foreach ($pw in $pwEntries) {
                if (-not $pw.blocked_effects) { continue }
                $blockedList = @($pw.blocked_effects)
                $scopeTrait  = if ($pw.scope_trait)   { [string]$pw.scope_trait }   else { $null }
                $inclSelf    = if ($pw.PSObject.Properties['includes_self']) { [bool]$pw.includes_self } else { $true }

                # Apply protection to qualifying chars on the same team
                foreach ($targetName in @($chars.Keys)) {
                    $targetChar = $chars[$targetName]
                    if ($targetChar.Team -ne $sourceChar.Team) { continue }
                    if ($targetName -eq $sourceName -and -not $inclSelf) { continue }

                    # Trait filter for the protection scope
                    if ($scopeTrait) {
                        $tTraits = @($targetChar.Traits)
                        if ($tTraits -notcontains $scopeTrait) { continue }
                    }

                    $targetChar.ProtectionWindows.Add(@{
                        Source        = $sourceName
                        BlockedEffects = $blockedList
                    }) | Out-Null
                }
            }
        }
    }

    # ── Darkness spawn application ────────────────────────────────────────────
    # Knull (and any char with "On Spawn: apply Darkness to highest-Damage enemy") applies
    # +1 Darkness stack to the highest-EffectiveDMG enemy at spawn.
    # Sourced from passives.json "spawn_buff_grant" type with scope "highest_damage_enemy".
    if ($PassivesData) {
        foreach ($sourceName in @($chars.Keys)) {
            $spawnEntries = @(Get-CharacterPassiveEntries -CharName $sourceName -PassivesData $PassivesData `
                -Types @("spawn_buff_grant","passive_debuff_apply"))
            foreach ($sb in $spawnEntries) {
                $trig  = [string]$sb.trigger
                $scope = if ($sb.PSObject.Properties['scope'] -and $sb.scope) { [string]$sb.scope } else { '' }
                $val   = [string]$sb.value
                if ($trig -ne "on_spawn" -and $trig -ne "spawn") { continue }
                if ($scope -ne "highest_damage_enemy") { continue }
                if ($val -inotmatch '\bDarkness\b') { continue }

                $sourceChar = $chars[$sourceName]
                $enemyTeam  = if ($sourceChar.Team -eq 'attacker') { 'defender' } else { 'attacker' }
                $highest    = $chars.Keys | Where-Object { $chars[$_].Team -eq $enemyTeam -and -not $chars[$_].Dead } |
                              Sort-Object { [long]$chars[$_].Stats.EffectiveDMG } -Descending | Select-Object -First 1
                if (-not $highest) { continue }
                $tgtChar = $chars[$highest]
                $existing = @($tgtChar.Debuffs | Where-Object { $_.Name -eq "Darkness" })
                if ($existing.Count -gt 0) {
                    $existing[0]["Stacks"] = [int]$existing[0]["Stacks"] + 1
                } else {
                    $tgtChar.Debuffs.Add(@{ Name = "Darkness"; Stacks = 1 }) | Out-Null
                }
                $spawnBlockLog.Add("  [SPAWN DARK] $sourceName >> +1 Darkness -> $highest (highest DMG: $($tgtChar.Stats.EffectiveDMG.ToString('N0')))") | Out-Null
            }
        }
    }

    # ── Spawn attacks ──────────────────────────────────────────────────────────
    # Fire before combat loop — attacks listed as "On Spawn: Before other characters' standard On Spawn effects..."
    # Currently handles: attack_highest_speed (target = highest_speed_enemy:TRAIT)
    # Build a minimal state object so we can log via Add-SandboxLog
    $spawnState = @{
        Turn          = 0
        Winner        = $null
        Mode          = $Mode
        MaxTurns      = $MaxTurns
        RecentLog     = [System.Collections.Generic.List[string]]::new()
        FullLog       = [System.Collections.Generic.List[string]]::new()
        Chars         = $chars
        Lockdowns     = $lockdowns
        SBFillBlocks  = $sbFillBlocks
        SpawnBlockLog = $spawnBlockLog
    }

    foreach ($sourceName in @($chars.Keys)) {
        $sourceChar = $chars[$sourceName]
        if (-not $sourceChar.AbilityEntry -or -not $sourceChar.AbilityEntry.PSObject.Properties['passive_triggers']) { continue }
        foreach ($t in @($sourceChar.AbilityEntry.passive_triggers)) {
            if ([string]$t.when -ne 'on_spawn_attack') { continue }
            if ([string]$t.action -ne 'attack_highest_speed') { continue }

            $tgtSpec = [string]$t.target  # e.g. "highest_speed_enemy:PROTECTOR"
            $tgtTrait = $tgtSpec -replace '^highest_speed_enemy:',''
            $pct       = if ($t.value.PSObject.Properties['pct']) { [double]$t.value.pct } else { 100.0 }

            # Condition check
            $condTrait = if ($t.value.PSObject.Properties['conditionTrait']) { [string]$t.value.conditionTrait } else { $null }
            $condCount = if ($t.value.PSObject.Properties['conditionCount']) { [int]$t.value.conditionCount } else { 0 }
            $condEffects  = if ($t.value.PSObject.Properties['conditionalEffects']) { @($t.value.conditionalEffects) } else { @() }
            $condDuration = if ($t.value.PSObject.Properties['effectDuration']) { [int]$t.value.effectDuration } else { 2 }
            $condMet = $false
            if ($condTrait -and $condCount -gt 0) {
                $allyCount = @($chars.Values | Where-Object { $_.Team -eq $sourceChar.Team -and $_ -ne $sourceChar -and $_.Traits -icontains $condTrait }).Count
                $condMet = $allyCount -ge $condCount
            }

            # Find highest-speed enemy with target trait
            $enemyTeam = if ($sourceChar.Team -eq 'attacker') { 'defender' } else { 'attacker' }
            $candidates = @($chars.Keys | Where-Object {
                $c = $chars[$_]
                $c.Team -eq $enemyTeam -and -not $c.Dead -and ($tgtTrait -eq '' -or $c.Traits -icontains $tgtTrait)
            } | Sort-Object { [double]$chars[$_].Stats.Speed } -Descending)

            if ($candidates.Count -eq 0) {
                Add-SandboxLog -State $spawnState -Message "[SPAWN ATTACK] $sourceName >> no enemy $tgtTrait found"
                continue
            }
            $tgtName = $candidates[0]
            $tgtChar = $chars[$tgtName]

            # Compute damage: attacker DMG × pct (no Defense Up active yet, no crit for spawn attack)
            $baseDmg = [long][Math]::Round([double]$sourceChar.Stats.EffectiveDMG * $pct / 100.0 * 1.50)
            $bAbs = [ref]0L; $wasBlocked = [ref]$false
            $result = Apply-DamageToChar -Char $tgtChar -DamageAmount $baseDmg -BarrierAbsorbed $bAbs -WasBlocked $wasBlocked
            $bNote   = if ($bAbs.Value -gt 0)   { " (Barrier: $($bAbs.Value.ToString('N0')))" } else { "" }
            $blkNote = if ($wasBlocked.Value)    { " [BLOCKED $([int]$tgtChar.BlockAmount)%]" } else { "" }
            $deadNote = if ($result -eq "dead") { " [DEAD]" } elseif ($result -eq "deathproof") { " [DEATHPROOF]" } elseif ($result -eq "ccr_survival") { " [CCR SURVIVED - full heal]" } else { " ($($tgtChar.CurrentHP.ToString('N0')) HP left)" }
            Add-SandboxLog -State $spawnState -Message "[SPAWN ATTACK] $sourceName >> $tgtName (highest-SPD $tgtTrait, ${pct}%): $($baseDmg.ToString('N0'))$bNote$blkNote$deadNote"

            # Apply conditional debuffs if condition met
            if ($condMet -and $condEffects.Count -gt 0) {
                foreach ($eff in $condEffects) {
                    if (-not $tgtChar.Dead) {
                        $tgtChar.Debuffs.Add(@{ Name = $eff; Duration = $condDuration }) | Out-Null
                    }
                }
                $effStr = $condEffects -join ', '
                Add-SandboxLog -State $spawnState -Message "  [COND] $condTrait x$condCount met >> applied $effStr ($condDuration T) to $tgtName"
            }
        }
    }

    # ── Revive initialization ──────────────────────────────────────────────────
    # Grant ReviveOnce from on_spawn revive passives; mark chars that can't be revived.
    # Populate GlobalNoRevive for "while alive" passive sources (Eclipse, Mephisto).
    $globalNoRevive = [System.Collections.Generic.List[hashtable]]::new()
    if ($PassivesData) {
        foreach ($cName in @($chars.Keys)) {
            $cChar  = $chars[$cName]
            $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $cName })[0]
            if (-not $pEntry) { continue }
            foreach ($p in @($pEntry.passives)) {
                $pType  = [string]$p.type
                $pTrig  = [string]$p.trigger
                $pScope = if ($p.PSObject.Properties['scope'] -and $p.scope) { [string]$p.scope } else { '' }
                $pVal   = [string]$p.value
                $trReq  = if ($p.PSObject.Properties['trait_required'] -and $p.trait_required) { [string]$p.trait_required } else { $null }

                # on_spawn revive → grant ReviveOnce to self or allies
                if ($pType -eq 'revive' -and $pTrig -eq 'on_spawn') {
                    $hpPct = if ($pVal -imatch '(\d+)%') { [int]$Matches[1] } else { 30 }
                    if ($pScope -eq 'self' -or $pScope -eq '') {
                        if (-not $trReq -or $cChar.Traits -icontains $trReq) {
                            $cChar.ReviveOnce = $hpPct
                            $spawnBlockLog.Add("  [REVIVE ONCE] $cName - Revive Once at ${hpPct}% HP on spawn") | Out-Null
                        }
                    } elseif ($pScope -eq 'all_allies') {
                        foreach ($aName in @($chars.Keys | Where-Object { $chars[$_].Team -eq $cChar.Team -and $_ -ne $cName })) {
                            $aChar = $chars[$aName]
                            if (-not $trReq -or $aChar.Traits -icontains $trReq) {
                                $aChar.ReviveOnce = $hpPct
                                $spawnBlockLog.Add("  [REVIVE ONCE] $aName - Revive Once at ${hpPct}% HP (from $cName)") | Out-Null
                            }
                        }
                    }
                }

                # no_revive scope:self permanent → this char can never be revived
                if ($pType -eq 'no_revive_on_kill' -and $pScope -eq 'self' -and $pTrig -eq 'passive_permanent') {
                    $cChar.CannotBeRevived = $true
                    $spawnBlockLog.Add("  [CANNOT REVIVE] $cName cannot be revived (permanent)") | Out-Null
                }

                # Global no-revive while alive (Eclipse: all_enemies, Mephisto: all_characters)
                if ($pType -eq 'no_revive_on_kill' -and $pTrig -eq 'passive_permanent' -and
                    ($pScope -eq 'all_enemies' -or $pScope -eq 'all_characters')) {
                    $globalNoRevive.Add(@{ CharName = $cName; Team = $cChar.Team; Scope = $pScope }) | Out-Null
                    $spawnBlockLog.Add("  [GLOBAL NO-REVIVE] $cName prevents revives while alive (scope: $pScope)") | Out-Null
                }

                # Cosmic Control Rod: on_spawn death_prevention for Annihilus
                if ($pType -eq 'death_prevention' -and $pTrig -eq 'on_spawn' -and $pScope -eq 'self') {
                    $cChar.CosmicControlRod = $true
                    $spawnBlockLog.Add("  [CCR] $cName - Cosmic Control Rod active (survives first lethal hit; counters every enemy turn)") | Out-Null
                }
            }
        }
    }

    # ── Passive cliff initialization ───────────────────────────────────────────
    # Build the list of passive cliffs from passive_cliff entries in passives.json.
    # Each cliff: { Team, CliffAt (alive count at which system collapses), Description, SourceChar, TraitFilter, Crossed }
    $passiveCliffs = [System.Collections.Generic.List[hashtable]]::new()
    if ($PassivesData) {
        foreach ($cName in @($chars.Keys)) {
            $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $cName })[0]
            if (-not $pEntry) { continue }
            foreach ($p in @($pEntry.passives | Where-Object { $_.type -eq 'passive_cliff' })) {
                $pTrig = [string]$p.trigger
                if ($pTrig -imatch 'matchup_note') { continue }  # skip informational matchup entries

                $pVal = [string]$p.value

                # Parse minimum alive count required for the system to function
                # "requires N+ alive" → system needs N+ alive, cliff at N-1
                # "cliff = N ... alive" → system collapses at N alive, cliff at N
                $cliffAt = 3  # sensible default
                if ($pVal -imatch 'requires\s+(\d+)\+\s+alive') {
                    $cliffAt = [int]$Matches[1] - 1
                } elseif ($pVal -imatch 'cliff\s*=\s*(\d+)') {
                    $cliffAt = [int]$Matches[1]
                }

                # Derive trait filter: use trait_required if set, else infer from scope
                $pScope = if ($p.PSObject.Properties['scope'] -and $p.scope) { [string]$p.scope } else { '' }
                $trReq  = if ($p.PSObject.Properties['trait_required'] -and $p.trait_required) { [string]$p.trait_required } else { $null }
                $traitFilter = if ($trReq) { $trReq.ToUpper() }
                               elseif ($pScope -imatch 'starjammer') { 'STARJAMMER' }
                               elseif ($pScope -imatch 'daring_warrior') { 'DARING WARRIOR' }
                               else { $null }

                $passiveCliffs.Add(@{
                    Team        = $chars[$cName].Team
                    CliffAt     = $cliffAt
                    Description = $pVal
                    SourceChar  = $cName
                    TraitFilter = $traitFilter
                    Crossed     = $false
                }) | Out-Null
                $spawnBlockLog.Add("  [CLIFF] $cName team: passive cliff at $cliffAt alive (trait: $traitFilter)") | Out-Null
            }
        }
    }

    # Transfer spawn log into the final state log
    $spawnState.FullLog.AddRange($spawnState.RecentLog) | Out-Null
    # Also transfer spawn block/dark log so auto-mode output captures Darkness and lockdowns at spawn
    foreach ($entry in @($spawnBlockLog)) {
        $spawnState.FullLog.Add($entry) | Out-Null
    }

    return @{
        Turn          = 0
        Winner        = $null
        Mode          = $Mode
        MaxTurns      = $MaxTurns
        RecentLog     = $spawnState.RecentLog
        FullLog       = $spawnState.FullLog
        Chars         = $chars
        Lockdowns     = $lockdowns
        SBFillBlocks  = $sbFillBlocks
        SpawnBlockLog = $spawnBlockLog
        BFEs          = [ordered]@{}   # active battlefield effects: Name -> descriptor hashtable
        GlobalNoRevive = $globalNoRevive  # {CharName, Team, Scope} - "while alive" no-revive passives
        PassiveCliffs  = $passiveCliffs   # {Team, CliffAt, Description, SourceChar, TraitFilter, Crossed}
    }
}

# ==========================================
# BATTLEFIELD EFFECTS (BFE)
# ==========================================

function Set-BattlefieldEffect {
    # Clears any existing BFE on the same side and sets a new one.
    # Blocked if alive Annihilus with CosmicControlRod is on the AffectedTeam side.
    param($State, [string]$Name, [string]$AffectedTeam, [string]$Source)
    # CCR block: Annihilus prevents enemies from applying BFEs to his team's side
    $aniBlocker = @($State.Chars.Keys | Where-Object {
        $State.Chars[$_].Team -eq $AffectedTeam -and
        -not $State.Chars[$_].Dead -and
        $State.Chars[$_].CosmicControlRod
    })[0]
    if ($aniBlocker) {
        Add-SandboxLog -State $State -Message ("  [BFE BLOCKED] $Name blocked by $aniBlocker (Cosmic Control Rod)")
        return
    }
    # Remove any BFE currently on that side
    $toRemove = @($State.BFEs.Keys | Where-Object { $State.BFEs[$_].AffectedTeam -eq $AffectedTeam })
    foreach ($k in $toRemove) { $State.BFEs.Remove($k) | Out-Null }
    $State.BFEs[$Name] = @{ Name = $Name; AffectedTeam = $AffectedTeam; Source = $Source }
    Add-SandboxLog -State $State -Message "  [BFE SET] $Name (affects $AffectedTeam team, set by $Source)"
}

function Invoke-BFEAllFathersFury {
    # Odin fires Gungnir's Onslaught (280% Piercing AoE) at end of every enemy turn.
    # The BFE affects the enemies OF ODIN (their turns trigger the counter).
    # Cannot be counterattacked per ability text.
    param($State, $PassivesData = $null)
    # Find Odin — he could be on either team
    $odinName = $State.Chars.Keys | Where-Object { $_ -eq 'ODIN' -and -not $State.Chars[$_].Dead } | Select-Object -First 1
    if (-not $odinName) { return }   # Odin dead — BFE still active but no one fires it
    $odin = $State.Chars[$odinName]
    if (Test-IsStunned -Char $odin) { return }   # stunned Odin can't counter

    $enemyTeam = if ($odin.Team -eq 'attacker') { 'defender' } else { 'attacker' }
    $aliveEnemies = @(Get-AliveTeam -State $State -Team $enemyTeam)
    if ($aliveEnemies.Count -eq 0) { return }

    # Get Odin's basic ability pct (280% = 2.80)
    $entry = $odin.AbilityEntry
    if (-not $entry -or -not $entry.abilities.basic) { return }
    $basicAb = $entry.abilities.basic
    $hits = @($basicAb.damage_hits)
    if ($hits.Count -eq 0) { return }
    $pct = [double]$hits[0].pct   # 2.80

    # One crit roll for the entire counter (reuse same logic as regular abilities)
    $cc       = [double]$odin.Stats.EffectiveCC
    $critRoll = Get-Random -Minimum 0 -Maximum 100
    $wasCrit  = $critRoll -lt $cc
    $critMult = if ($wasCrit) { [float]$odin.Stats.CritMultiplier } else { 1.0 }
    $critNote = if ($wasCrit) { " [CRIT]" } else { "" }

    Add-SandboxLog -State $State -Message "[BFE ALL-FATHER'S FURY] $odinName >> Gungnir's Onslaught [AoE counter]$critNote"

    $bfeKills = [System.Collections.Generic.List[string]]::new()
    foreach ($tName in $aliveEnemies) {
        $tChar = $State.Chars[$tName]
        if ($tChar.Dead) { continue }
        $defUp = Has-Buff -Char $tChar -BuffName "Defense Up"
        # Odin basic ignores Defense Up (per ability text)
        $hitDmg = [long][Math]::Round((Get-DamageEstimate `
            -AttackerDmgStat      ([float]$odin.Stats.EffectiveDMG) `
            -AbilityMultiplier    $pct `
            -CritMultiplier       $critMult `
            -VulnerableStacks     (Get-VulnerableStacks -Char $tChar) `
            -ArmorStat            0.0 `
            -IsPiercing:$true `
            -DefenseUp:$false `
            -OffenseUp:(Has-Buff -Char $odin -BuffName "Offense Up") `
            -CrucibleVillainBonus 0.50 `
            -IsoModifier          1.0))
        $bAbs = [ref]0L; $wasBlocked = [ref]$false
        $result = Apply-DamageToChar -Char $tChar -DamageAmount $hitDmg -BarrierAbsorbed $bAbs -WasBlocked $wasBlocked
        $bNote   = if ($bAbs.Value -gt 0) { " (Barrier: $($bAbs.Value.ToString('N0')))" } else { "" }
        $blkNote = if ($wasBlocked.Value) { " [BLOCKED $([int]$tChar.BlockAmount)%]" } else { "" }
        if ($result -eq "dead") {
            $bfeKills.Add($tName) | Out-Null
            Add-SandboxLog -State $State -Message "  -> $tName`: $($hitDmg.ToString('N0'))$bNote$blkNote [DEAD]"
        } elseif ($result -eq "deathproof") {
            Add-SandboxLog -State $State -Message "  -> $tName`: $($hitDmg.ToString('N0'))$bNote$blkNote [DEATHPROOF]"
        } elseif ($result -eq "ccr_survival") {
            Add-SandboxLog -State $State -Message ("  -> " + $tName + ": $($hitDmg.ToString('N0'))$bNote$blkNote [!! CCR SURVIVED -- Cosmic Control Rod cleared, healed to $($tChar.CurrentHP.ToString('N0')) HP]")
        } else {
            $hpPct = if ($tChar.MaxHP -gt 0) { [int]($tChar.CurrentHP / $tChar.MaxHP * 100) } else { 0 }
            Add-SandboxLog -State $State -Message "  -> $tName`: $($hitDmg.ToString('N0'))$bNote$blkNote ($($tChar.CurrentHP.ToString('N0')) HP, ${hpPct}%)"
        }
    }
    # BFE basic does not carry no_revive_on_kill — revive check applies
    Resolve-PostAbilityRevives -State $State -AllKills $bfeKills -AbilityNoRevive $false -PassivesData $PassivesData
}

function Invoke-BFETurnStart {
    # Fires BFE effects at the START of an actor's turn.
    # Enveloping Darkness: +1 Darkness + flip Immunity (remove it).
    param($State, [string]$ActorName)
    $actor = $State.Chars[$ActorName]
    if ($actor.Dead) { return }

    foreach ($bfeName in @($State.BFEs.Keys)) {
        $bfe = $State.BFEs[$bfeName]
        if ($bfe.AffectedTeam -ne $actor.Team) { continue }

        switch ($bfeName) {
            "Enveloping Darkness" {
                # +1 Darkness stack
                $existing = @($actor.Debuffs | Where-Object { $_.Name -eq "Darkness" })
                if ($existing.Count -gt 0) {
                    $existing[0]["Stacks"] = [Math]::Min(5, [int]$existing[0]["Stacks"] + 1)
                } else {
                    $actor.Debuffs.Add(@{ Name = "Darkness"; Stacks = 1 }) | Out-Null
                }
                $newStacks = Get-DarknessStacks -Char $actor
                Add-SandboxLog -State $State -Message "  [BFE ENVELOPING DARKNESS] $ActorName +1 Darkness (now x$newStacks)"
                # Flip Immunity: remove Immunity buff if present
                $immBuff = @($actor.Buffs | Where-Object { $_.Name -eq "Immunity" })
                if ($immBuff.Count -gt 0) {
                    $actor.Buffs.Remove($immBuff[0]) | Out-Null
                    Add-SandboxLog -State $State -Message "  [BFE ENVELOPING DARKNESS] $ActorName Immunity flipped (removed)"
                }
            }
        }
    }
}

function Invoke-BFETurnEnd {
    # Fires BFE effects at the END of an actor's turn.
    # All-Father's Fury: Odin counters with Gungnir's Onslaught.
    # Enveloping Darkness: +1 Slow (max 3 stacks).
    param($State, [string]$ActorName, $PassivesData = $null)
    $actor = $State.Chars[$ActorName]
    if ($actor.Dead) { return }

    foreach ($bfeName in @($State.BFEs.Keys)) {
        $bfe = $State.BFEs[$bfeName]
        if ($bfe.AffectedTeam -ne $actor.Team) { continue }

        switch ($bfeName) {
            "All-Father's Fury" {
                Invoke-BFEAllFathersFury -State $State -PassivesData $PassivesData
            }
            "Enveloping Darkness" {
                # +1 Slow, max 3 stacks
                $existing = @($actor.Debuffs | Where-Object { $_.Name -eq "Slow" })
                if ($existing.Count -gt 0) {
                    if (-not $existing[0].Contains("Stacks")) {
                        # Convert duration-based Slow to stacked Slow
                        $actor.Debuffs.Remove($existing[0]) | Out-Null
                        $actor.Debuffs.Add(@{ Name = "Slow"; Stacks = 1 }) | Out-Null
                    } else {
                        $existing[0]["Stacks"] = [Math]::Min(3, [int]$existing[0]["Stacks"] + 1)
                    }
                } else {
                    $actor.Debuffs.Add(@{ Name = "Slow"; Stacks = 1 }) | Out-Null
                }
                $slowStacks = @($actor.Debuffs | Where-Object { $_.Name -eq "Slow" }) | Select-Object -First 1
                $st = if ($slowStacks -and $slowStacks.Contains("Stacks")) { $slowStacks["Stacks"] } else { 1 }
                Add-SandboxLog -State $State -Message "  [BFE ENVELOPING DARKNESS] $ActorName +1 Slow (now x$st)"
            }
        }
    }
}

function Invoke-CCRCounter {
    # Annihilus: while CosmicControlRod active, fires Basic (300% primary, cannot_be_counterattacked)
    # at the end of every enemy turn. Mirrors the Odin BFE pattern.
    param($State, [string]$EnemyActorName, $PassivesData = $null)
    $enemy = $State.Chars[$EnemyActorName]
    if (-not $enemy -or $enemy.Dead) { return }
    $enemyTeam = $enemy.Team
    $aniTeam   = if ($enemyTeam -eq 'attacker') { 'defender' } else { 'attacker' }

    # Find alive Annihilus with CCR on the opposing side
    $aniName = @($State.Chars.Keys | Where-Object {
        $State.Chars[$_].Team -eq $aniTeam -and
        -not $State.Chars[$_].Dead -and
        $State.Chars[$_].CosmicControlRod
    })[0]
    if (-not $aniName) { return }

    $ani     = $State.Chars[$aniName]
    $hitPct  = 3.0   # 300% basic damage
    $dmgStat = if ($ani.Stats.EffectiveDMG) { [long]$ani.Stats.EffectiveDMG } else { 0L }
    $hitDmg  = [long][Math]::Round([double]$dmgStat * $hitPct * 1.50)
    Add-SandboxLog -State $State -Message ("[CCR COUNTER] $aniName >> $EnemyActorName (Negative Zone Power 300%): $($hitDmg.ToString('N0'))")

    $bAbs = [ref]0L; $wasBlocked = [ref]$false
    $result = Apply-DamageToChar -Char $enemy -DamageAmount $hitDmg -BarrierAbsorbed $bAbs -WasBlocked $wasBlocked
    $bNote   = if ($bAbs.Value -gt 0)  { " (Barrier: $($bAbs.Value.ToString('N0')))" } else { "" }
    $blkNote = if ($wasBlocked.Value)  { " [BLOCKED $([int]$enemy.BlockAmount)%]" } else { "" }
    if ($result -eq "dead") {
        Add-SandboxLog -State $State -Message ("  -> " + $EnemyActorName + ": $($hitDmg.ToString('N0'))$bNote$blkNote [DEAD]")
        $ccrKills = [System.Collections.Generic.List[string]]::new()
        $ccrKills.Add($EnemyActorName) | Out-Null
        Trigger-OnKillPassives -State $State -KillerName $aniName -PassivesData $PassivesData
        Resolve-PostAbilityRevives -State $State -AllKills $ccrKills -AbilityNoRevive $false -PassivesData $PassivesData
    } elseif ($result -eq "deathproof") {
        Add-SandboxLog -State $State -Message ("  -> " + $EnemyActorName + ": $($hitDmg.ToString('N0'))$bNote$blkNote [DEATHPROOF]")
    } elseif ($result -eq "ccr_survival") {
        Add-SandboxLog -State $State -Message ("  -> " + $EnemyActorName + ": $($hitDmg.ToString('N0'))$bNote$blkNote [!! CCR SURVIVED -- full heal]")
    } else {
        $hpPct = if ($enemy.MaxHP -gt 0) { [int]($enemy.CurrentHP / $enemy.MaxHP * 100) } else { 0 }
        Add-SandboxLog -State $State -Message ("  -> " + $EnemyActorName + ": $($hitDmg.ToString('N0'))$bNote$blkNote ($($enemy.CurrentHP.ToString('N0')) HP, ${hpPct}%)")
    }

    # +15% SB fill for Annihilus after basic
    $ani.SpeedBar = [Math]::Min(100.0, $ani.SpeedBar + 15.0)
}

# ==========================================
# TURN ENGINE
# ==========================================

function Get-AliveChars {
    param($State)
    return @($State.Chars.Keys | Where-Object { -not $State.Chars[$_].Dead })
}

function Get-AliveTeam {
    param($State, [string]$Team)
    return @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $Team -and -not $State.Chars[$_].Dead })
}

function Advance-ToNextActor {
    # Fills speed bars until at least one character reaches 100.
    # Ties in speed are broken randomly (as in the real game).
    param($State)
    $alive = @(Get-AliveChars -State $State)
    if ($alive.Count -eq 0) { return @() }

    $minTick = [double]::MaxValue
    foreach ($name in $alive) {
        $c = $State.Chars[$name]
        $effSpd = [double]$c.Stats.Speed * [double]$c.SpeedMod
        if ($effSpd -le 0) { $effSpd = 1.0 }
        $needed = (100.0 - $c.SpeedBar) / $effSpd
        if ($needed -lt $minTick) { $minTick = $needed }
    }
    foreach ($name in $alive) {
        $c = $State.Chars[$name]
        $effSpd = [double]$c.Stats.Speed * [double]$c.SpeedMod
        if ($effSpd -le 0) { $effSpd = 1.0 }
        $c.SpeedBar += $effSpd * $minTick
    }

    # Sort ready characters: speed desc, ties broken randomly via per-character random key
    # The random key is stable within a sort pass but varies each time Advance-ToNextActor is called
    return @($alive | Where-Object { $State.Chars[$_].SpeedBar -ge 99.99 } |
             Sort-Object @{E = { $State.Chars[$_].Stats.Speed }; D = $true },
                         @{E = { Get-Random }; D = $true })
}

function Tick-Buffs {
    param([hashtable]$Char)
    $toRemoveB = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($b in $Char.Buffs) {
        if ($b.Contains("Duration") -and $b["Duration"] -is [int]) {
            $b["Duration"]--
            if ($b["Duration"] -le 0) { $toRemoveB.Add($b) | Out-Null }
        }
    }
    foreach ($b in $toRemoveB) { $Char.Buffs.Remove($b) | Out-Null }

    $toRemoveD = [System.Collections.Generic.List[hashtable]]::new()
    foreach ($d in $Char.Debuffs) {
        if ($d.Contains("Duration") -and $d["Duration"] -is [int]) {
            $d["Duration"]--
            if ($d["Duration"] -le 0) { $toRemoveD.Add($d) | Out-Null }
        }
    }
    foreach ($d in $toRemoveD) { $Char.Debuffs.Remove($d) | Out-Null }
}

# ==========================================
# PASSIVE TRIGGER SYSTEM
# ==========================================

function Get-TriggerTargets {
    param($State, [string]$ActorName, [string]$TargetSpec)
    $actor     = $State.Chars[$ActorName]
    $actorTeam = $actor.Team
    $enemyTeam = if ($actorTeam -eq 'attacker') { 'defender' } else { 'attacker' }

    switch -Wildcard ($TargetSpec) {
        'self'            { return @($ActorName) }
        'all_enemies'     { return @(Get-AliveTeam -State $State -Team $enemyTeam) }
        'all_allies'      { return @(Get-AliveTeam -State $State -Team $actorTeam) }
        'self_and_allies' {
            $r = [System.Collections.Generic.List[string]]::new()
            foreach ($n in @(Get-AliveTeam -State $State -Team $actorTeam)) { $r.Add($n) | Out-Null }
            if (-not $r.Contains($ActorName)) { $r.Add($ActorName) | Out-Null }
            return @($r)
        }
        'trait_allies:*' {
            $trait = $TargetSpec -replace '^trait_allies:',''
            return @(Get-AliveTeam -State $State -Team $actorTeam | Where-Object {
                $State.Chars[$_].Traits -icontains $trait
            })
        }
        default           { return @() }
    }
}

function Invoke-PassiveTriggers {
    # Fires structured passive triggers (from abilities.passive.triggers[]) for a character
    # at the specified moment (on_spawn, on_turn, on_kill, on_attacked).
    param($State, [string]$ActorName, [string]$When)
    $actor = $State.Chars[$ActorName]
    if (-not $actor -or $actor.Dead) { return }
    $ae = $actor.AbilityEntry
    if (-not $ae -or -not $ae.PSObject.Properties['passive_triggers']) { return }

    foreach ($t in @($ae.passive_triggers)) {
        if ([string]$t.when -ne $When) { continue }

        $action = [string]$t.action
        $target = [string]$t.target
        $value  = $t.value
        $targets = @(Get-TriggerTargets -State $State -ActorName $ActorName -TargetSpec $target)

        switch ($action) {
            'heal' {
                $healPct = [double]$value
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    $amt = [long][Math]::Round([double]$tChar.MaxHP * $healPct / 100.0)
                    if ($amt -le 0) { continue }
                    $before = $tChar.CurrentHP
                    $tChar.CurrentHP = [Math]::Min($tChar.CurrentHP + $amt, $tChar.MaxHP)
                    $actual = $tChar.CurrentHP - $before
                    if ($actual -gt 0) {
                        Add-SandboxLog -State $State -Message "  [PASSIVE:$ActorName] HEAL $tName +$($actual.ToString('N0')) HP ($healPct% MaxHP)"
                    }
                }
            }
            'cleanse' {
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    $n = $tChar.Debuffs.Count
                    $tChar.Debuffs.Clear()
                    if ($n -gt 0) {
                        Add-SandboxLog -State $State -Message "  [PASSIVE:$ActorName] CLEANSE $tName ($n debuffs cleared)"
                    }
                }
            }
            'speed_mod' {
                $pct = [double]$value  # e.g. -10 means -10%
                $mult = 1.0 + ($pct / 100.0)
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    $old = $tChar.SpeedMod
                    $tChar.SpeedMod = [Math]::Max(0.1, $tChar.SpeedMod * $mult)
                    $effSpd = [int]([double]$tChar.Stats.Speed * $tChar.SpeedMod)
                }
                $sign = if ($pct -lt 0) { "" } else { "+" }
                Add-SandboxLog -State $State -Message "  [PASSIVE:$ActorName] SPD ${sign}${pct}% -> $($targets -join ', ')"
            }
            'fill_speed_bar' {
                $fillPct = [double]$value
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    $sbBlocker = Test-SpeedBarFillBlocked -State $State -TargetChar $tChar
                    if ($sbBlocker) {
                        Add-SandboxLog -State $State -Message ("  [PASSIVE:" + $ActorName + "] SB fill BLOCKED for " + $tName + " by " + $sbBlocker)
                        continue
                    }
                    $tChar.SpeedBar = [Math]::Min(100.0, $tChar.SpeedBar + $fillPct)
                }
            }
            'grant_energy' {
                $en = [int]$value
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    $tChar.Energy += $en
                    Add-SandboxLog -State $State -Message "  [PASSIVE:$ActorName] +${en}E -> $tName"
                }
            }
            'grant_buff' {
                $buffs = @($value) | Where-Object { $_ -and [string]$_ -ne '' }
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    foreach ($buffName in $buffs) {
                        $bn = [string]$buffName
                        if (-not $bn -or $bn.Length -lt 2) { continue }
                        if (-not ($tChar.Buffs | Where-Object { $_.Name -eq $bn })) {
                            $tChar.Buffs.Add(@{ Name = $bn; Duration = 2 }) | Out-Null
                        }
                    }
                }
            }
            'reduce_speed_bar' {
                # Reduce Speed Bar of target characters by X%. Negative fill (cannot go below 0).
                $reducePct = [double]$value
                foreach ($tName in $targets) {
                    $tChar = $State.Chars[$tName]
                    if (-not $tChar -or $tChar.Dead) { continue }
                    $before = $tChar.SpeedBar
                    $tChar.SpeedBar = [Math]::Max(0.0, $tChar.SpeedBar - $reducePct)
                    $reduced = $before - $tChar.SpeedBar
                    if ($reduced -gt 0) {
                        Add-SandboxLog -State $State -Message "  [PASSIVE:$ActorName] SB -${reducePct}% -> $tName (now $([int]$tChar.SpeedBar)%)"
                    }
                }
            }
            'counterattack' {
                # on_attacked counterattack from passive_triggers[]. Fires basic against the $AttackerContext.
                # The invoker must pass -AttackerContext so we know who to counter against.
                # Chance check: value = percentage (e.g. 100 = always).
                # Note: passives.json "counterattack" type is handled via Invoke-CounterAttack separately.
                # This branch handles passive_triggers[] counterattack entries (parsed from ability text).
                $chancePct = [double]$value
                if ((Get-Random -Minimum 0 -Maximum 100) -ge $chancePct) { break }
                $attackerCtx = if ($State.Contains('_CounterAttackerCtx')) { $State['_CounterAttackerCtx'] } else { $null }
                if (-not $attackerCtx -or -not $State.Chars.Contains($attackerCtx)) { break }
                $atkChar = $State.Chars[$attackerCtx]
                if ($atkChar.Dead) { break }
                Add-SandboxLog -State $State -Message "  [PASSIVE:$ActorName] COUNTERATTACK >> $attackerCtx"
                Invoke-ForcedAttack -State $State -AttackerName $ActorName -TargetName $attackerCtx `
                    -Label "COUNTER" -DmgBonus 0.0
            }
        }
    }
}

# ==========================================
# ABILITY SYSTEM
# ==========================================

function Get-AvailableAbilities {
    param([hashtable]$Char)
    $result = [ordered]@{}
    $entry = $Char.AbilityEntry
    if (-not $entry -or -not $entry.abilities) { return $result }
    foreach ($key in @("basic", "special", "ultimate")) {
        $ab = $entry.abilities.$key
        if (-not $ab) { continue }
        $cost = if ($null -ne $ab.energy_cost) { [int]$ab.energy_cost } else { 0 }
        # Include all abilities -- heals, cleanses, and buff-only abilities have no damage_hits
        # but are still valid actions. Invoke-SandboxAbility handles the zero-damage case.
        $result[$key] = @{
            Key        = $key
            Name       = $ab.name
            AbilityObj = $ab
            EnergyCost = $cost
            Ready      = ($Char.Energy -ge $cost)
        }
    }
    return $result
}

function Get-AbilityHasDamage {
    param($Ab)
    return ($Ab.damage_hits -and @($Ab.damage_hits).Count -gt 0) -or
           ($Ab.hp_pct_hits -and @($Ab.hp_pct_hits).Count -gt 0)
}

function Select-AIAbility {
    # Priority: damage ultimate > damage special > heal/support special > damage basic > basic
    param([hashtable]$Char, [hashtable]$State = $null)
    $avail = Get-AvailableAbilities -Char $Char
    # Pass 1: damage-dealing ultimate or special (highest impact)
    foreach ($key in @("ultimate", "special")) {
        if ($avail.Contains($key) -and $avail[$key].Ready -and
            (Get-AbilityHasDamage -Ab $avail[$key].AbilityObj)) {
            return $key
        }
    }
    # Pass 2: support/heal special or ultimate — use if any ally is below 80% HP
    # (don't waste a heal if everyone is full)
    $allyNeedHeal = $false
    if ($State) {
        $allyNeedHeal = @($State.Chars.Values | Where-Object {
            $_.Team -eq $Char.Team -and -not $_.Dead -and
            $_.MaxHP -gt 0 -and ($_.CurrentHP / $_.MaxHP) -lt 0.80
        }).Count -gt 0
    }
    foreach ($key in @("ultimate", "special")) {
        if ($avail.Contains($key) -and $avail[$key].Ready -and
            -not (Get-AbilityHasDamage -Ab $avail[$key].AbilityObj)) {
            if ($allyNeedHeal) { return $key }
        }
    }
    # Pass 3: damage basic
    if ($avail.Contains("basic") -and (Get-AbilityHasDamage -Ab $avail["basic"].AbilityObj)) {
        return "basic"
    }
    # Pass 4: any ready ability
    foreach ($key in @("ultimate", "special", "basic")) {
        if ($avail.Contains($key) -and $avail[$key].Ready) { return $key }
    }
    return "basic"
}

function Has-Buff {
    param([hashtable]$Char, [string]$BuffName)
    return (@($Char.Buffs | Where-Object { $_.Name -eq $BuffName }).Count -gt 0)
}

function Invoke-KnullDarknessHeal {
    # Knull heals 5% MaxHP per enemy that has Darkness (or gains Barrier if HP full).
    # Fires on each of Knull's turns. Implemented as a named special case because the
    # passive trigger system does not model computed per-target-debuff values.
    param($State, [string]$KnullName)
    $knull = $State.Chars[$KnullName]
    if (-not $knull -or $knull.Dead) { return }
    $enemyTeam = if ($knull.Team -eq 'attacker') { 'defender' } else { 'attacker' }
    $darkCount = @($State.Chars.Values | Where-Object {
        $_.Team -eq $enemyTeam -and -not $_.Dead -and (Get-DarknessStacks -Char $_) -gt 0
    }).Count
    if ($darkCount -eq 0) { return }
    $healPct = $darkCount * 5.0
    $amt = [long][Math]::Round([double]$knull.MaxHP * $healPct / 100.0)
    if ($amt -le 0) { return }
    $old = $knull.CurrentHP
    $knull.CurrentHP = [Math]::Min($knull.CurrentHP + $amt, $knull.MaxHP)
    $actual = $knull.CurrentHP - $old
    if ($actual -gt 0) {
        Add-SandboxLog -State $State -Message "  [PASSIVE:$KnullName] Darkness Heal +$($actual.ToString('N0')) HP ($darkCount enemies with Darkness × 5% = $healPct%)"
    }
}

function Clear-BFEForTeam {
    # Removes all BFEs affecting the given team side. Called when an ability clears BFEs.
    param($State, [string]$Team, [string]$ClearerName)
    $toRemove = @($State.BFEs.Keys | Where-Object { $State.BFEs[$_].AffectedTeam -eq $Team })
    if ($toRemove.Count -eq 0) { return }
    foreach ($k in $toRemove) { $State.BFEs.Remove($k) | Out-Null }
    Add-SandboxLog -State $State -Message "  [BFE CLEARED] $ClearerName cleared BFE(s) on $Team team: $($toRemove -join ', ')"
}

function Test-AssistBlocked {
    # Returns $true if any alive opponent of $TeamName has a reduce_assist_chance passive active.
    # Checks passive_triggers[] for when=always action=reduce_assist_chance.
    # Runtime condition: if the blocking character has Blind, their anti-assist is suppressed
    # (ECHO's passive: "While this character does not have Blind, reduce Assist Chance...").
    param($State, [string]$TeamName)
    $enemyTeam = if ($TeamName -eq 'attacker') { 'defender' } else { 'attacker' }
    foreach ($cName in @($State.Chars.Keys)) {
        $c = $State.Chars[$cName]
        if ($c.Dead -or $c.Team -ne $enemyTeam) { continue }
        $ae = $c.AbilityEntry
        if (-not $ae -or -not $ae.PSObject.Properties['passive_triggers']) { continue }
        $antiAssist = @($ae.passive_triggers | Where-Object {
            [string]$_.when -eq 'always' -and [string]$_.action -eq 'reduce_assist_chance' -and [int]$_.value -ge 100
        })
        if ($antiAssist.Count -eq 0) { continue }
        # Suppress if the blocker has Blind (e.g. ECHO: "While not Blind, reduce assist chance")
        $hasBlind = ($c.Debuffs | Where-Object { $_.Name -eq 'Blind' }).Count -gt 0
        if (-not $hasBlind) { return $true }
    }
    return $false
}

function Get-AssistNowAssistants {
    # Returns names of alive teammates who have an assist_now passive (trigger: on_ally_turn)
    # and should assist when TurnOwnerName takes their turn.
    # Only fires for allies — not the turn owner themselves.
    # Suppressed entirely if any alive opponent has an active reduce_assist_chance passive.
    param($State, [string]$TurnOwnerName, [object]$PassivesData)
    if (-not $PassivesData) { return @() }
    $ownerTeam = $State.Chars[$TurnOwnerName].Team

    # Check if assists are blocked by an opponent passive (e.g. ECHO "reduce assist chance 100%")
    if (Test-AssistBlocked -State $State -TeamName $ownerTeam) {
        return @()
    }

    $assistants = [System.Collections.Generic.List[string]]::new()
    foreach ($cName in @($State.Chars.Keys)) {
        $c = $State.Chars[$cName]
        if ($c.Dead -or $c.Team -ne $ownerTeam -or $cName -eq $TurnOwnerName) { continue }
        $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $cName })[0]
        if (-not $pEntry) { continue }
        $hasAssistNow = @($pEntry.passives | Where-Object {
            [string]$_.type -eq 'assist_now' -and [string]$_.trigger -eq 'on_ally_turn'
        }).Count -gt 0
        if ($hasAssistNow) { $assistants.Add($cName) | Out-Null }
    }
    return @($assistants)
}

function Invoke-AssistNow {
    # Fire a character's basic attack as an Assist Now during an ally's turn.
    # Used for Odin's "fires Basic on every ally turn" passive.
    # Does NOT grant EOT energy to the assistant (assist ≠ full turn).
    param($State, [string]$AssistantName, [string]$PrimaryTarget, [object]$PassivesData)
    $assistant = $State.Chars[$AssistantName]
    if ($assistant.Dead) { return }
    if (-not $assistant.AbilityEntry -or -not $assistant.AbilityEntry.abilities.basic) { return }
    Add-SandboxLog -State $State -Message "  [ASSIST NOW] $AssistantName fires Basic as Assist"
    # Fire basic — Invoke-SandboxAbility handles BFE setup for Odin Basic internally.
    # Basic costs 0 energy, so energy deduction is a no-op.
    Invoke-SandboxAbility -State $State -ActorName $AssistantName -AbilityKey "basic" `
        -PrimaryTarget $PrimaryTarget -PassivesData $PassivesData
}

function Invoke-ForcedAttack {
    # A mind-controlled character attacks a specific target using their basic ability.
    # dmgBonus: additive bonus e.g. 0.50 = +50% DMG. isDarkness: applies -25% per stack penalty too.
    param($State, [string]$AttackerName, [string]$TargetName, [string]$Label,
          [double]$DmgBonus = 0.50, [int]$DarknessStacks = 0)
    $atk = $State.Chars[$AttackerName]
    $tgt = $State.Chars[$TargetName]
    if (-not $atk -or $atk.Dead -or -not $tgt -or $tgt.Dead) { return }

    $entry = $atk.AbilityEntry
    if (-not $entry -or -not $entry.abilities.basic) {
        Add-SandboxLog -State $State -Message "  [$Label] $AttackerName has no basic -- forced attack skipped"
        return
    }
    $ab = $entry.abilities.basic
    if (-not $ab.damage_hits -or @($ab.damage_hits).Count -eq 0) {
        Add-SandboxLog -State $State -Message "  [$Label] $AttackerName basic has no damage -- forced attack skipped"
        return
    }
    $firstHit = @($ab.damage_hits)[0]
    $pct = [double]$firstHit.pct

    # Darkness -25% per stack applies on top of mind-control bonus
    $darkPenalty = if ($DarknessStacks -gt 0) { [Math]::Max(0.0, 1.0 - $DarknessStacks * 0.25) } else { 1.0 }
    $dmgStat = [float]$atk.Stats.EffectiveDMG * $darkPenalty * (1.0 + $DmgBonus)
    $hitDmg  = [long][Math]::Round($dmgStat * $pct * 1.50)  # Crucible ×1.5

    Add-SandboxLog -State $State -Message "  [$Label] $AttackerName >> $TargetName (forced, +$([int]($DmgBonus*100))% DMG)"
    $bAbs = [ref]0L; $wasBlocked = [ref]$false
    $result = Apply-DamageToChar -Char $tgt -DamageAmount $hitDmg -BarrierAbsorbed $bAbs -WasBlocked $wasBlocked
    $bNote   = if ($bAbs.Value -gt 0)  { " (Barrier: $($bAbs.Value.ToString('N0')))" } else { "" }
    $blkNote = if ($wasBlocked.Value) { " [BLOCKED $([int]$tgt.BlockAmount)%]" } else { "" }
    if ($result -eq "dead") {
        Add-SandboxLog -State $State -Message "    -> $TargetName`: $($hitDmg.ToString('N0'))$bNote$blkNote [DEAD]"
    } elseif ($result -eq "deathproof") {
        Add-SandboxLog -State $State -Message "    -> $TargetName`: $($hitDmg.ToString('N0'))$bNote$blkNote [DEATHPROOF]"
    } elseif ($result -eq "ccr_survival") {
        Add-SandboxLog -State $State -Message ("    -> " + $TargetName + ": $($hitDmg.ToString('N0'))$bNote$blkNote [!! CCR SURVIVED -- healed to $($tgt.CurrentHP.ToString('N0')) HP]")
    } else {
        $hpPct = if ($tgt.MaxHP -gt 0) { [int]($tgt.CurrentHP / $tgt.MaxHP * 100) } else { 0 }
        Add-SandboxLog -State $State -Message "    -> $TargetName`: $($hitDmg.ToString('N0'))$bNote$blkNote ($($tgt.CurrentHP.ToString('N0')) HP, ${hpPct}%)"
    }
}

function Invoke-XavierMindControl {
    # Professor Xavier's passive: every enemy turn, force that enemy to attack their own
    # highest-DMG alive ally (+50% DMG). Xavier fills SB by 15% after each trigger.
    # Does NOT fire until Xavier has completed his first turn (HasActed = true in passives.json,
    # but the "until first turn" restriction is about enemy buffs, not about the mind control itself).
    # Sandbox simplification: fires unconditionally while Xavier is alive (matches ability text).
    param($State, [string]$ActorName, [string]$XavierName)
    $actor  = $State.Chars[$ActorName]
    $xavier = $State.Chars[$XavierName]
    if (-not $xavier -or $xavier.Dead) { return }

    $allyTeam = $actor.Team
    # Find own team member with highest DMG (excluding self — Xavier's text says "enemy with highest Damage"
    # meaning the team B member with highest damage, which is the actor's own team)
    $highestDmgAlly = $State.Chars.Keys | Where-Object {
        $c = $State.Chars[$_]
        $c.Team -eq $allyTeam -and -not $c.Dead -and $_ -ne $ActorName
    } | Sort-Object { [long]$State.Chars[$_].Stats.EffectiveDMG } -Descending | Select-Object -First 1

    if (-not $highestDmgAlly) {
        Add-SandboxLog -State $State -Message "  [XAVIER MIND CONTROL] $ActorName -- no ally to force attack (solo)"
        return
    }

    # Clear Barrier on the target (per passive text)
    $hdChar = $State.Chars[$highestDmgAlly]
    if ($hdChar.CurrentBarrier -gt 0) {
        $hdChar.CurrentBarrier = 0
        Add-SandboxLog -State $State -Message "  [XAVIER MIND CONTROL] $XavierName cleared Barrier on $highestDmgAlly"
    }

    # Force attack
    Add-SandboxLog -State $State -Message "$ActorName [XAVIER MIND CONTROL] >> $highestDmgAlly (own highest-DMG ally)"
    Invoke-ForcedAttack -State $State -AttackerName $ActorName -TargetName $highestDmgAlly `
        -Label "XAVIER MC" -DmgBonus 0.50

    # Apply Defense Down to controlled character
    $existing = @($actor.Debuffs | Where-Object { $_.Name -eq "Defense Down" })
    if ($existing.Count -eq 0) {
        $actor.Debuffs.Add(@{ Name = "Defense Down"; Duration = 2 }) | Out-Null
    }

    # Xavier gains SB +15%
    $xavier.SpeedBar = [Math]::Min(100.0, $xavier.SpeedBar + 15.0)
    Add-SandboxLog -State $State -Message "  [XAVIER PASSIVE] $XavierName +15% SB (now $([int]$xavier.SpeedBar)%)"
}

function Invoke-DarknessControl {
    # A character with Darkness is mind-controlled: they attack their own most-injured alive ally.
    # +20% per stack boost on top of -25% per stack Darkness penalty.
    # Returns $true if mind control fired, $false if no ally (character should act normally).
    param($State, [string]$ActorName, [int]$DarknessStacks)
    $actor = $State.Chars[$ActorName]
    $aliveAllies = @($State.Chars.Keys | Where-Object {
        $c = $State.Chars[$_]
        $c.Team -eq $actor.Team -and -not $c.Dead -and $_ -ne $ActorName
    })
    if ($aliveAllies.Count -eq 0) {
        # No ally — character acts normally this turn (Darkness can't mind control a solo char)
        return $false
    }
    $victim = $aliveAllies | Sort-Object {
        [double]($State.Chars[$_].CurrentHP) / [double]([Math]::Max(1,$State.Chars[$_].MaxHP))
    } | Select-Object -First 1

    $darkBonus = [Math]::Min(2.0, $DarknessStacks * 0.20)   # +20% per stack, cap +200%
    Add-SandboxLog -State $State -Message "$ActorName [DARKNESS x$DarknessStacks MIND CONTROL] >> $victim (most-injured ally)"
    Invoke-ForcedAttack -State $State -AttackerName $ActorName -TargetName $victim `
        -Label "DARKNESS MC" -DmgBonus $darkBonus -DarknessStacks $DarknessStacks
    return $true
}

function Invoke-EmmaFrostXMenMindControl {
    # Emma Frost (X-Men) special: highest-DMG enemy attacks primary target (+50% DMG, Offense Down)
    # Emma Frost (X-Men) ultimate: all enemies adjacent to primary target attack primary target (+50% DMG)
    param($State, [string]$AbilityKey, [string]$PrimaryTarget)
    $aliveAttackers = @($State.Chars.Keys | Where-Object {
        $State.Chars[$_].Team -eq 'attacker' -and -not $State.Chars[$_].Dead
    })
    $aliveDefenders = @($State.Chars.Keys | Where-Object {
        $State.Chars[$_].Team -eq 'defender' -and -not $State.Chars[$_].Dead
    })

    if ($AbilityKey -eq 'special') {
        # Mind Control: highest-DMG alive enemy on the OTHER team from primary target
        # Emma is on one team, primary target is on the other team
        # So controlled char is on the SAME team as the primary target (an ally of primary)
        # i.e. highest-DMG ally of primary target
        if (-not $PrimaryTarget -or -not $State.Chars.Contains($PrimaryTarget)) { return }
        $primaryChar  = $State.Chars[$PrimaryTarget]
        $sameTeam     = $primaryChar.Team
        $candidates   = @($State.Chars.Keys | Where-Object {
            $State.Chars[$_].Team -eq $sameTeam -and -not $State.Chars[$_].Dead
        })
        if ($candidates.Count -eq 0) { return }
        $controller = $candidates | Sort-Object { [long]$State.Chars[$_].Stats.EffectiveDMG } -Descending | Select-Object -First 1
        if (-not $controller) { return }
        Add-SandboxLog -State $State -Message "  [EMMA FROST X-MEN MIND CONTROL] Highest-DMG $controller attacks ally $PrimaryTarget (+50% DMG)"
        Invoke-ForcedAttack -State $State -AttackerName $controller -TargetName $PrimaryTarget `
            -Label "EMMA MC" -DmgBonus 0.50
        # Apply Offense Down to controlled character
        $ctrlChar = $State.Chars[$controller]
        $existing = @($ctrlChar.Debuffs | Where-Object { $_.Name -eq "Offense Down" })
        if ($existing.Count -eq 0) {
            $ctrlChar.Debuffs.Add(@{ Name = "Offense Down"; Duration = 2 }) | Out-Null
        }
        Add-SandboxLog -State $State -Message "  -> Offense Down 2T applied to $controller"

    } elseif ($AbilityKey -eq 'ultimate') {
        # Mind Control: all enemies adjacent to primary target attack primary target (+50% DMG each)
        if (-not $PrimaryTarget -or -not $State.Chars.Contains($PrimaryTarget)) { return }
        $primaryChar  = $State.Chars[$PrimaryTarget]
        $sameTeam     = $primaryChar.Team
        $pPos         = [int]$primaryChar.Position
        $adjacent     = @($State.Chars.Keys | Where-Object {
            $c = $State.Chars[$_]
            $c.Team -eq $sameTeam -and -not $c.Dead -and $_ -ne $PrimaryTarget -and
            [Math]::Abs([int]$c.Position - $pPos) -eq 1
        })
        if ($adjacent.Count -eq 0) {
            Add-SandboxLog -State $State -Message "  [EMMA FROST X-MEN MIND CONTROL] No adjacent enemies to $PrimaryTarget"
            return
        }
        foreach ($controller in $adjacent) {
            Add-SandboxLog -State $State -Message "  [EMMA FROST X-MEN MIND CONTROL] $controller (adjacent) attacks ally $PrimaryTarget (+50% DMG)"
            Invoke-ForcedAttack -State $State -AttackerName $controller -TargetName $PrimaryTarget `
                -Label "EMMA MC" -DmgBonus 0.50
        }
    }
}

function Get-VulnerableStacks {
    param([hashtable]$Char)
    $vuln = @($Char.Debuffs | Where-Object { $_.Name -eq "Vulnerable" })
    if ($vuln.Count -gt 0 -and $vuln[0].Contains("Stacks")) { return [int]$vuln[0]["Stacks"] }
    return 0
}

function Get-DarknessStacks {
    param([hashtable]$Char)
    $d = @($Char.Debuffs | Where-Object { $_.Name -eq "Darkness" })
    if ($d.Count -gt 0 -and $d[0].Contains("Stacks")) { return [int]$d[0]["Stacks"] }
    return 0
}

function Expand-HitsPerTarget {
    # Expands ability DamageHits into (Target, Pct, IsPiercing) tuples, respecting hit target types.
    # rebound_chain: distributes chain_count hits among alive enemies (each gets chain_count/aliveCount hits)
    # highest_speed: targets the fastest alive enemy
    # Returns list of hashtables: { Target, Pct, IsPiercing }
    param($ResolvedAbility, [string]$PrimaryTarget, [string]$ActorName, [string]$ActorTeam, $State)

    $enemyTeam    = if ($ActorTeam -eq "attacker") { "defender" } else { "attacker" }
    $aliveEnemies = @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $enemyTeam -and -not $State.Chars[$_].Dead })
    $aliveCount   = [Math]::Max(1, $aliveEnemies.Count)

    $pairs = [System.Collections.Generic.List[hashtable]]::new()

    foreach ($hit in @($ResolvedAbility.DamageHits)) {
        $tgt        = [string]$hit.target
        $pct        = [double]$hit.pct
        $isPiercing = [bool]$hit.is_piercing
        $chainCount = if ($hit.PSObject.Properties['chain_count']) { [int]$hit.chain_count } else { 1 }

        $targets = switch ($tgt) {
            "primary" {
                if ($PrimaryTarget -and $State.Chars.Contains($PrimaryTarget) -and -not $State.Chars[$PrimaryTarget].Dead) {
                    @($PrimaryTarget)
                } else { @() }
            }
            "all_enemies"          { $aliveEnemies }
            "primary_and_adjacent" { @(Get-TargetNames -Scope 'primary_and_adjacent' -PrimaryTarget $PrimaryTarget -ActorTeam $ActorTeam -State $State) }
            "chain_adjacent"       { @(Get-TargetNames -Scope 'primary_and_adjacent' -PrimaryTarget $PrimaryTarget -ActorTeam $ActorTeam -State $State) }
            "rebound_chain" {
                # Distribute chain_count hits evenly: each enemy's effective pct = pct × (chain_count / aliveCount)
                $hitsEach = [Math]::Max(1.0, $chainCount / $aliveCount)
                $pct = $pct * $hitsEach   # scale pct for this loop iteration
                $aliveEnemies
            }
            "highest_speed" {
                $fastest = $aliveEnemies | Sort-Object { [int]$State.Chars[$_].Stats.Speed } -Descending | Select-Object -First 1
                if ($fastest) { @($fastest) } else { @() }
            }
            default {
                # Unknown target — fallback to primary
                if ($PrimaryTarget -and $State.Chars.Contains($PrimaryTarget) -and -not $State.Chars[$PrimaryTarget].Dead) {
                    @($PrimaryTarget)
                } else { @() }
            }
        }

        foreach ($t in $targets) {
            $pairs.Add(@{ Target = $t; Pct = $pct; IsPiercing = $isPiercing }) | Out-Null
        }
    }

    # hp_pct_hits
    foreach ($hit in @($ResolvedAbility.HpPctHits)) {
        $tgt = [string]$hit.target
        $targets = switch ($tgt) {
            "all_enemies"  { $aliveEnemies }
            "primary_and_adjacent" { @(Get-TargetNames -Scope 'primary_and_adjacent' -PrimaryTarget $PrimaryTarget -ActorTeam $ActorTeam -State $State) }
            default {
                if ($PrimaryTarget -and $State.Chars.Contains($PrimaryTarget) -and -not $State.Chars[$PrimaryTarget].Dead) {
                    @($PrimaryTarget)
                } else { @() }
            }
        }
        foreach ($t in $targets) {
            $pairs.Add(@{ Target = $t; Pct = 0.0; IsPiercing = $false; HpPctHit = $hit }) | Out-Null
        }
    }

    return @($pairs)
}

function Compute-SandboxDamage {
    # Damage formula respecting current live buff/debuff state. Rolls crit.
    # Returns hashtable: @{ Damage = long; WasCrit = bool }
    param(
        [object]$ResolvedAbility,
        [object]$AtkStats,
        [hashtable]$AtkChar,
        [object]$DefStats,
        [hashtable]$DefChar
    )
    $total = 0.0
    $ignoreDefUp = $ResolvedAbility.Flags -contains "ignores_defense_up"
    $defUp  = (-not $ignoreDefUp) -and (Has-Buff -Char $DefChar -BuffName "Defense Up")
    $offUp  = Has-Buff -Char $AtkChar -BuffName "Offense Up"
    $vulnSt = Get-VulnerableStacks -Char $DefChar

    # Crit roll — once per call
    $cc       = [double]$AtkStats.EffectiveCC
    $wasCrit  = (Get-Random -Minimum 0 -Maximum 100) -lt $cc
    $critMult = if ($wasCrit) { [float]$AtkStats.CritMultiplier } else { 1.0 }

    foreach ($hit in $ResolvedAbility.DamageHits) {
        $isPiercing = [bool]$hit.is_piercing
        $armorStat  = if ($isPiercing) { 0.0 } else { [float]$DefStats.Armor }
        $total += Get-DamageEstimate `
            -AttackerDmgStat      ([float]$AtkStats.EffectiveDMG) `
            -AbilityMultiplier    ([float]$hit.pct) `
            -CritMultiplier       $critMult `
            -VulnerableStacks     $vulnSt `
            -ArmorStat            $armorStat `
            -IsPiercing:$isPiercing `
            -DefenseUp:$defUp `
            -OffenseUp:$offUp `
            -CrucibleVillainBonus 0.50 `
            -IsoModifier          1.0
    }
    foreach ($hit in $ResolvedAbility.HpPctHits) {
        $hpBase = if ([string]$hit.hp_source -eq "attacker") { [float]$AtkStats.EffectiveHP } else { [float]$DefStats.EffectiveHP }
        $total += $hpBase * [float]$hit.pct
    }
    return @{ Damage = [long][Math]::Round($total); WasCrit = $wasCrit }
}

function Apply-DamageToChar {
    # Applies damage respecting block chance, barrier, and HP. Returns "dead", "deathproof", or "alive".
    # $BarrierAbsorbed is a [ref] long that receives the amount the barrier absorbed.
    # $WasBlocked is a [ref] bool set to $true if the hit was partially blocked.
    param([hashtable]$Char, [long]$DamageAmount, [ref]$BarrierAbsorbed, [ref]$WasBlocked)
    $BarrierAbsorbed.Value = 0L
    if ($WasBlocked) { $WasBlocked.Value = $false }
    $remaining = $DamageAmount

    # Block roll: if BlockChance > 0, roll to see if the hit is reduced by BlockAmount%
    $bc = [double]$Char.BlockChance
    if ($bc -gt 0) {
        $roll = Get-Random -Minimum 0 -Maximum 100
        if ($roll -lt $bc) {
            $ba = [double]$Char.BlockAmount
            $remaining = [long]([double]$remaining * (1.0 - $ba / 100.0))
            if ($WasBlocked) { $WasBlocked.Value = $true }
        }
    }

    if ($Char.CurrentBarrier -gt 0) {
        $absorbed = [Math]::Min([long]$Char.CurrentBarrier, $remaining)
        $Char.CurrentBarrier -= $absorbed
        $remaining -= $absorbed
        $BarrierAbsorbed.Value = $absorbed
    }
    $Char.CurrentHP -= $remaining
    if ($Char.CurrentHP -le 0) {
        # Cosmic Control Rod survival: HP=1, clear all negatives, heal 100% MaxHP, clear CCR
        if ($Char.CosmicControlRod) {
            $Char.CurrentHP = 1
            $Char.Debuffs.Clear()
            $Char.CurrentHP = $Char.MaxHP
            $Char.CosmicControlRod = $false
            return "ccr_survival"
        }
        # HasDeathproof: permanent passive Deathproof (e.g. Cannonball innate)
        # Also check Buffs for Deathproof applied via threshold/ability effects
        $dpBuff = @($Char.Buffs | Where-Object { $_.Name -eq "Deathproof" })
        if ($Char.HasDeathproof -or $dpBuff.Count -gt 0) {
            $Char.CurrentHP = 1
            if ($Char.HasDeathproof) {
                $Char.HasDeathproof = $false
            } else {
                # Consume one stack from Buffs
                $dpEntry = $dpBuff[0]
                $dpStacks = if ($dpEntry.Contains('Stacks')) { [int]$dpEntry['Stacks'] } else { 1 }
                if ($dpStacks -le 1) {
                    $Char.Buffs.Remove($dpEntry) | Out-Null
                } else {
                    $dpEntry['Stacks'] = $dpStacks - 1
                }
            }
            return "deathproof"
        }
        $Char.CurrentHP = 0
        $Char.Dead = $true
        return "dead"
    }
    return "alive"
}

function Get-EnemyNameByPosition {
    param([string]$ActorTeam, [int]$Position, $State)
    $enemyTeam = if ($ActorTeam -eq "attacker") { "defender" } else { "attacker" }
    $found = @($State.Chars.Keys | Where-Object {
        $State.Chars[$_].Team -eq $enemyTeam -and
        $State.Chars[$_].Position -eq $Position -and
        -not $State.Chars[$_].Dead
    })
    if ($found.Count -gt 0) { return $found[0] } else { return $null }
}

function Get-TargetNames {
    # Resolves a target scope + primary target to the full list of target names
    param([string]$Scope, [string]$PrimaryTarget, [string]$ActorTeam, $State)
    $enemyTeam = if ($ActorTeam -eq "attacker") { "defender" } else { "attacker" }
    $aliveEnemies = @($State.Chars.Keys | Where-Object {
        $State.Chars[$_].Team -eq $enemyTeam -and -not $State.Chars[$_].Dead
    })

    $hasPrimary = $PrimaryTarget -and $State.Chars.Contains($PrimaryTarget) -and -not $State.Chars[$PrimaryTarget].Dead

    switch ($Scope) {
        "all_enemies" { return $aliveEnemies }
        "primary_and_adjacent" {
            if (-not $hasPrimary) { return @($aliveEnemies | Select-Object -First 1) }
            $pPos = $State.Chars[$PrimaryTarget].Position
            return @($aliveEnemies | Where-Object {
                $p = $State.Chars[$_].Position
                $p -eq $pPos -or $p -eq ($pPos - 1) -or $p -eq ($pPos + 1)
            })
        }
        "chain_adjacent" {
            if (-not $hasPrimary) { return @($aliveEnemies | Select-Object -First 1) }
            $pPos = $State.Chars[$PrimaryTarget].Position
            return @($aliveEnemies | Where-Object {
                $p = $State.Chars[$_].Position
                $p -eq $pPos -or $p -eq ($pPos - 1) -or $p -eq ($pPos + 1)
            })
        }
        "random" {
            if ($aliveEnemies.Count -gt 0) { return @($aliveEnemies | Get-Random) } else { return @() }
        }
        default {
            # "primary" or unknown
            if ($hasPrimary) { return @($PrimaryTarget) }
            if ($aliveEnemies.Count -gt 0) { return @($aliveEnemies | Select-Object -First 1) }
            return @()
        }
    }
}

function Get-DefaultTarget {
    # AI picks the alive enemy with the lowest current HP
    param([string]$ActorTeam, $State)
    $enemyTeam = if ($ActorTeam -eq "attacker") { "defender" } else { "attacker" }
    $alive = @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $enemyTeam -and -not $State.Chars[$_].Dead })
    if ($alive.Count -eq 0) { return $null }
    return @($alive | Sort-Object { $State.Chars[$_].CurrentHP })[0]
}

function Add-SandboxLog {
    param($State, [string]$Message)
    $State.RecentLog.Add($Message) | Out-Null
    $State.FullLog.Add($Message) | Out-Null
    if ($State.Mode -eq "auto") {
        Write-Host $Message
    }
}

function Trigger-OnKillPassives {
    param($State, [string]$KillerName, [object]$PassivesData)
    if (-not $PassivesData) { return }
    $killer = $State.Chars[$KillerName]
    if ($killer.Dead) { return }
    $entries = @(Get-CharacterPassiveEntries -CharName $KillerName -PassivesData $PassivesData -Types @("on_kill_passive"))
    foreach ($p in $entries) {
        $note = if ($p.value) { [string]$p.value } else { "" }
        if ($note -imatch "heal|regenerat") {
            $healPct = if ($note -imatch "(\d+)%") { [double]$Matches[1] / 100.0 } else { 0.10 }
            $healAmt = [Math]::Round([double]$killer.MaxHP * $healPct)
            $killer.CurrentHP = [Math]::Min($killer.CurrentHP + $healAmt, $killer.MaxHP)
            Add-SandboxLog -State $State -Message "  [On Kill] $KillerName heals $($healAmt.ToString('N0')) HP"
        }
        if ($note -imatch "\benergy\b") {
            $killer.Energy++
            Add-SandboxLog -State $State -Message "  [On Kill] $KillerName gains +1 energy (now $($killer.Energy)E)"
        }
    }
}

function Test-ReviveBlocked {
    # Returns $true if the dead character's revive is blocked by an ability flag or a global passive.
    param($State, [string]$CharName, [bool]$AbilityNoRevive)
    if ($AbilityNoRevive) { return $true }
    if (-not $State.Contains('GlobalNoRevive')) { return $false }
    $deadTeam = $State.Chars[$CharName].Team
    foreach ($nr in @($State.GlobalNoRevive)) {
        if (-not $State.Chars.Contains($nr.CharName)) { continue }
        if ($State.Chars[$nr.CharName].Dead) { continue }
        $scope = $nr.Scope
        if ($scope -eq 'all_characters') { return $true }
        if ($scope -eq 'all_enemies' -and $deadTeam -ne $nr.Team) { return $true }
    }
    return $false
}

function Resolve-PostAbilityRevives {
    # After all kills from an ability (and its on-kill repeat waves) are resolved,
    # check each killed character for revive eligibility and apply revive if not blocked.
    param($State, [System.Collections.Generic.List[string]]$AllKills, [bool]$AbilityNoRevive, $PassivesData)
    if ($AllKills.Count -eq 0) { return }

    foreach ($deadName in @($AllKills)) {
        $char = $State.Chars[$deadName]
        if (-not $char.Dead) { continue }   # already revived by a prior iteration

        # Characters with a permanent self no-revive flag (Dormammu, Mephisto)
        if ($char.CannotBeRevived) {
            Add-SandboxLog -State $State -Message "  [NO REVIVE] $deadName cannot be revived (permanent)"
            continue
        }

        # Check ability-level flag or global passive blocker
        if (Test-ReviveBlocked -State $State -CharName $deadName -AbilityNoRevive $AbilityNoRevive) {
            if ($AbilityNoRevive) {
                Add-SandboxLog -State $State -Message "  [NO REVIVE] $deadName - no_revive_on_kill ability"
            } else {
                $blocker = @($State.GlobalNoRevive | Where-Object {
                    $State.Chars.Contains($_.CharName) -and -not $State.Chars[$_.CharName].Dead -and
                    ($_.Scope -eq 'all_characters' -or ($_.Scope -eq 'all_enemies' -and $char.Team -ne $_.Team))
                })[0]
                $bName = if ($blocker) { $blocker.CharName } else { "global no-revive" }
                Add-SandboxLog -State $State -Message "  [NO REVIVE] $deadName - $bName alive (global no-revive)"
            }
            continue
        }

        # ReviveOnce buff (granted at spawn or mid-fight)
        if ($null -ne $char.ReviveOnce) {
            $hpPct = [int]$char.ReviveOnce
            $char.Dead = $false
            $char.ReviveOnce = $null
            $char.CurrentBarrier = 0L
            $char.CurrentHP = [long][Math]::Round([double]$char.MaxHP * ($hpPct / 100.0))
            Add-SandboxLog -State $State -Message "  [REVIVE] $deadName - Revive Once at ${hpPct}% ($($char.CurrentHP.ToString('N0')) HP)"
            continue
        }

        # on_death revive passives (Groot ally-count formula, generic)
        if (-not $PassivesData) { continue }
        $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $deadName })[0]
        if (-not $pEntry) { continue }
        $revPassives = @($pEntry.passives | Where-Object { $_.type -eq 'revive' -and [string]$_.trigger -eq 'on_death' })
        foreach ($rp in $revPassives) {
            $val  = [string]$rp.value
            $cond = if ($rp.PSObject.Properties['condition'] -and $rp.condition) { [string]$rp.condition } else { '' }
            if ($val -imatch 'summon') { continue }   # summon-on-death is separate (Dark Phoenix etc.)

            # Groot / Starjammer ally-count formula: 20% base + 20%/ally; HP = 25% + 20%/ally
            if ($cond -imatch 'starjammer_allies') {
                $allyCount    = @($State.Chars.Keys | Where-Object {
                    $State.Chars[$_].Team -eq $char.Team -and $_ -ne $deadName -and -not $State.Chars[$_].Dead
                }).Count
                $revChancePct = [Math]::Min(100, 20 + ($allyCount * 20))
                $revHpPct     = [Math]::Min(100, 25 + ($allyCount * 20))
                if ($revChancePct -ge 100) {
                    $char.Dead = $false; $char.CurrentBarrier = 0L
                    $char.CurrentHP = [long][Math]::Round([double]$char.MaxHP * ($revHpPct / 100.0))
                    Add-SandboxLog -State $State -Message "  [REVIVE] $deadName - I am Groot ($allyCount allies, guaranteed -> ${revHpPct}% = $($char.CurrentHP.ToString('N0')) HP)"
                } else {
                    $roll = Get-Random -Minimum 1 -Maximum 101
                    if ($roll -le $revChancePct) {
                        $char.Dead = $false; $char.CurrentBarrier = 0L
                        $char.CurrentHP = [long][Math]::Round([double]$char.MaxHP * ($revHpPct / 100.0))
                        Add-SandboxLog -State $State -Message "  [REVIVE] $deadName - I am Groot ($allyCount allies, ${revChancePct}% rolled ${roll} -> ${revHpPct}% = $($char.CurrentHP.ToString('N0')) HP)"
                    } else {
                        Add-SandboxLog -State $State -Message "  [REVIVE FAILED] $deadName - I am Groot ($allyCount allies, ${revChancePct}% chance, rolled ${roll})"
                    }
                }
                break
            }

            # Generic on_death revive: extract HP% from value text
            $hpPct = if ($val -imatch '(\d+)%') { [int]$Matches[1] } else { 30 }
            $char.Dead = $false; $char.CurrentBarrier = 0L
            $char.CurrentHP = [long][Math]::Round([double]$char.MaxHP * ($hpPct / 100.0))
            $rpName = if ($rp.PSObject.Properties['passive_name'] -and $rp.passive_name) { [string]$rp.passive_name } else { "on_death revive" }
            Add-SandboxLog -State $State -Message "  [REVIVE] $deadName - $rpName at ${hpPct}% HP ($($char.CurrentHP.ToString('N0')))"
            break
        }
    }
}

function Resolve-ThresholdPassives {
    # Called after each HP update. Fires passives that trigger when a character crosses below a threshold HP%.
    # OldHPPct and NewHPPct are 0-100 doubles. NewHPPct = 0.0 for dead characters (still checks thresholds).
    param($State, [string]$HurtCharName, [double]$OldHPPct, [double]$NewHPPct, [bool]$IgnoresThreshold, $PassivesData)
    if ($IgnoresThreshold) { return }
    if (-not $PassivesData) { return }
    $hurtChar = $State.Chars[$HurtCharName]

    # Collect which thresholds were crossed downward (e.g. was 55%, now 45% → crossed 50%)
    $thresholds = @(75, 50, 40, 30)
    $crossed = @($thresholds | Where-Object { $OldHPPct -ge $_ -and $NewHPPct -lt $_ })
    if ($crossed.Count -eq 0) { return }

    # Check all alive teammates (and self) for threshold passives that could apply here
    $team = $hurtChar.Team
    foreach ($sourceName in @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $team -and -not $State.Chars[$_].Dead })) {
        $pEntry = @($PassivesData.characters | Where-Object { $_.character -ieq $sourceName })[0]
        if (-not $pEntry) { continue }

        foreach ($p in @($pEntry.passives | Where-Object { [string]$_.trigger -imatch 'threshold|first_time_below' })) {
            $pTrig  = [string]$p.trigger
            $pScope = if ($p.PSObject.Properties['scope'] -and $p.scope) { [string]$p.scope } else { 'self' }
            $pVal   = [string]$p.value

            # Extract the HP% from trigger name (threshold_50pct, first_time_below_50pct_hp, etc.)
            $trigPct = if ($pTrig -imatch '(\d+)') { [int]$Matches[1] } else { 50 }
            if ($crossed -notcontains $trigPct) { continue }

            # Does this passive apply when HurtChar crossed the threshold?
            # Scope governs both who can TRIGGER it and who RECEIVES the effect.
            $triggers = $false
            if ($pScope -eq 'self') {
                $triggers = ($HurtCharName -eq $sourceName)
            } elseif ($pScope -imatch 'self_and_(\S+)_allies') {
                $traitPart = $Matches[1].ToUpper() -replace '_',' '
                $triggers = ($HurtCharName -eq $sourceName) -or ($hurtChar.Traits -icontains $traitPart)
            } else {
                $triggers = $true  # generic or all_allies scope
            }
            if (-not $triggers) { continue }

            # first_time passives: only fire once per threshold per hurt character
            $isFirstTime = $pTrig -imatch 'first_time'
            if ($isFirstTime) {
                $threshKey = "${trigPct}pct"
                if ($hurtChar.ThresholdFired.Contains($threshKey) -and $hurtChar.ThresholdFired[$threshKey]) { continue }
                $hurtChar.ThresholdFired[$threshKey] = $true
            }

            $pName = if ($p.PSObject.Properties['passive_name'] -and $p.passive_name) { [string]$p.passive_name } else { "threshold passive" }
            Apply-ThresholdEffect -State $State -SourceName $sourceName -HurtCharName $HurtCharName `
                -Scope $pScope -Value $pVal -PassiveName $pName -ThresholdPct $trigPct
        }
    }
}

function Apply-ThresholdEffect {
    # Applies the buff/barrier/heal/summon effects described in a threshold passive's value text.
    param($State, [string]$SourceName, [string]$HurtCharName, [string]$Scope, [string]$Value, [string]$PassiveName, [int]$ThresholdPct)
    $sourceChar = $State.Chars[$SourceName]

    # Resolve effect recipients from scope
    $recipients = @()
    if ($Scope -eq 'self') {
        $recipients = @($HurtCharName)
    } elseif ($Scope -imatch 'self_and_(\S+)_allies') {
        $traitPart = $Matches[1].ToUpper() -replace '_',' '
        $recipients = @($State.Chars.Keys | Where-Object {
            $c = $State.Chars[$_]
            -not $c.Dead -and $c.Team -eq $sourceChar.Team -and
            ($_ -eq $SourceName -or $c.Traits -icontains $traitPart)
        })
    } elseif ($Scope -imatch 'all_allies') {
        $recipients = @($State.Chars.Keys | Where-Object { -not $State.Chars[$_].Dead -and $State.Chars[$_].Team -eq $sourceChar.Team })
    } else {
        $recipients = @($HurtCharName)
    }

    Add-SandboxLog -State $State -Message ("  [THRESHOLD $($ThresholdPct)%] " + $SourceName + ": " + $PassiveName)

    # Summon (Lilandra/Gladiator) — log alert, cannot fully simulate 6th character
    if ($Value -imatch 'summon\s+(\w+)') {
        $summonName = $Matches[1]
        Add-SandboxLog -State $State -Message "  [!! SUMMON] $SourceName summons $summonName as a 6th defender — not simulated; treat as surprise threat"
        return
    }

    foreach ($rName in $recipients) {
        $rChar = $State.Chars[$rName]
        if ($rChar.Dead) { continue }

        $effects = [System.Collections.Generic.List[string]]::new()

        # Barrier N% MaxHP
        if ($Value -imatch 'Barrier\s+(\d+)%') {
            $barrierPct = [double]$Matches[1] / 100.0
            $barrierAmt = [long][Math]::Round([double]$rChar.MaxHP * $barrierPct)
            $rChar.CurrentBarrier += $barrierAmt
            $effects.Add("+Barrier $([int]($barrierPct*100))% ($($barrierAmt.ToString('N0')))") | Out-Null
        }

        # Heal N% MaxHP
        if ($Value -imatch '(?:heal|heals)\s+(\d+)%') {
            $healPct = [double]$Matches[1] / 100.0
            $healAmt = [long][Math]::Round([double]$rChar.MaxHP * $healPct)
            $old = $rChar.CurrentHP
            $rChar.CurrentHP = [Math]::Min($rChar.CurrentHP + $healAmt, $rChar.MaxHP)
            $effects.Add("+$([int]($healPct*100))% heal ($($($rChar.CurrentHP - $old).ToString('N0')))") | Out-Null
        }

        # Clear negatives (cleanse debuffs)
        if ($Value -imatch 'clear\s+all\s+negatives|clear\s+(\d+)\s+negatives') {
            $clearCount = if ($Matches[1]) { [int]$Matches[1] } else { 99 }
            $removed = 0
            while ($rChar.Debuffs.Count -gt 0 -and $removed -lt $clearCount) {
                $rChar.Debuffs.RemoveAt($rChar.Debuffs.Count - 1) | Out-Null
                $removed++
            }
            if ($removed -gt 0) { $effects.Add("cleanse x$removed") | Out-Null }
        }

        # Named buffs (parse stacks where N Buff is written, e.g. "2 Deflect")
        $buffPairs = @(
            @{ Pattern = '(\d+)\s+Deflect|\bDeflect\b';    Name = 'Deflect'       },
            @{ Pattern = '\bSafeguard\b';                   Name = 'Safeguard'     },
            @{ Pattern = '\bDefense Up\b';                  Name = 'Defense Up'    },
            @{ Pattern = '\bStealth\b';                     Name = 'Stealth'       },
            @{ Pattern = '\bImmunity\b';                    Name = 'Immunity'      },
            @{ Pattern = '\bOffense Up\b';                  Name = 'Offense Up'    },
            @{ Pattern = '\bSpeed Up\b';                    Name = 'Speed Up'      },
            @{ Pattern = '\bTaunt\b';                       Name = 'Taunt'         },
            @{ Pattern = '(\d+)\s+Evade|\bEvade\b';        Name = 'Evade'         },
            @{ Pattern = '\bRegeneration\b';                Name = 'Regeneration'  },
            @{ Pattern = '(\d+)\s+Counterattack|\bCounterattack\b'; Name = 'Counterattack' },
            @{ Pattern = '\bDeathproof\b';                  Name = 'Deathproof'    }
        )
        foreach ($bp in $buffPairs) {
            if ($Value -imatch $bp.Pattern) {
                $stacks = if ($Matches[1] -and [int]::TryParse($Matches[1], [ref]$null)) { [int]$Matches[1] } else { 1 }
                $existing = @($rChar.Buffs | Where-Object { $_.Name -eq $bp.Name })
                if ($existing.Count -gt 0) {
                    if ($stacks -gt 1) { $existing[0]["Stacks"] = [Math]::Min(($existing[0]["Stacks"] -as [int]) + $stacks, 5) }
                } else {
                    $entry = @{ Name = $bp.Name; Duration = 2 }
                    if ($stacks -gt 1) { $entry["Stacks"] = $stacks }
                    $rChar.Buffs.Add($entry) | Out-Null
                }
                $effects.Add("+$stacks $($bp.Name)") | Out-Null
            }
        }

        if ($effects.Count -gt 0) {
            Add-SandboxLog -State $State -Message "    -> $rName`: $($effects -join ', ')"
        }
    }
}

function Test-PassiveCliffsAfterKill {
    # Called after kills (and revive resolution) to detect passive cliff crossings.
    # Logs a prominent event when a team's alive count drops to or below the cliff threshold.
    param($State)
    if (-not $State.Contains('PassiveCliffs') -or $State.PassiveCliffs.Count -eq 0) { return }

    foreach ($cliff in @($State.PassiveCliffs)) {
        if ($cliff.Crossed) { continue }

        # Count alive members on the cliff's team (trait-filtered if specified)
        $aliveCount = if ($cliff.TraitFilter) {
            @($State.Chars.Keys | Where-Object {
                -not $State.Chars[$_].Dead -and
                $State.Chars[$_].Team -eq $cliff.Team -and
                $State.Chars[$_].Traits -icontains $cliff.TraitFilter
            }).Count
        } else {
            @($State.Chars.Keys | Where-Object {
                -not $State.Chars[$_].Dead -and $State.Chars[$_].Team -eq $cliff.Team
            }).Count
        }

        if ($aliveCount -le $cliff.CliffAt) {
            $cliff.Crossed = $true
            $traitLabel = if ($cliff.TraitFilter) { " ($($cliff.TraitFilter) team)" } else { "" }
            Add-SandboxLog -State $State -Message ""
            Add-SandboxLog -State $State -Message ("  !! PASSIVE CLIFF CROSSED !! " + $cliff.SourceChar + " system collapsed ($aliveCount alive$traitLabel)")
            Add-SandboxLog -State $State -Message ("     " + $cliff.Description)
            Add-SandboxLog -State $State -Message ""
        }
    }
}

function Invoke-CounterAttack {
    param($State, [string]$DefenderName, [string]$AttackerName, [bool]$CannotCounter, [object]$PassivesData)
    if ($CannotCounter -or -not $PassivesData) { return }
    $defender = $State.Chars[$DefenderName]
    $attacker = $State.Chars[$AttackerName]
    if ($defender.Dead -or $attacker.Dead) { return }

    $caEntries = @(Get-CharacterPassiveEntries -CharName $DefenderName -PassivesData $PassivesData -Types @("counterattack"))
    if ($caEntries.Count -eq 0) { return }

    $entry = $defender.AbilityEntry
    if (-not $entry -or -not $entry.abilities.basic) { return }
    $basicAb = $entry.abilities.basic
    if (-not ($basicAb.damage_hits -and @($basicAb.damage_hits).Count -gt 0)) { return }

    $resolved = Resolve-AbilityBestCase -Ability $basicAb
    $dmgResult = Compute-SandboxDamage `
        -ResolvedAbility $resolved `
        -AtkStats        $defender.Stats `
        -AtkChar         $defender `
        -DefStats        $attacker.Stats `
        -DefChar         $attacker
    $dmg      = $dmgResult.Damage
    $critNote = if ($dmgResult.WasCrit) { " [CRIT]" } else { "" }

    $bAbs = [ref]0L; $wasBlocked = [ref]$false
    $result = Apply-DamageToChar -Char $attacker -DamageAmount $dmg -BarrierAbsorbed $bAbs -WasBlocked $wasBlocked
    $bNote = if ($bAbs.Value -gt 0) { " (Barrier: $($bAbs.Value.ToString('N0')))" } else { "" }
    $blkNote = if ($wasBlocked.Value) { " [BLOCKED $([int]$attacker.BlockAmount)%]" } else { "" }
    $suffix = if ($result -eq "dead") { " [DEAD]" } elseif ($result -eq "deathproof") { " [DEATHPROOF]" } elseif ($result -eq "ccr_survival") { " [!! CCR SURVIVED]" } else { " ($($attacker.CurrentHP.ToString('N0')) HP left)" }
    Add-SandboxLog -State $State -Message "  [COUNTER] $DefenderName >> ${AttackerName}: $($dmg.ToString('N0'))$critNote$bNote$blkNote$suffix"
}

# ==========================================
# EFFECT APPLICATION
# ==========================================

function Test-BuffBlocked {
    # Returns a reason string if the buff $BuffName cannot be applied to $TargetChar
    # due to an opposing team's lockdown passive (team_immunity). Empty string = not blocked.
    param([hashtable]$State, [hashtable]$TargetChar, [string]$BuffName)
    if (-not $State.Lockdowns -or $State.Lockdowns.Count -eq 0) { return "" }
    $targetTeam = $TargetChar.Team
    # Lockdowns are stored by the team that OWNS the passive, affecting the ENEMY team
    foreach ($ld in @($State.Lockdowns)) {
        if ($ld.Team -eq $targetTeam) { continue }  # same team lockdowns don't affect own team
        if ($ld.LockedBuffs -notcontains $BuffName) { continue }
        # Check the lockdown source char is still alive
        $srcChar = $State.Chars[$ld.CharName]
        if (-not $srcChar -or $srcChar.Dead) { continue }
        # until_first_turn blocks expire after the source character acts
        if ($ld.UntilFirstTurn -and $srcChar.HasActed) { continue }
        # Evaluate condition
        $condMet = $false
        switch ($ld.Condition) {
            "always" { $condMet = $true }
            "3_accursed" {
                $alive = @($State.Chars.Values | Where-Object {
                    $_.Team -eq $ld.Team -and -not $_.Dead -and
                    $_.Traits -icontains 'ACCURSED'
                })
                $condMet = $alive.Count -ge 3
            }
            "3_NM" {
                $alive = @($State.Chars.Values | Where-Object {
                    $_.Team -eq $ld.Team -and -not $_.Dead -and
                    ($_.Traits -icontains 'NEW MUTANT')
                })
                $condMet = $alive.Count -ge 3
            }
            default {
                # Generic "3_TRAIT" condition
                if ($ld.Condition -match '^3_(.+)$') {
                    $t = $Matches[1].Replace('_',' ').ToUpper()
                    $alive = @($State.Chars.Values | Where-Object {
                        $_.Team -eq $ld.Team -and -not $_.Dead -and $_.Traits -icontains $t
                    })
                    $condMet = $alive.Count -ge 3
                }
            }
        }
        if ($condMet) { return "lockdown ($($ld.CharName))" }
    }
    return ""
}

function Test-SpeedBarFillBlocked {
    # Returns blocker name string if non-standard Speed Bar fill for $TargetChar is blocked.
    # Empty string = not blocked.
    param([hashtable]$State, [hashtable]$TargetChar)
    if (-not $State.SBFillBlocks -or $State.SBFillBlocks.Count -eq 0) { return "" }
    $targetTeam = $TargetChar.Team
    foreach ($sb in @($State.SBFillBlocks)) {
        if ($sb.Team -eq $targetTeam) { continue }   # own team doesn't block own team
        $srcChar = $State.Chars[$sb.CharName]
        if (-not $srcChar -or $srcChar.Dead) { continue }
        if ($sb.UntilFirstTurn -and $srcChar.HasActed) { continue }
        $condMet = $false
        switch ($sb.Condition) {
            "always" { $condMet = $true }
            "3_daringwarrior" {
                $alive = @($State.Chars.Values | Where-Object {
                    $_.Team -eq $sb.Team -and -not $_.Dead -and $_.Traits -icontains 'DARING WARRIOR'
                })
                $condMet = $alive.Count -ge 3
            }
            default {
                if ($sb.Condition -match '^3_(.+)$') {
                    $t = $Matches[1].Replace('_',' ').ToUpper()
                    $alive = @($State.Chars.Values | Where-Object {
                        $_.Team -eq $sb.Team -and -not $_.Dead -and $_.Traits -icontains $t
                    })
                    $condMet = $alive.Count -ge 3
                }
            }
        }
        if ($condMet) { return $sb.CharName }
    }
    return ""
}

function Test-HasImmunity {
    param([hashtable]$Char)
    return (@($Char.Buffs | Where-Object { $_.Name -eq "Immunity" }).Count -gt 0)
}

function Test-IsStunned {
    param([hashtable]$Char)
    return (@($Char.Debuffs | Where-Object { $_.Name -eq "Stun" }).Count -gt 0)
}

function Test-IsAbilityBlocked {
    param([hashtable]$Char)
    return (@($Char.Debuffs | Where-Object { $_.Name -eq "Ability Block" }).Count -gt 0)
}

function Get-EffectProp {
    # Reads a property from either a PSCustomObject (JSON-deserialized) or a hashtable.
    # Returns $null if the property doesn't exist.
    param($Obj, [string]$Prop)
    if ($Obj -is [hashtable] -or $Obj -is [System.Collections.Specialized.OrderedDictionary]) {
        if ($Obj.Contains($Prop)) { return $Obj[$Prop] } else { return $null }
    } else {
        $p = $Obj.PSObject.Properties[$Prop]
        if ($p) { return $p.Value } else { return $null }
    }
}

function Apply-SingleEffect {
    # Applies one buff or debuff to a character. Respects Immunity for debuffs.
    # Effect can be a hashtable or PSCustomObject (from JSON deserialization).
    # Returns $true if applied, $null if blocked (caller checks $null -ne result).
    # Caller receives block reason string when blocked.
    param([hashtable]$Char, $Effect, [ref]$BlockReason, [hashtable]$State = $null)
    $name     = [string](Get-EffectProp $Effect 'name')
    $type     = [string](Get-EffectProp $Effect 'type')
    $durVal   = Get-EffectProp $Effect 'duration'
    $stkVal   = Get-EffectProp $Effect 'stacks'
    $duration = if ($null -ne $durVal) { [int]$durVal } else { 1 }
    $stacks   = if ($null -ne $stkVal) { [int]$stkVal } else { 0 }

    if ($type -eq "debuff") {
        # Permanent passive immunity (e.g. Odin cannot gain Trauma)
        if ($Char.Contains('PermanentImmunity') -and $Char['PermanentImmunity'] -icontains $name) {
            if ($BlockReason) { $BlockReason.Value = "passive immunity" }
            return $false
        }
        # Cosmic Control Rod: while CCR active, immune to Exhausted/Exposed/Darkness/Stun/Bleed/Deathproof
        $ccrImmune = @('Exhausted','Exposed','Darkness','Stun','Bleed','Deathproof')
        if ($Char.CosmicControlRod -and $ccrImmune -icontains $name) {
            if ($BlockReason) { $BlockReason.Value = "Cosmic Control Rod immunity" }
            return $false
        }
        # Active protection windows (e.g. Satana shields Accursed from Trauma until she acts)
        if ($Char.Contains('ProtectionWindows')) {
            foreach ($pw in @($Char['ProtectionWindows'])) {
                if (@($pw.BlockedEffects) -icontains $name) {
                    if ($BlockReason) { $BlockReason.Value = "protection window" }
                    return $false
                }
            }
        }
        # Immunity buff blocks all debuffs
        if (Test-HasImmunity -Char $Char) {
            if ($BlockReason) { $BlockReason.Value = "Immunity" }
            return $false
        }

        $existing = @($Char.Debuffs | Where-Object { $_.Name -eq $name })
        if ($stacks -gt 0) {
            # Stackable debuff (Vulnerable, Darkness, Bleed, etc.)
            if ($existing.Count -gt 0) {
                $existing[0]["Stacks"] = [Math]::Min(5, [int]$existing[0]["Stacks"] + $stacks)
            } else {
                $Char.Debuffs.Add(@{ Name = $name; Stacks = $stacks }) | Out-Null
            }
        } elseif ($existing.Count -gt 0) {
            $existing[0]["Duration"] = [Math]::Max($existing[0]["Duration"], $duration)
        } else {
            $Char.Debuffs.Add(@{ Name = $name; Duration = $duration }) | Out-Null
        }
    } else {
        # Buff -- Darkness debuff blocks Speed Up on the affected character
        if ($name -eq "Speed Up" -and (Get-DarknessStacks -Char $Char) -gt 0) {
            if ($BlockReason) { $BlockReason.Value = "Darkness (blocks Speed Up)" }
            return $false
        }
        # Buff -- check lockdown passives (e.g. Hellverine blocks Defense Up on enemies)
        if ($State) {
            $ldReason = Test-BuffBlocked -State $State -TargetChar $Char -BuffName $name
            if ($ldReason) {
                if ($BlockReason) { $BlockReason.Value = "lockdown ($ldReason)" }
                return $false
            }
        }
        # Non-stackable, refresh duration
        $existing = @($Char.Buffs | Where-Object { $_.Name -eq $name })
        if ($existing.Count -gt 0) {
            $existing[0]["Duration"] = [Math]::Max($existing[0]["Duration"], $duration)
        } else {
            $Char.Buffs.Add(@{ Name = $name; Duration = $duration }) | Out-Null
        }
    }
    return $true
}

function Apply-AbilityEffects {
    # Reads the "effects" array from an ability object and applies each to the correct targets.
    param($State, [string]$ActorName, [string]$AbilityKey, [string]$PrimaryTarget, $EvadedTargets = $null)
    $actor = $State.Chars[$ActorName]
    $entry = $actor.AbilityEntry
    if (-not $entry -or -not $entry.abilities.$AbilityKey) { return }
    $ab = $entry.abilities.$AbilityKey
    if (-not $ab.effects) { return }

    $enemyTeam = if ($actor.Team -eq "attacker") { "defender" } else { "attacker" }
    $allyTeam  = $actor.Team

    foreach ($eff in @($ab.effects)) {
        $scope    = [string](Get-EffectProp $eff 'target')
        $effName  = [string](Get-EffectProp $eff 'name')
        $effType  = [string](Get-EffectProp $eff 'type')
        $condVal  = Get-EffectProp $eff 'condition_note'
        $condNote = if ($condVal) { " ($condVal)" } else { "" }

        # Determine target char names
        $targetNames = switch ($scope) {
            "all_enemies" {
                @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $enemyTeam -and -not $State.Chars[$_].Dead })
            }
            "all_allies" {
                @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $allyTeam -and -not $State.Chars[$_].Dead })
            }
            "self" {
                @($ActorName)
            }
            default {
                # "primary"
                $tgt = if ($PrimaryTarget -and $State.Chars.Contains($PrimaryTarget) -and -not $State.Chars[$PrimaryTarget].Dead) {
                    $PrimaryTarget
                } else { $null }
                if ($tgt) { @($tgt) } else { @() }
            }
        }

        # Trait filters from the effect definition
        $incTraits    = Get-EffectProp $eff 'include_traits'      # target MUST have at least ONE (OR)
        $excTraits    = Get-EffectProp $eff 'exclude_traits'      # skip if target has ANY of these (OR)
        $incTraitsAll = Get-EffectProp $eff 'include_traits_all'  # target MUST have ALL (AND) e.g. Mythic+Protector
        $excTraitsAll = Get-EffectProp $eff 'exclude_traits_all'  # skip if target has ALL of these (AND) e.g. non-MYTHIC PROTECTOR

        foreach ($tName in $targetNames) {
            $tChar = $State.Chars[$tName]
            if ($tChar.Dead) { continue }
            $tTraits = if ($tChar.Contains('Traits')) { @($tChar['Traits']) } else { @() }

            # include_traits (OR): skip if none match
            if ($incTraits -and @($incTraits).Count -gt 0) {
                $matched = @($incTraits) | Where-Object { $tTraits -icontains $_ }
                if (-not $matched) { continue }
            }
            # include_traits_all (AND): skip if any required trait is missing
            if ($incTraitsAll -and @($incTraitsAll).Count -gt 0) {
                $missing = @($incTraitsAll) | Where-Object { $tTraits -inotcontains $_ }
                if ($missing) { continue }
            }
            # exclude_traits (OR): skip if any excluded trait is present
            if ($excTraits -and @($excTraits).Count -gt 0) {
                $excluded = @($excTraits) | Where-Object { $tTraits -icontains $_ }
                if ($excluded) { continue }
            }
            # exclude_traits_all (AND): skip only if ALL listed traits are present (e.g. Mythic+Protector = skip)
            if ($excTraitsAll -and @($excTraitsAll).Count -gt 0) {
                $allPresent = @($excTraitsAll) | Where-Object { $tTraits -inotcontains $_ }
                if (-not $allPresent) { continue }  # all matched → skip this target
            }

            # Evade: skip enemy-directed effects on targets that dodged this attack
            if ($EvadedTargets -and $EvadedTargets.Contains($tName)) { continue }

            # Cleanse: remove all debuffs from target
            if ($effType -eq "cleanse") {
                $removed = $tChar.Debuffs.Count
                $tChar.Debuffs.Clear()
                $msg = "  [EFFECT] CLEANSE -> ${tName} ($removed debuffs cleared)"
                $State.RecentLog.Add($msg) | Out-Null
                $State.FullLog.Add($msg)   | Out-Null
                if ($State.Mode -eq "auto") { Write-Host $msg }
                continue
            }

            $blockReason = ""
            $applied = Apply-SingleEffect -Char $tChar -Effect $eff -BlockReason ([ref]$blockReason) -State $State
            $verb    = if ($effType -eq "buff") { "+" } else { "-" }
            if ($applied) {
                $msg = "  [EFFECT] ${verb}${effName} -> ${tName}${condNote}"
            } else {
                $msg = "  [EFFECT] ${effName} -> ${tName} BLOCKED ($blockReason)"
            }
            $State.RecentLog.Add($msg) | Out-Null
            $State.FullLog.Add($msg)   | Out-Null
            if ($State.Mode -eq "auto") { Write-Host $msg }

            # Reactive triggers: fire on opposing / same team when buff/debuff lands
            if ($applied) {
                if ($effType -eq "buff") {
                    # Enemy gained a positive effect — opponents react
                    $reactTeam = if ($tChar.Team -eq 'attacker') { 'defender' } else { 'attacker' }
                    foreach ($rn in @(Get-AliveTeam -State $State -Team $reactTeam)) {
                        Invoke-PassiveTriggers -State $State -ActorName $rn -When "on_enemy_buff"
                    }
                } elseif ($effType -eq "debuff") {
                    # Ally gained a negative effect — teammates react
                    foreach ($rn in @(Get-AliveTeam -State $State -Team $tChar.Team)) {
                        Invoke-PassiveTriggers -State $State -ActorName $rn -When "on_team_debuff"
                    }
                }
            }
        }
    }
}

function Invoke-SandboxAbility {
    param(
        $State,
        [string]$ActorName,
        [string]$AbilityKey,
        [string]$PrimaryTarget,    # name of primary target
        [object]$PassivesData
    )
    $actor = $State.Chars[$ActorName]
    $entry = $actor.AbilityEntry
    if (-not $entry -or -not $entry.abilities.$AbilityKey) {
        Add-SandboxLog -State $State -Message "  $ActorName has no $AbilityKey ability"
        return
    }
    $ab   = $entry.abilities.$AbilityKey
    $cost = if ($null -ne $ab.energy_cost) { [int]$ab.energy_cost } else { 0 }
    $actor.Energy -= $cost

    $resolved = Resolve-AbilityBestCase -Ability $ab

    # Expand hits to per-target pairs (handles rebound_chain, highest_speed, etc.)
    $hitPairs = @(Expand-HitsPerTarget -ResolvedAbility $resolved -PrimaryTarget $PrimaryTarget `
        -ActorName $ActorName -ActorTeam $actor.Team -State $State)

    # Crit roll — once per ability, all hits share the result
    $cc        = [double]$actor.Stats.EffectiveCC   # e.g. 40 = 40% chance
    $critRoll  = Get-Random -Minimum 0 -Maximum 100
    $wasCrit   = $critRoll -lt $cc
    $critMult  = if ($wasCrit) { [float]$actor.Stats.CritMultiplier } else { 1.0 }

    # Accumulate damage per target (multiple hits can hit the same target)
    $perTargetDmg    = [ordered]@{}
    $deflectConsumed = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $deflectBlocked  = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    $ignoreDefUp  = $resolved.Flags -contains "ignores_defense_up"
    # Darkness penalty: actor with Darkness deals -25% damage per stack
    $actorDarkness = Get-DarknessStacks -Char $actor
    $darknessDmgMult = [Math]::Max(0.0, 1.0 - ($actorDarkness * 0.25))
    foreach ($pair in $hitPairs) {
        $tName = $pair.Target
        $tChar = $State.Chars[$tName]
        if ($tChar.Dead) { continue }
        if ($pair.Contains('HpPctHit')) {
            $hpSrc   = [string]$pair.HpPctHit.hp_source
            $hpBase  = if ($hpSrc -eq "attacker") { [float]$actor.Stats.EffectiveHP } else { [float]$tChar.Stats.EffectiveHP }
            $hitDmg  = [long][Math]::Round($hpBase * [float]$pair.HpPctHit.pct)
        } else {
            # Deflect: if ability crit, check if this target has Deflect — one stack blocks the crit for the whole ability
            $effectiveCritMult = $critMult
            if ($wasCrit -and -not $deflectConsumed.Contains($tName)) {
                $deflectEntries = @($tChar.Buffs | Where-Object { $_.Name -eq 'Deflect' })
                if ($deflectEntries.Count -gt 0) {
                    $dEntry  = $deflectEntries[0]
                    $dStacks = if ($dEntry.Contains('Stacks')) { [int]$dEntry['Stacks'] } else { 1 }
                    if ($dStacks -le 1) { $tChar.Buffs.Remove($dEntry) | Out-Null }
                    else                { $dEntry['Stacks'] = $dStacks - 1 }
                    $deflectConsumed.Add($tName) | Out-Null
                    $deflectBlocked.Add($tName)  | Out-Null
                    $effectiveCritMult = 1.0
                }
            } elseif ($deflectConsumed.Contains($tName)) {
                $effectiveCritMult = 1.0  # multi-hit: all hits on this target lose crit
            }
            $defUp   = (-not $ignoreDefUp) -and (Has-Buff -Char $tChar -BuffName "Defense Up")
            $offUp   = Has-Buff -Char $actor -BuffName "Offense Up"
            $vulnSt  = Get-VulnerableStacks -Char $tChar
            $armor   = if ($pair.IsPiercing) { 0.0 } else { [float]$tChar.Stats.Armor }
            $hitDmg  = [long][Math]::Round((Get-DamageEstimate `
                -AttackerDmgStat      ([float]$actor.Stats.EffectiveDMG * $darknessDmgMult) `
                -AbilityMultiplier    $pair.Pct `
                -CritMultiplier       $effectiveCritMult `
                -VulnerableStacks     $vulnSt `
                -ArmorStat            $armor `
                -IsPiercing:$pair.IsPiercing `
                -DefenseUp:$defUp `
                -OffenseUp:$offUp `
                -CrucibleVillainBonus 0.50 `
                -IsoModifier          1.0))
        }
        if (-not $perTargetDmg.Contains($tName)) { $perTargetDmg[$tName] = 0L }
        $perTargetDmg[$tName] += $hitDmg
    }

    # Determine scope label for announce line
    $allHitScopes  = @($resolved.DamageHits | ForEach-Object { [string]$_.target } | Select-Object -Unique)
    $effectiveScope = "primary"
    if     ($allHitScopes -contains "all_enemies")                { $effectiveScope = "all_enemies" }
    elseif ($allHitScopes -contains "rebound_chain")              { $effectiveScope = "all_enemies" }
    elseif ($allHitScopes -contains "primary_and_adjacent" -or
            $allHitScopes -contains "chain_adjacent")             { $effectiveScope = "primary_and_adjacent" }

    $scopeLabel  = if ($effectiveScope -eq "all_enemies") { " [AoE]" } `
                   elseif ($effectiveScope -eq "primary_and_adjacent") { " [+adj]" } `
                   elseif ($allHitScopes -contains "highest_speed" -or $allHitScopes -contains "rebound_chain") { " [chain]" } `
                   elseif ($PrimaryTarget) { " >> $PrimaryTarget" } else { "" }
    $repeatLabel = if ($resolved.OnKillRepeat) { " [on_kill_repeat]" } else { "" }
    $critLabel   = if ($wasCrit) { " [CRIT $([int]$cc)%->$([int]($actor.Stats.CritMultiplier * 100))CD]" } else { "" }
    $hasEffectsData = $ab.PSObject.Properties['effects'] -and @($ab.effects).Count -gt 0
    $noDataWarn     = if (-not $hasEffectsData) { " [!no-effects-data]" } else { "" }
    Add-SandboxLog -State $State -Message "$ActorName >> $($ab.name)$scopeLabel$repeatLabel$critLabel$noDataWarn"

    $kills        = [System.Collections.Generic.List[string]]::new()
    $allKills     = [System.Collections.Generic.List[string]]::new()  # accumulates all kills incl. wave repeats
    $cannotCounter          = $resolved.Flags -contains "cannot_be_counterattacked"
    $abilityNoRevive        = $resolved.Flags -contains "no_revive_on_kill"
    $abilityIgnoresThreshold = $resolved.Flags -contains "ignores_threshold_passive"
    $abilityIsUnavoidable   = $resolved.Flags -contains "unavoidable"

    # Apply accumulated damage per target
    $evadedTargets = [System.Collections.Generic.HashSet[string]]::new([System.StringComparer]::OrdinalIgnoreCase)
    foreach ($tName in @($perTargetDmg.Keys)) {
        $tChar = $State.Chars[$tName]
        if ($tChar.Dead) { continue }

        # Evade check — consume one stack and skip all damage/effects for this target (unless Unavoidable)
        if (-not $abilityIsUnavoidable) {
            $evadeEntries = @($tChar.Buffs | Where-Object { $_.Name -eq "Evade" })
            if ($evadeEntries.Count -gt 0) {
                $evadeEntry = $evadeEntries[0]
                $currentStacks = if ($evadeEntry.Contains('Stacks')) { [int]$evadeEntry['Stacks'] } else { 1 }
                if ($currentStacks -le 1) {
                    $tChar.Buffs.Remove($evadeEntry) | Out-Null
                    $remaining = 0
                } else {
                    $evadeEntry['Stacks'] = $currentStacks - 1
                    $remaining = $currentStacks - 1
                }
                Add-SandboxLog -State $State -Message "  -> $tName`: [EVADE] ($remaining Evade remaining)"
                $evadedTargets.Add($tName) | Out-Null
                continue
            }
        }

        $dmg  = $perTargetDmg[$tName]

        $oldHPPct = if ($tChar.MaxHP -gt 0) { [double]$tChar.CurrentHP / [double]$tChar.MaxHP * 100.0 } else { 0.0 }
        $bAbs = [ref]0L; $wasBlocked = [ref]$false
        $result = Apply-DamageToChar -Char $tChar -DamageAmount $dmg -BarrierAbsorbed $bAbs -WasBlocked $wasBlocked
        $bNote      = if ($bAbs.Value -gt 0)                      { " (Barrier: $($bAbs.Value.ToString('N0')))" } else { "" }
        $blkNote    = if ($wasBlocked.Value)                       { " [BLOCKED $([int]$tChar.BlockAmount)%]" } else { "" }
        $deflNote   = if ($deflectBlocked.Contains($tName))        { " [DEFLECT]" } else { "" }

        if ($result -eq "dead") {
            $kills.Add($tName) | Out-Null
            $allKills.Add($tName) | Out-Null
            Add-SandboxLog -State $State -Message "  -> $tName`: $($dmg.ToString('N0'))$bNote$blkNote$deflNote [DEAD]"
        } elseif ($result -eq "deathproof") {
            Add-SandboxLog -State $State -Message "  -> $tName`: $($dmg.ToString('N0'))$bNote$blkNote$deflNote [DEATHPROOF - survived at 1 HP]"
        } elseif ($result -eq "ccr_survival") {
            Add-SandboxLog -State $State -Message ("  -> " + $tName + ": $($dmg.ToString('N0'))$bNote$blkNote$deflNote [!! CCR SURVIVED -- Cosmic Control Rod cleared, full heal to $($tChar.CurrentHP.ToString('N0')) HP]")
        } else {
            $hpPct = if ($tChar.MaxHP -gt 0) { [int]($tChar.CurrentHP / $tChar.MaxHP * 100) } else { 0 }
            Add-SandboxLog -State $State -Message "  -> $tName`: $($dmg.ToString('N0'))$bNote$blkNote$deflNote ($($tChar.CurrentHP.ToString('N0')) HP, ${hpPct}%)"
        }

        # Threshold passives — fire even on dead targets (threshold crossed on the killing blow)
        $newHPPct = if ($tChar.MaxHP -gt 0 -and $result -ne "dead") { [double]$tChar.CurrentHP / [double]$tChar.MaxHP * 100.0 } else { 0.0 }
        Resolve-ThresholdPassives -State $State -HurtCharName $tName -OldHPPct $oldHPPct -NewHPPct $newHPPct `
            -IgnoresThreshold $abilityIgnoresThreshold -PassivesData $PassivesData

        # Counterattack from primary target if they survived
        if ($tName -eq $PrimaryTarget -and $result -ne "dead") {
            Invoke-CounterAttack -State $State -DefenderName $tName -AttackerName $ActorName `
                -CannotCounter $cannotCounter -PassivesData $PassivesData
        }

        # on_attacked passive triggers for any character that took damage and survived
        if ($result -ne "dead") {
            # Provide attacker context so passive_triggers counterattack knows who to fire back at
            $State['_CounterAttackerCtx'] = $ActorName
            Invoke-PassiveTriggers -State $State -ActorName $tName -When "on_attacked"
            $State.Remove('_CounterAttackerCtx') | Out-Null
        }
    }

    # Apply heals (heal_hits on the ability object)
    if ($ab.PSObject.Properties['heal_hits'] -and @($ab.heal_hits).Count -gt 0) {
        $healEnemyTeam = if ($actor.Team -eq "attacker") { "defender" } else { "attacker" }
        foreach ($healHit in @($ab.heal_hits)) {
            $healTarget = [string](Get-EffectProp $healHit 'target')
            $healPct    = [double](Get-EffectProp $healHit 'heal_pct')
            $healTeam   = if ($healTarget -eq 'all_enemies') { $healEnemyTeam } else { $actor.Team }
            $healScope  = if ($healTarget -eq 'self') { @($ActorName) } else {
                @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq $healTeam -and -not $State.Chars[$_].Dead })
            }
            foreach ($hName in $healScope) {
                $hChar = $State.Chars[$hName]
                if ($hChar.Dead) { continue }
                $healAmt = [long][Math]::Round([double]$hChar.MaxHP * $healPct / 100.0)
                $oldHP   = $hChar.CurrentHP
                $hChar.CurrentHP = [Math]::Min($hChar.CurrentHP + $healAmt, $hChar.MaxHP)
                $actual  = $hChar.CurrentHP - $oldHP
                $hpPct   = if ($hChar.MaxHP -gt 0) { [int]($hChar.CurrentHP / $hChar.MaxHP * 100) } else { 0 }
                $msg = "  [HEAL] ${hName}: +$($actual.ToString('N0')) HP ($($hChar.CurrentHP.ToString('N0')) HP, ${hpPct}%)"
                $State.RecentLog.Add($msg) | Out-Null
                $State.FullLog.Add($msg)   | Out-Null
                if ($State.Mode -eq "auto") { Write-Host $msg }
            }
        }
    }

    # Apply ability effects (buffs/debuffs/cleanse defined in effects[] on the ability)
    Apply-AbilityEffects -State $State -ActorName $ActorName -AbilityKey $AbilityKey -PrimaryTarget $PrimaryTarget -EvadedTargets $evadedTargets

    # On Kill passives (once per kill): passives.json triggers + passive triggers[]
    foreach ($killed in $kills) {
        Trigger-OnKillPassives -State $State -KillerName $ActorName -PassivesData $PassivesData
        Invoke-PassiveTriggers -State $State -ActorName $ActorName -When "on_kill"
    }

    # On Kill ability repeat
    if ($resolved.OnKillRepeat -and $kills.Count -gt 0) {
        $waveNum = 0
        $waveKills = @($kills)
        while ($waveKills.Count -gt 0 -and $waveNum -lt 5) {
            $waveNum++
            $et = if ($actor.Team -eq "attacker") { "defender" } else { "attacker" }
            $aliveEnemies = @(Get-AliveTeam -State $State -Team $et)
            if ($aliveEnemies.Count -eq 0) { break }

            Add-SandboxLog -State $State -Message "  [ON KILL x$($kills.Count)] Repeat Wave ${waveNum}:"
            $waveKills = [System.Collections.Generic.List[string]]::new()

            foreach ($eName in $aliveEnemies) {
                $eTgt = $State.Chars[$eName]
                $eDmgResult = Compute-SandboxDamage `
                    -ResolvedAbility $resolved `
                    -AtkStats        $actor.Stats `
                    -AtkChar         $actor `
                    -DefStats        $eTgt.Stats `
                    -DefChar         $eTgt
                $eDmg      = $eDmgResult.Damage
                $eCritNote = if ($eDmgResult.WasCrit) { " [CRIT]" } else { "" }

                $eOldHPPct = if ($eTgt.MaxHP -gt 0) { [double]$eTgt.CurrentHP / [double]$eTgt.MaxHP * 100.0 } else { 0.0 }
                $eBabs = [ref]0L; $eBlocked = [ref]$false
                $eResult = Apply-DamageToChar -Char $eTgt -DamageAmount $eDmg -BarrierAbsorbed $eBabs -WasBlocked $eBlocked
                $eBNote  = if ($eBabs.Value -gt 0) { " (Barrier: $($eBabs.Value.ToString('N0')))" } else { "" }
                $eBlkNote = if ($eBlocked.Value)    { " [BLOCKED $([int]$eTgt.BlockAmount)%]" } else { "" }

                if ($eResult -eq "dead") {
                    $waveKills.Add($eName) | Out-Null
                    $allKills.Add($eName) | Out-Null
                    Add-SandboxLog -State $State -Message "    $eName`: $($eDmg.ToString('N0'))$eCritNote$eBNote$eBlkNote [DEAD]"
                    Trigger-OnKillPassives -State $State -KillerName $ActorName -PassivesData $PassivesData
                } elseif ($eResult -eq "deathproof") {
                    Add-SandboxLog -State $State -Message "    $eName`: $($eDmg.ToString('N0'))$eCritNote$eBNote$eBlkNote [DEATHPROOF]"
                } elseif ($eResult -eq "ccr_survival") {
                    Add-SandboxLog -State $State -Message ("    " + $eName + ": $($eDmg.ToString('N0'))$eCritNote$eBNote$eBlkNote [!! CCR SURVIVED -- full heal to $($eTgt.CurrentHP.ToString('N0')) HP]")
                } else {
                    $ePct = if ($eTgt.MaxHP -gt 0) { [int]($eTgt.CurrentHP / $eTgt.MaxHP * 100) } else { 0 }
                    Add-SandboxLog -State $State -Message "    $eName`: $($eDmg.ToString('N0'))$eCritNote$eBNote$eBlkNote ($($eTgt.CurrentHP.ToString('N0')) HP, ${ePct}%)"
                }

                $eNewHPPct = if ($eTgt.MaxHP -gt 0 -and $eResult -ne "dead") { [double]$eTgt.CurrentHP / [double]$eTgt.MaxHP * 100.0 } else { 0.0 }
                Resolve-ThresholdPassives -State $State -HurtCharName $eName -OldHPPct $eOldHPPct -NewHPPct $eNewHPPct `
                    -IgnoresThreshold $abilityIgnoresThreshold -PassivesData $PassivesData
            }
        }
    }

    # Revive resolution — fires after all kills and on-kill repeat waves are done
    Resolve-PostAbilityRevives -State $State -AllKills $allKills -AbilityNoRevive $abilityNoRevive -PassivesData $PassivesData

    # Passive cliff check — fires after revives settle so cliff count is accurate
    Test-PassiveCliffsAfterKill -State $State

    # ── Emma Frost (X-Men) mind control ─────────────────────────────────────
    # Special: highest-DMG ally of primary target attacks primary target (+50% DMG, Offense Down)
    # Ultimate: all enemies adjacent to primary target attack primary target (+50% DMG each)
    if ($ActorName -eq 'EMMA FROST (X-MEN)' -and @('special','ultimate') -contains $AbilityKey) {
        Invoke-EmmaFrostXMenMindControl -State $State -AbilityKey $AbilityKey -PrimaryTarget $PrimaryTarget
    }

    # ── Professor Xavier special mind control ─────────────────────────────────
    # "To me, my X-Men!" special: 2 highest-DMG alive enemies attack primary target (+100% DMG each)
    if ($ActorName -eq 'PROFESSOR XAVIER' -and $AbilityKey -eq 'special') {
        if ($PrimaryTarget -and $State.Chars.Contains($PrimaryTarget) -and -not $State.Chars[$PrimaryTarget].Dead) {
            $primaryTeam = $State.Chars[$PrimaryTarget].Team
            $controllers = @($State.Chars.Keys | Where-Object {
                $State.Chars[$_].Team -eq $primaryTeam -and -not $State.Chars[$_].Dead -and $_ -ne $PrimaryTarget
            } | Sort-Object { [long]$State.Chars[$_].Stats.EffectiveDMG } -Descending | Select-Object -First 2)
            foreach ($ctrl in $controllers) {
                Add-SandboxLog -State $State -Message "  [XAVIER SPECIAL MIND CONTROL] $ctrl attacks ally $PrimaryTarget (+100% DMG)"
                Invoke-ForcedAttack -State $State -AttackerName $ctrl -TargetName $PrimaryTarget `
                    -Label "XAVIER MC" -DmgBonus 1.00
            }
        }
    }

    # ── Battlefield Effect clearing ──────────────────────────────────────────
    # Darkstar Ultimate: clears BFEs on allied team
    # Gorr Ultimate: clears BFEs on enemy team
    # Professor Xavier Special ("To me, my X-Men!"): clears BFEs on allied team
    if ($State.Contains('BFEs')) {
        $actorEnemyTeam = if ($actor.Team -eq 'attacker') { 'defender' } else { 'attacker' }
        if ($ActorName -eq 'DARKSTAR' -and $AbilityKey -eq 'ultimate') {
            Clear-BFEForTeam -State $State -Team $actor.Team -ClearerName $ActorName
        }
        if ($ActorName -eq 'GORR' -and $AbilityKey -eq 'ultimate') {
            Clear-BFEForTeam -State $State -Team $actorEnemyTeam -ClearerName $ActorName
        }
        if ($ActorName -eq 'PROFESSOR XAVIER' -and $AbilityKey -eq 'special') {
            Clear-BFEForTeam -State $State -Team $actor.Team -ClearerName $ActorName
        }
        if ($ActorName -eq 'MALEKITH' -and $AbilityKey -eq 'special') {
            Clear-BFEForTeam -State $State -Team $actor.Team -ClearerName $ActorName
        }
    }

    # ── Battlefield Effect setup ─────────────────────────────────────────────
    # Odin Basic → All-Father's Fury on enemy team (unconditional)
    # Odin Special → All-Father's Fury if Odin has acted before (TurnsActed > 0)
    #   (simplified: always set on special since Odin usually uses basic first in real play)
    # Knull Ultimate → Enveloping Darkness on enemy team (ignoring Exhausted for sandbox)
    if ($State.Contains('BFEs')) {
        $actorEnemyTeam = if ($actor.Team -eq 'attacker') { 'defender' } else { 'attacker' }
        if ($ActorName -eq 'ODIN' -and $AbilityKey -eq 'basic') {
            Set-BattlefieldEffect -State $State -Name "All-Father's Fury" -AffectedTeam $actorEnemyTeam -Source 'ODIN'
        }
        if ($ActorName -eq 'ODIN' -and $AbilityKey -eq 'special') {
            # Only set if Odin has previously used Basic/Counter/Assist (TurnsActed > 0 as proxy)
            if ($actor.TurnsActed -gt 0) {
                Set-BattlefieldEffect -State $State -Name "All-Father's Fury" -AffectedTeam $actorEnemyTeam -Source 'ODIN'
            }
        }
        if ($ActorName -eq 'KNULL' -and $AbilityKey -eq 'ultimate') {
            Set-BattlefieldEffect -State $State -Name "Enveloping Darkness" -AffectedTeam $actorEnemyTeam -Source 'KNULL'
        }
    }
}

# ==========================================
# WIN CONDITION
# ==========================================

function Test-WinCondition {
    param($State)
    $atkAlive = (Get-AliveTeam -State $State -Team "attacker").Count
    $defAlive = (Get-AliveTeam -State $State -Team "defender").Count
    if ($atkAlive -eq 0 -and $defAlive -eq 0) { return "draw" }
    if ($defAlive -eq 0) { return "attacker" }
    if ($atkAlive -eq 0) { return "defender" }
    return $null
}

# ==========================================
# DISPLAY
# ==========================================

function Format-HPBar {
    param([long]$Current, [long]$Max, [int]$Width = 10)
    if ($Max -le 0) { return ("[" + ("." * $Width) + "]") }
    $pct    = [Math]::Max(0.0, [Math]::Min(1.0, $Current / [double]$Max))
    $filled = [int][Math]::Round($pct * $Width)
    $empty  = $Width - $filled
    return "[" + ("#" * $filled) + ("." * $empty) + "]"
}

function Format-CharStatusLine {
    param([hashtable]$Char, [string]$Name, [bool]$IsActing)
    $bar = Format-HPBar -Current $Char.CurrentHP -Max $Char.MaxHP -Width 10
    $pct = if ($Char.MaxHP -gt 0) { [int]([Math]::Max(0, $Char.CurrentHP) / $Char.MaxHP * 100) } else { 0 }

    $buffParts = @($Char.Buffs | ForEach-Object {
        $dur = if ($_.Contains("Duration")) { " $($_['Duration'])T" } else { "" }
        "$($_['Name'])$dur"
    })
    $debuffParts = @($Char.Debuffs | ForEach-Object {
        $st = if ($_.Contains("Stacks") -and [int]$_["Stacks"] -gt 1) { ":$($_['Stacks'])" } else { "" }
        "$($_['Name'])$st"
    })

    $buffStr   = if ($buffParts.Count -gt 0)   { " [$($buffParts -join ',')]"   } else { "" }
    $debuffStr = if ($debuffParts.Count -gt 0)  { " {$($debuffParts -join ',')}" } else { "" }
    $barrStr   = if ($Char.CurrentBarrier -gt 0) { " Barr:$(($Char.CurrentBarrier / 1000000.0).ToString('F1'))M" } else { "" }
    $actStr    = if ($IsActing) { " <--" } else { "" }
    $deadStr   = if ($Char.Dead) { " [DEAD]" } else { "" }

    $shortName = if ($Name.Length -gt 20) { $Name.Substring(0, 19) + "." } else { $Name }
    return ("[{0}] {1,-20} {2} {3,3}%  {4,3}E{5}{6}{7}{8}{9}" -f `
        $Char.Position, $shortName, $bar, $pct, $Char.Energy, $barrStr, $buffStr, $debuffStr, $actStr, $deadStr)
}

function Show-CombatDisplay {
    param($State, [string]$ActorName)
    Clear-Host

    $actor     = $State.Chars[$ActorName]
    $teamLabel = if ($actor.Team -eq "attacker") { "Your Team" } else { "Opponent" }
    $header    = "TURN $($State.Turn)  |  $ActorName  [$teamLabel]  SPD $($actor.Stats.Speed)"
    $line      = "-" * ([Math]::Max(55, $header.Length + 4))

    Write-Host ""
    Write-Host " $line" -ForegroundColor Cyan
    Write-Host "  $header" -ForegroundColor Cyan
    # Show active BFEs inline with header
    if ($State.BFEs -and $State.BFEs.Count -gt 0) {
        foreach ($bfeName in $State.BFEs.Keys) {
            $bfe = $State.BFEs[$bfeName]
            Write-Host ("  [BFE] $bfeName — affects $($bfe.AffectedTeam) team") -ForegroundColor Magenta
        }
    }
    Write-Host " $line" -ForegroundColor Cyan

    # Your team
    Write-Host ""
    Write-Host "  YOUR TEAM:" -ForegroundColor Green
    $atkChars = @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq "attacker" } |
                  Sort-Object { $State.Chars[$_].Position })
    foreach ($name in $atkChars) {
        $c     = $State.Chars[$name]
        $line2 = Format-CharStatusLine -Char $c -Name $name -IsActing ($name -eq $ActorName)
        $color = if ($c.Dead) { "DarkGray" } elseif ($name -eq $ActorName) { "Yellow" } else { "Green" }
        Write-Host "  $line2" -ForegroundColor $color
    }

    # Opponents
    Write-Host ""
    Write-Host "  OPPONENTS:" -ForegroundColor Red
    $defChars = @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq "defender" } |
                  Sort-Object { $State.Chars[$_].Position })
    foreach ($name in $defChars) {
        $c     = $State.Chars[$name]
        $line2 = Format-CharStatusLine -Char $c -Name $name -IsActing ($name -eq $ActorName)
        $color = if ($c.Dead) { "DarkGray" } else { "Red" }
        Write-Host "  $line2" -ForegroundColor $color
    }

    # Recent log — full action, but collapse repetitive AoE lines
    if ($State.RecentLog.Count -gt 0) {
        Write-Host ""
        Write-Host "  LAST ACTION:" -ForegroundColor DarkGray
        $log = @($State.RecentLog)

        # Collapse AoE damage lines: "  -> NAME: X (Y HP, Z%)" × N → summarize
        $i = 0
        while ($i -lt $log.Count) {
            $line = $log[$i]
            # Group consecutive "  -> NAME: dmg ..." damage lines (collapse if > 3)
            if ($line -match '^\s+->\s+\S') {
                $dmgGroup = @($line)
                while ($i + 1 -lt $log.Count -and $log[$i+1] -match '^\s+->\s+\S') {
                    $i++; $dmgGroup += $log[$i]
                }
                if ($dmgGroup.Count -gt 3) {
                    # Show header line, first 2, "..." and last
                    Write-Host "  $($dmgGroup[0])" -ForegroundColor DarkGray
                    Write-Host "  $($dmgGroup[1])" -ForegroundColor DarkGray
                    Write-Host "    ... ($($dmgGroup.Count - 2) more)" -ForegroundColor DarkGray
                    Write-Host "  $($dmgGroup[-1])" -ForegroundColor DarkGray
                } else {
                    $dmgGroup | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                }
            }
            # Group consecutive "[EFFECT] X -> NAME" lines for same effect name
            elseif ($line -match '^\s+\[EFFECT\]') {
                $effGroup = @($line)
                while ($i + 1 -lt $log.Count -and $log[$i+1] -match '^\s+\[EFFECT\]') {
                    $i++; $effGroup += $log[$i]
                }
                if ($effGroup.Count -gt 3) {
                    # Check if all lines are the same effect (just different targets)
                    $firstEffect = if ($effGroup[0] -match '\[EFFECT\]\s+(.+?)\s+->\s+') { $Matches[1] } else { "" }
                    $allSame = @($effGroup | Where-Object { $_ -notmatch "\b$([regex]::Escape($firstEffect))\b" }).Count -eq 0
                    if ($allSame -and $firstEffect) {
                        $blocked = @($effGroup | Where-Object { $_ -match 'BLOCKED' })
                        $applied = @($effGroup | Where-Object { $_ -notmatch 'BLOCKED' })
                        if ($blocked.Count -gt 0 -and $applied.Count -gt 0) {
                            Write-Host "  [EFFECT] $firstEffect -> $($applied.Count)x applied, $($blocked.Count)x BLOCKED" -ForegroundColor DarkGray
                        } elseif ($blocked.Count -gt 0) {
                            $reason = if ($blocked[0] -match 'BLOCKED \((.+?)\)') { $Matches[1] } else { "blocked" }
                            Write-Host "  [EFFECT] $firstEffect -> ALL BLOCKED ($reason)" -ForegroundColor DarkGray
                        } else {
                            Write-Host "  [EFFECT] $firstEffect -> $($applied.Count)x targets" -ForegroundColor DarkGray
                        }
                    } else {
                        $effGroup | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                    }
                } else {
                    $effGroup | ForEach-Object { Write-Host "  $_" -ForegroundColor DarkGray }
                }
            }
            else {
                Write-Host "  $line" -ForegroundColor DarkGray
            }
            $i++
        }
    }
    Write-Host ""
}

function Show-AbilityMenu {
    param($State, [string]$ActorName, [string]$CurrentTarget)
    $actor = $State.Chars[$ActorName]
    $avail = Get-AvailableAbilities -Char $actor

    Write-Host "  ABILITIES (Energy: $($actor.Energy)E):" -ForegroundColor Cyan
    foreach ($key in @("basic", "special", "ultimate")) {
        if (-not $avail.Contains($key)) { continue }
        $a = $avail[$key]
        $keyLetter = $key.Substring(0, 1).ToUpper()
        $readyStr  = if ($a.Ready) { "[READY]" } else { "[need $($a.EnergyCost)E, have $($actor.Energy)E]" }
        $ab        = $a.AbilityObj
        $hasDmg    = Get-AbilityHasDamage -Ab $ab
        $scopes    = if ($hasDmg -and $ab.damage_hits) { @($ab.damage_hits | ForEach-Object { $_.target } | Select-Object -Unique) -join "/" } else { "" }
        $repeatStr = if ($ab.on_kill_repeat) { " on_kill_repeat" } else { "" }
        $suppStr   = if (-not $hasDmg) { " [SUPPORT]" } else { "" }
        $line      = ("    [{0}] {1,-28} ({2}E) {3}{4}{5}  {6}" -f $keyLetter, $a.Name, $a.EnergyCost, $scopes, $repeatStr, $suppStr, $readyStr)
        $color     = if ($a.Ready) { "White" } else { "DarkGray" }
        Write-Host $line -ForegroundColor $color
    }

    if ($CurrentTarget -and $actor.Team -eq "attacker") {
        Write-Host ""
        Write-Host "  Target: $CurrentTarget  |  t1-t5 to change" -ForegroundColor Yellow
    }
    Write-Host ""
    Write-Host "  (b/s/u) pick ability  (t1-t5) change target  (sk) skip turn" -ForegroundColor DarkGray
    Write-Host "  > " -ForegroundColor Cyan -NoNewline
}

function Show-CombatSummary {
    param($State)
    $sepLine = "=" * 50
    Write-Host ""
    Write-Host " $sepLine" -ForegroundColor Cyan
    Write-Host "  COMBAT COMPLETE  --  Turns: $($State.Turn)" -ForegroundColor Cyan
    Write-Host " $sepLine" -ForegroundColor Cyan

    $resultColor = "White"
    $resultText  = "INCONCLUSIVE (max turns reached)"
    switch ($State.Winner) {
        "attacker" { $resultText = "YOUR TEAM WINS!";      $resultColor = "Green" }
        "defender" { $resultText = "OPPONENTS WIN";        $resultColor = "Red"   }
        "draw"     { $resultText = "DRAW (mutual wipe)";   $resultColor = "Yellow"}
    }
    Write-Host "  RESULT: $resultText" -ForegroundColor $resultColor
    Write-Host ""

    Write-Host "  YOUR TEAM:" -ForegroundColor Green
    foreach ($name in @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq "attacker" } | Sort-Object { $State.Chars[$_].Position })) {
        $c = $State.Chars[$name]
        if ($c.Dead) {
            Write-Host ("    [{0}] {1,-28} DEAD" -f $c.Position, $name) -ForegroundColor DarkGray
        } else {
            $pct = [int]($c.CurrentHP / $c.MaxHP * 100)
            Write-Host ("    [{0}] {1,-28} {2}% HP  ($($c.CurrentHP.ToString('N0')))" -f $c.Position, $name, $pct) -ForegroundColor Green
        }
    }
    Write-Host ""
    Write-Host "  OPPONENTS:" -ForegroundColor Red
    foreach ($name in @($State.Chars.Keys | Where-Object { $State.Chars[$_].Team -eq "defender" } | Sort-Object { $State.Chars[$_].Position })) {
        $c = $State.Chars[$name]
        if ($c.Dead) {
            Write-Host ("    [{0}] {1,-28} DEAD" -f $c.Position, $name) -ForegroundColor DarkGray
        } else {
            $pct = [int]($c.CurrentHP / $c.MaxHP * 100)
            Write-Host ("    [{0}] {1,-28} {2}% HP  ($($c.CurrentHP.ToString('N0')))" -f $c.Position, $name, $pct) -ForegroundColor Red
        }
    }

    Write-Host ""
    Write-Host "  FULL COMBAT LOG:" -ForegroundColor Cyan
    foreach ($entry in $State.FullLog) {
        Write-Host "  $entry" -ForegroundColor DarkGray
    }
    Write-Host ""
}

# ==========================================
# INTERACTIVE INPUT
# ==========================================

function Read-SandboxInput {
    # Prompts the player, returns @{ Ability = "basic"|"special"|"ultimate"|$null; Target = name }
    param($State, [string]$ActorName)
    $actor = $State.Chars[$ActorName]
    $avail = Get-AvailableAbilities -Char $actor

    $currentTarget = Get-DefaultTarget -ActorTeam $actor.Team -State $State

    while ($true) {
        Show-CombatDisplay -State $State -ActorName $ActorName
        Show-AbilityMenu   -State $State -ActorName $ActorName -CurrentTarget $currentTarget

        $raw = (Read-Host).Trim().ToLower()

        if ($raw -eq "sk") {
            return @{ Ability = $null; Target = $currentTarget }
        }

        # Change target
        if ($raw -match "^t([1-5])$") {
            $pos   = [int]$Matches[1]
            $found = Get-EnemyNameByPosition -ActorTeam $actor.Team -Position $pos -State $State
            if ($found) { $currentTarget = $found }
            else { Write-Host "  No alive opponent at position $pos" -ForegroundColor Yellow; Start-Sleep -Milliseconds 800 }
            continue
        }

        # Pick ability
        $keyMap = @{ "b" = "basic"; "s" = "special"; "u" = "ultimate" }
        if ($keyMap.Contains($raw)) {
            $key = $keyMap[$raw]
            if (-not $avail.Contains($key)) {
                Write-Host "  $key ability not available" -ForegroundColor Yellow; Start-Sleep -Milliseconds 800; continue
            }
            if (-not $avail[$key].Ready) {
                Write-Host "  Not enough energy (need $($avail[$key].EnergyCost)E, have $($actor.Energy)E)" -ForegroundColor Yellow
                Start-Sleep -Milliseconds 800; continue
            }
            return @{ Ability = $key; Target = $currentTarget }
        }

        Write-Host "  Invalid: use b/s/u (ability), t1-t5 (target), sk (skip)" -ForegroundColor Yellow
        Start-Sleep -Milliseconds 800
    }
}

# ==========================================
# MAIN LOOP
# ==========================================

function Start-Sandbox {
    param(
        $State,
        [object]$AbilityData,
        [object]$PassivesData
    )

    Write-Host ""
    Write-Host " === SANDBOX COMBAT ===" -ForegroundColor Cyan
    Write-Host " Mode: $($State.Mode)  |  Max turns: $($State.MaxTurns)" -ForegroundColor DarkGray

    # Print initial turn order preview (ties resolved randomly in actual play)
    $speedOrder = @($State.Chars.Keys | Where-Object { -not $State.Chars[$_].Dead } |
                    Sort-Object @{E = { [double]$State.Chars[$_].Stats.Speed * [double]$State.Chars[$_].SpeedMod }; D = $true },
                                @{E = { Get-Random }; D = $true })
    $speedLine = @($speedOrder | ForEach-Object {
        $c = $State.Chars[$_]
        $spd = [int]([double]$c.Stats.Speed * [double]$c.SpeedMod)
        "$_ ($spd)"
    }) -join " -> "
    Write-Host " Speed order: $speedLine  [ties randomized]" -ForegroundColor DarkGray

    # Spawn state summary: show buffs, barriers, and blocked buffs per character
    Write-Host ""
    Write-Host " SPAWN STATE:" -ForegroundColor DarkGray
    foreach ($team in @("attacker","defender")) {
        $label = if ($team -eq "attacker") { "Your Team" } else { "Opponents" }
        Write-Host "  $label" -ForegroundColor $(if ($team -eq "attacker") { "Green" } else { "Red" })
        foreach ($cName in @($State.Chars.Keys)) {
            $c = $State.Chars[$cName]
            if ($c.Team -ne $team) { continue }
            $buffList   = @($c.Buffs  | ForEach-Object { $_.Name })
            $debuffList = @($c.Debuffs | ForEach-Object {
                $st = if ($_.Contains("Stacks") -and [int]$_["Stacks"] -gt 1) { "x$($_['Stacks'])" } else { "" }
                "$($_['Name'])$st"
            })
            $barrierStr  = if ($c.CurrentBarrier -gt 0)  { " Barrier:$('{0:N0}' -f $c.CurrentBarrier)" } else { "" }
            $buffStr     = if ($buffList.Count -gt 0)    { " Buffs:[" + ($buffList -join ",") + "]"   } else { "" }
            $debuffStr   = if ($debuffList.Count -gt 0)  { " Debuffs:{" + ($debuffList -join ",") + "}" } else { "" }
            $blockStr    = if ($c.BlockChance -gt 0)     { " Block:$([int]$c.BlockChance)%/$([int]$c.BlockAmount)%" } else { "" }
            $reviveStr   = if ($null -ne $c.ReviveOnce)  { " [ReviveOnce:$($c.ReviveOnce)%]" } else { "" }
            $ccrStr      = if ($c.CosmicControlRod)      { " [CCR]" }                           else { "" }
            Write-Host ("    {0,-30} HP:{1,12}{2}{3}{4}{5}{6}{7}" -f $cName, ('{0:N0}' -f $c.CurrentHP), $barrierStr, $buffStr, $debuffStr, $blockStr, $reviveStr, $ccrStr) -ForegroundColor DarkGray
        }
        # Show any lockdown passives active against this team's enemies
        if ($State.Lockdowns) {
            $activeLDs = @($State.Lockdowns | Where-Object { $_.Team -eq $team })
            foreach ($ld in $activeLDs) {
                $ldCond  = if ($ld.Condition -ne "always") { " [$($ld.Condition)]" } else { "" }
                $ldUntil = if ($ld.UntilFirstTurn)         { " [until first turn]" } else { "" }
                Write-Host ("    [LOCKDOWN] {0}{1}{2}: opponents cannot gain {3}" -f `
                    $ld.CharName, $ldCond, $ldUntil, ($ld.LockedBuffs -join ", ")) -ForegroundColor Yellow
            }
        }
        # Show spawn block log entries grouped under the relevant team
        $sbl = $State.SpawnBlockLog
        if ($sbl -and $sbl.Count -gt 0) {
            foreach ($bl in @($sbl)) {
                if ($bl -match '^\s+\[SPAWN DARK\]') {
                    # "[SPAWN DARK] SOURCE >> +1 Darkness -> RECIPIENT ..."
                    # Show under the RECIPIENT (victim)'s team
                    $recipName = if ($bl -match '->\s+(\S.*?)\s+\(') { $Matches[1].Trim() } else { $null }
                    if ($recipName -and $State.Chars.Contains($recipName) -and $State.Chars[$recipName].Team -eq $team) {
                        Write-Host $bl -ForegroundColor DarkRed
                    }
                } else {
                    # "[SPAWN BLOCK] SOURCE tried to grant BUFF to RECIPIENT -- blocked by BLOCKER"
                    $parts     = $bl -split ' to '
                    $recipName = if ($parts.Count -ge 2) { ($parts[-1] -split ' --')[0].Trim() } else { $null }
                    if ($recipName -and $State.Chars.Contains($recipName) -and $State.Chars[$recipName].Team -eq $team) {
                        Write-Host $bl -ForegroundColor DarkYellow
                    }
                }
            }
        }
    }
    Write-Host ""

    # Show active BFEs if any were pre-set (rare, but future proofing)
    if ($State.BFEs -and $State.BFEs.Count -gt 0) {
        Write-Host " ACTIVE BFEs:" -ForegroundColor Magenta
        foreach ($bfeName in $State.BFEs.Keys) {
            $bfe = $State.BFEs[$bfeName]
            Write-Host ("  [BFE] $bfeName (set by $($bfe.Source), affects $($bfe.AffectedTeam) team)") -ForegroundColor Magenta
        }
        Write-Host ""
    }

    while ($State.Winner -eq $null -and $State.Turn -lt $State.MaxTurns) {
        $readyActors = @(Advance-ToNextActor -State $State)
        if ($readyActors.Count -eq 0) { break }

        foreach ($actorName in $readyActors) {
            if ($State.Winner -ne $null) { break }
            $actor = $State.Chars[$actorName]
            if ($actor.Dead) { $actor.SpeedBar -= 100.0; continue }

            $actor.SpeedBar -= 100.0
            $State.Turn++
            $State.RecentLog.Clear()

            $selectedAbility = $null
            $selectedTarget  = Get-DefaultTarget -ActorTeam $actor.Team -State $State
            $darknessActed   = $false

            # BFE turn-start effects (Enveloping Darkness: +1 Darkness + flip Immunity)
            if ($State.BFEs.Count -gt 0) {
                Invoke-BFETurnStart -State $State -ActorName $actorName
            }

            # Stun: character skips their turn
            if (Test-IsStunned -Char $actor) {
                Add-SandboxLog -State $State -Message "$actorName is STUNNED -- skips turn"
                # Stun ticks off at EOT below
            } else {
                # Professor Xavier passive: every enemy turn, force them to attack own highest-DMG ally.
                # Xavier must be alive on the opposing team. Takes precedence over Darkness.
                $xavierName = @($State.Chars.Keys | Where-Object {
                    $_ -eq 'PROFESSOR XAVIER' -and
                    -not $State.Chars[$_].Dead -and
                    $State.Chars[$_].Team -ne $actor.Team
                }) | Select-Object -First 1

                # Darkness mind control: character attacks own most-injured ally instead of normal action
                $actorDarkness = Get-DarknessStacks -Char $actor
                # CCR: alive Annihilus with CCR on actor's team blocks all mind control against that team
                $ccrMCBlocker = @($State.Chars.Keys | Where-Object {
                    $State.Chars[$_].Team -eq $actor.Team -and
                    -not $State.Chars[$_].Dead -and
                    $State.Chars[$_].CosmicControlRod
                })[0]
                if ($ccrMCBlocker -and ($xavierName -or $actorDarkness -gt 0)) {
                    Add-SandboxLog -State $State -Message "  [CCR] Mind control on $actorName blocked by $ccrMCBlocker (Cosmic Control Rod)"
                    $xavierName    = $null
                    $actorDarkness = 0
                }
                if ($xavierName) {
                    if ($State.Mode -eq "interactive" -and $actor.Team -eq "attacker") {
                        Show-CombatDisplay -State $State -ActorName $actorName
                        Write-Host "  [!] PROFESSOR XAVIER mind controls $actorName!" -ForegroundColor DarkRed
                        Write-Host "  [Press ENTER to continue]" -ForegroundColor DarkGray
                        Read-Host | Out-Null
                    } elseif ($State.Mode -eq "interactive") {
                        Show-CombatDisplay -State $State -ActorName $actorName
                        Write-Host "  [PROFESSOR XAVIER mind controls opponent: $actorName]" -ForegroundColor DarkRed
                        Start-Sleep -Milliseconds 600
                    }
                    Invoke-XavierMindControl -State $State -ActorName $actorName -XavierName $xavierName
                    $selectedAbility = $null
                    $darknessActed   = $true  # reuse flag to suppress "skips turn" log
                } elseif ($actorDarkness -gt 0) {
                    if ($State.Mode -eq "interactive" -and $actor.Team -eq "attacker") {
                        Show-CombatDisplay -State $State -ActorName $actorName
                        Write-Host "  [!] $actorName has DARKNESS x$actorDarkness -- MIND CONTROLLED (attacks own ally)" -ForegroundColor DarkRed
                        Write-Host "  [Press ENTER to continue]" -ForegroundColor DarkGray
                        Read-Host | Out-Null
                    } elseif ($State.Mode -eq "interactive") {
                        Show-CombatDisplay -State $State -ActorName $actorName
                        Write-Host "  [Opponent $actorName has DARKNESS x$actorDarkness -- MIND CONTROLLED]" -ForegroundColor DarkRed
                        Start-Sleep -Milliseconds 600
                    }
                    $darknessActed = Invoke-DarknessControl -State $State -ActorName $actorName -DarknessStacks $actorDarkness
                    if (-not $darknessActed) {
                        # No ally to attack — Darkness can't fire, let character act normally
                        if ($State.Mode -eq "interactive" -and $actor.Team -eq "attacker") {
                            $choice = Read-SandboxInput -State $State -ActorName $actorName
                            $selectedAbility = $choice.Ability
                            $selectedTarget  = $choice.Target
                        } else {
                            if (Test-IsAbilityBlocked -Char $actor) {
                                $avail = Get-AvailableAbilities -Char $actor
                                $selectedAbility = if ($avail.Contains("basic")) { "basic" } else { $null }
                            } else {
                                $selectedAbility = Select-AIAbility -Char $actor -State $State
                            }
                        }
                    }
                } elseif ($State.Mode -eq "interactive" -and $actor.Team -eq "attacker") {
                    # Player picks ability and target
                    $choice = Read-SandboxInput -State $State -ActorName $actorName
                    $selectedAbility = $choice.Ability
                    $selectedTarget  = $choice.Target
                } else {
                    # AI selects -- Ability Block restricts to Basic only
                    if (Test-IsAbilityBlocked -Char $actor) {
                        $avail = Get-AvailableAbilities -Char $actor
                        $selectedAbility = if ($avail.Contains("basic")) { "basic" } else { $null }
                        if ($State.Mode -eq "auto" -or $State.Mode -eq "interactive") {
                            Add-SandboxLog -State $State -Message "  [$actorName has Ability Block -- forced to Basic]"
                        }
                    } else {
                        $selectedAbility = Select-AIAbility -Char $actor -State $State
                    }
                    if ($State.Mode -eq "interactive") {
                        # Show opponent turn briefly before acting
                        Show-CombatDisplay -State $State -ActorName $actorName
                        Write-Host "  [Opponent turn: $actorName uses $(if ($selectedAbility) { $selectedAbility } else { 'nothing' })]" -ForegroundColor DarkGray
                        Start-Sleep -Milliseconds 600
                    }
                }
            }

            # Execute (skip message already logged by stun check above)
            if ($selectedAbility) {
                Invoke-SandboxAbility -State $State -ActorName $actorName `
                    -AbilityKey $selectedAbility -PrimaryTarget $selectedTarget `
                    -PassivesData $PassivesData
            } elseif (-not (Test-IsStunned -Char $actor) -and -not $darknessActed) {
                Add-SandboxLog -State $State -Message "$actorName skips their turn"
            }

            $State.Winner = Test-WinCondition -State $State
            if ($State.Winner) { break }

            # Assist Now: alive teammates with on_ally_turn assist_now passives fire their basic
            # This fires AFTER the main action (including when actor was mind-controlled or stunned).
            # Odin: fires Basic on every ally turn → sets All-Father's Fury BFE.
            $assistants = Get-AssistNowAssistants -State $State -TurnOwnerName $actorName -PassivesData $PassivesData
            foreach ($ast in $assistants) {
                if ($State.Winner) { break }
                Invoke-AssistNow -State $State -AssistantName $ast -PrimaryTarget $selectedTarget -PassivesData $PassivesData
                $State.Winner = Test-WinCondition -State $State
            }

            # Track turns acted (used for timed block windows and other N-turn expiry mechanics)
            if (-not (Test-IsStunned -Char $actor)) {
                $actor.TurnsActed++
                # Expire block windows for all chars whose source just hit their turn threshold
                foreach ($bwCharName in @($State.Chars.Keys)) {
                    $bwChar = $State.Chars[$bwCharName]
                    if ($bwChar.BlockWindows.Count -eq 0) { continue }
                    $expired = @($bwChar.BlockWindows | Where-Object { $_.Source -eq $actorName -and $actor.TurnsActed -ge $_.ExpiresAfterTurns })
                    foreach ($w in $expired) {
                        $bwChar.BlockChance = $w.OrigBC
                        $bwChar.BlockAmount = $w.OrigBA
                        $bwChar.BlockWindows.Remove($w) | Out-Null
                        Add-SandboxLog -State $State -Message "  [BLOCK WINDOW EXPIRED] $bwCharName block window (source: $actorName, $($actor.TurnsActed) turns completed)"
                    }
                }
            }

            # First action: expire this character's protection windows on allies
            # Stunned turns don't count — protection window expires only on actual action
            if (-not $actor.HasActed -and -not (Test-IsStunned -Char $actor)) {
                $actor.HasActed = $true
                $expiredAny = $false
                foreach ($allyName in @($State.Chars.Keys)) {
                    $ally = $State.Chars[$allyName]
                    if ($ally.Team -ne $actor.Team) { continue }
                    if (-not $ally.Contains('ProtectionWindows')) { continue }
                    $toRemove = @($ally.ProtectionWindows | Where-Object { $_.Source -eq $actorName })
                    foreach ($pw in $toRemove) {
                        $ally.ProtectionWindows.Remove($pw) | Out-Null
                        $expiredAny = $true
                    }
                }
                if ($expiredAny) {
                    Add-SandboxLog -State $State -Message "$actorName acted -- protection window expired"
                }
            }

            $State.Winner = Test-WinCondition -State $State
            if ($State.Winner) { break }

            # On-turn passive triggers (heal, speed reduction, etc.)
            if (-not (Test-IsStunned -Char $actor) -and $selectedAbility -ne $null) {
                Invoke-PassiveTriggers -State $State -ActorName $actorName -When "on_turn"
            }
            # Knull special: heal 5% MaxHP per enemy with Darkness on his own turn
            if ($actorName -eq 'KNULL' -and -not (Test-IsStunned -Char $actor)) {
                Invoke-KnullDarknessHeal -State $State -KnullName $actorName
            }

            # BFE turn-end effects (All-Father's Fury: Odin counter; Enveloping Darkness: +1 Slow)
            if ($State.BFEs.Count -gt 0 -and -not (Test-IsStunned -Char $actor)) {
                Invoke-BFETurnEnd -State $State -ActorName $actorName -PassivesData $PassivesData
                # Re-check win condition — Odin's BFE counter may have killed an enemy
                $State.Winner = Test-WinCondition -State $State
                if ($State.Winner) { break }
            }

            # Cosmic Control Rod counter — fires on every enemy turn (regardless of BFEs)
            Invoke-CCRCounter -State $State -EnemyActorName $actorName -PassivesData $PassivesData
            $State.Winner = Test-WinCondition -State $State
            if ($State.Winner) { break }

            # EOT: +1 energy, tick buffs
            $actor.Energy++
            Tick-Buffs -Char $actor

            # Opponent turn in interactive mode: show result then wait
            if ($State.Mode -eq "interactive" -and $actor.Team -eq "defender" -and $State.Winner -eq $null) {
                Show-CombatDisplay -State $State -ActorName $actorName
                Write-Host "  [Press ENTER to continue]" -ForegroundColor DarkGray
                Read-Host | Out-Null
            }
        }
    }

    if ($State.Winner -eq $null) { $State.Winner = "timeout" }
    Show-CombatSummary -State $State
}

Export-ModuleMember -Function Initialize-CombatState, Start-Sandbox
