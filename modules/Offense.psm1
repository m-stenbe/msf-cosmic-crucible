# Offense.psm1 -- Offense team builder for Cosmic Crucible

function Score-OffenseCharacter {
    param([object]$Char, [int]$OpponentMaxSpeed, [array]$RoomBonuses)
    $speed  = [int]$Char.SPEED
    $power  = [int]($Char.POWER  -replace ',','')
    $hp     = [int]($Char.HEALTH -replace ',','')
    $damage = [int]($Char.DAMAGE -replace ',','')

    $speedEdge   = [math]::Max(0, $speed - $OpponentMaxSpeed)
    $speedScore  = $speedEdge * 300
    $powerScore  = $power  / 50000
    $damageScore = $damage / 5000
    $hpScore     = $hp     / 100000
    $bonusScore  = $RoomBonuses.Count * 200

    [math]::Round($speedScore + $powerScore + $damageScore + $hpScore + $bonusScore, 1)
}

function Group-IntoTeams {
    param(
        [array]$Candidates,
        [int]$NumTeams  = 3,
        [int]$TeamSize  = 5
    )
    $used  = [System.Collections.Generic.HashSet[string]]::new()
    $teams = @()

    for ($t = 0; $t -lt $NumTeams; $t++) {
        $available = @($Candidates | Where-Object { -not $used.Contains($_.Char.CHARACTERS) })
        if ($available.Count -lt $TeamSize) { break }

        $anchor       = $available[0]
        $anchorTraits = @($anchor.Traits)
        $team         = [System.Collections.Generic.List[object]]::new()
        $team.Add($anchor)

        $rest = @($available | Where-Object { $_.Char.CHARACTERS -ne $anchor.Char.CHARACTERS })

        $synScored = $rest | ForEach-Object {
            $cand    = $_
            $overlap = @($cand.Traits | Where-Object { $_ -in $anchorTraits }).Count
            [PSCustomObject]@{ Cand = $cand; Syn = $overlap }
        } | Sort-Object -Property @{E='Syn';D=$true},@{E={$_.Cand.Score};D=$true}

        foreach ($item in $synScored) {
            if ($team.Count -ge $TeamSize) { break }
            $team.Add($item.Cand)
        }

        if ($team.Count -lt $TeamSize) {
            $alreadyIn = $team | ForEach-Object { $_.Char.CHARACTERS }
            foreach ($p in @($available | Where-Object { $_.Char.CHARACTERS -notin $alreadyIn })) {
                if ($team.Count -ge $TeamSize) { break }
                $team.Add($p)
            }
        }

        $teamChars = $team | ForEach-Object { $_.Char.CHARACTERS }
        $used.UnionWith([string[]]@($teamChars))
        $teams += , @($team)
    }
    return $teams
}

function Get-OffenseSuggestions {
    param(
        [int]$Room,
        [string]$Tier,               # roster suggestion tier (3d when MyTeam blank)
        [array]$ResolvedOpponents,   # pre-resolved opponent char objects (with ._Tier)
        [array]$MyTeamChars  = @(),  # pre-resolved your team (empty = suggest from roster)
        [string[]]$LockedDefense,
        [string]$Goal,
        [array]$FullRoster,
        [hashtable]$TraitIndex,
        [object]$RoomRules,
        [string]$UserInput = "",
        [switch]$PassThru            # if set, returns top team char names to the pipeline
    )

    $opponentChars = @($ResolvedOpponents)
    if ($opponentChars.Count -eq 0) {
        Write-Host "ERROR: No opponent characters resolved." -ForegroundColor Red
        return
    }

    # -- Normalize locked list -----------------------------------------------
    $lockedUpper = @($LockedDefense | Where-Object { $_ } | ForEach-Object { $_.Trim().ToUpper() } | Where-Object { $_ -ne '...' -and $_ -ne '' })

    # -- Speed analysis -------------------------------------------------------
    $speeds   = @($opponentChars | ForEach-Object { [int]$_.SPEED })
    $maxSpeed = ($speeds | Measure-Object -Maximum).Maximum
    $minSpeed = ($speeds | Measure-Object -Minimum).Minimum
    $avgSpeed = [math]::Round(($speeds | Measure-Object -Average).Average, 1)
    $fastestOpp = @($opponentChars | Where-Object { [int]$_.SPEED -eq $maxSpeed })[0]

    # -- Available roster (exclude locked defense) ----------------------------
    $available = @($FullRoster | Where-Object { $_.CHARACTERS -notin $lockedUpper })

    # Apply room eligibility filter
    if ($RoomRules -and $RoomRules.rules -and @($RoomRules.rules).Count -gt 0) {
        $available = @($available | Where-Object {
            $char   = $_
            $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($char.CHARACTERS)) { $TraitIndex[$char.CHARACTERS] } else { @() }
            $ok = $true
            foreach ($req in @($RoomRules.rules | Where-Object { $_.type -eq "trait_required" })) {
                if ($req.value -notin $traits) { $ok = $false; break }
            }
            foreach ($exc in @($RoomRules.rules | Where-Object { $_.type -eq "trait_excluded" })) {
                if ($exc.value -in $traits) { $ok = $false; break }
            }
            $ok
        })
    }

    # -- Score candidates -----------------------------------------------------
    $scored = @($available | ForEach-Object {
        $char    = $_
        $base    = if ($TraitIndex -and $TraitIndex.ContainsKey($char.CHARACTERS)) { @($TraitIndex[$char.CHARACTERS]) } else { @() }
        # Apply trait grants (Room 5/6 expand traits across factions)
        $traits  = if ($RoomRules) { @(Resolve-TraitGrants -Traits $base -RoomRules $RoomRules) } else { $base }
        $bonuses = @()
        if ($RoomRules -and $RoomRules.rules) {
            $bonuses = @($RoomRules.rules | Where-Object { $_.type -eq "trait_bonus" -and $_.value -in $traits })
        }
        [PSCustomObject]@{
            Char    = $char
            Score   = Score-OffenseCharacter -Char $char -OpponentMaxSpeed $maxSpeed -RoomBonuses $bonuses
            Traits  = $traits
            Bonuses = $bonuses
            Speed   = [int]$char.SPEED
        }
    } | Sort-Object -Property Score -Descending)

    # -- Build teams ----------------------------------------------------------
    $teams = Group-IntoTeams -Candidates $scored -NumTeams 3 -TeamSize 5

    # -- Load kit mechanics (via SpeedMechanics module) -----------------------
    $kitData = $null
    if (Get-Command Get-KitMechanics -ErrorAction SilentlyContinue) {
        $kitData = Get-KitMechanics
    } else {
        $kitPath = Join-Path $PSScriptRoot "..\data\kit-mechanics.json"
        if (Test-Path $kitPath) {
            try { $kitData = (Get-Content $kitPath -Raw -Encoding UTF8 | ConvertFrom-Json).characters } catch {}
        }
    }

    # -- Load passives for Layer 6 analysis -----------------------------------
    $passivesData = $null
    if (Get-Command Get-PassivesData -ErrorAction SilentlyContinue) {
        $passivesData = Get-PassivesData
    }

    # =========================================================================
    # OUTPUT
    # =========================================================================
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host "  COSMIC CRUCIBLE -- OFFENSE BUILDER" -ForegroundColor Cyan
    Write-Host ("  Room {0}  |  Tier: {1}  |  Goal: {2}" -f $Room, $Tier, $Goal) -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan

    # -- User notes -----------------------------------------------------------
    if ($UserInput) {
        Write-Host ""
        Write-Host "  PLAYER NOTES" -ForegroundColor Magenta
        Write-Host "  -------------------------------------------------------------" -ForegroundColor DarkGray
        Write-Host "  $UserInput" -ForegroundColor White
    }

    # -- Opponent breakdown ---------------------------------------------------
    Write-Host ""
    Write-Host "  OPPONENT TEAM" -ForegroundColor Yellow
    Write-Host "  -------------------------------------------------------------" -ForegroundColor DarkGray
    $oppSorted = @($opponentChars | Sort-Object -Property @{Expression={[int]$_.SPEED}; Descending=$true})
    foreach ($c in $oppSorted) {
        $spd    = [int]$c.SPEED
        $threat = if ($spd -ge 135) { "EXTREME" } elseif ($spd -ge 125) { "HIGH" } elseif ($spd -ge 115) { "MEDIUM" } else { "LOW" }
        $col    = if ($threat -eq "EXTREME") { "Red" } elseif ($threat -eq "HIGH") { "Yellow" } else { "White" }
        $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($c.CHARACTERS)) { ($TraitIndex[$c.CHARACTERS] -join ", ") } else { "(no trait data)" }
        Write-Host ("  {0,-35} SPD {1,3}  [{2,-7}]  {3}" -f $c.CHARACTERS, $spd, $threat, $traits) -ForegroundColor $col
    }
    Write-Host ("  Speed band: {0}-{1}  Avg: {2}  Fastest: {3}" -f $minSpeed, $maxSpeed, $avgSpeed, $fastestOpp.CHARACTERS) -ForegroundColor DarkGray

    # -- Speed nuke check -----------------------------------------------------
    Write-Host ""
    $nukeChars = @($scored | Where-Object { $_.Speed -gt $maxSpeed } | Select-Object -First 10)
    if ($nukeChars.Count -ge 5) {
        Write-Host ("  SPEED NUKE VIABLE -- {0} available characters beat opponent max SPD {1}" -f $nukeChars.Count, $maxSpeed) -ForegroundColor Green
    } elseif ($nukeChars.Count -gt 0) {
        Write-Host ("  PARTIAL SPEED EDGE -- only {0} available characters beat SPD {1}" -f $nukeChars.Count, $maxSpeed) -ForegroundColor Yellow
    } else {
        Write-Host ("  WARNING: No available characters beat opponent max SPD {0}" -f $maxSpeed) -ForegroundColor Red
    }

    if ($lockedUpper.Count -gt 0) {
        Write-Host ("  Defense-locked ({0} characters excluded): {1}" -f $lockedUpper.Count, ($lockedUpper -join ", ")) -ForegroundColor DarkGray
    }

    # -- Room rules -----------------------------------------------------------
    Write-Host ""
    if ($RoomRules -and $RoomRules.rules -and @($RoomRules.rules).Count -gt 0) {
        Write-Host ("  ROOM {0} RULES" -f $Room) -ForegroundColor Cyan
        foreach ($rule in $RoomRules.rules) {
            $desc = if ($rule.description) { " -- $($rule.description)" } else { "" }
            if ($rule.type -eq "war_mode") {
                Write-Host ("  ! [WAR MODE]{0}" -f $desc) -ForegroundColor Red
                Write-Host "  ! Check character_abilities.md for War-gated kit branches on ALL 10 characters (both teams)." -ForegroundColor Red
            } else {
                Write-Host ("  [{0}] {1}{2}" -f $rule.type, $rule.value, $desc) -ForegroundColor White
            }
        }
    } else {
        Write-Host ("  Room {0} rules: not configured (room-rules.json has empty rules)." -f $Room) -ForegroundColor Yellow
        Write-Host "  Edit data\room-rules.json each season for accurate eligibility filtering." -ForegroundColor DarkGray
    }

    if ($MyTeamChars.Count -gt 0) {
        # =====================================================================
        # MY TEAM ANALYSIS MODE — specific team provided, show matchup
        # =====================================================================
        Write-Host ""
        Write-Host "  YOUR TEAM" -ForegroundColor Green
        Write-Host "  -------------------------------------------------------------" -ForegroundColor DarkGray
        # Resolve spawn speed boosts for display (Layer 3/5)
        $mySpeedBoosts = Resolve-SpawnSpeedBoosts -TeamChars $MyTeamChars -PassivesData $passivesData -TraitIndex $TraitIndex -OpponentChars $opponentChars -KitData $kitData
        $myTeamSorted = @($MyTeamChars | Sort-Object -Property @{
            Expression = {
                $nm = $_.CHARACTERS
                if ($mySpeedBoosts.ContainsKey($nm)) { $mySpeedBoosts[$nm].EffSPD } else { [int]$_.SPEED }
            }; Descending=$true})
        foreach ($c in $myTeamSorted) {
            $baseSPD = [int]$c.SPEED
            $boost   = if ($mySpeedBoosts.ContainsKey($c.CHARACTERS)) { $mySpeedBoosts[$c.CHARACTERS] } else { $null }
            $effSPD  = if ($boost) { $boost.EffSPD } else { $baseSPD }
            $spdEdge = $effSPD - $maxSpeed
            $edgeStr = if ($spdEdge -gt 0) { "+$spdEdge vs opp" } elseif ($spdEdge -eq 0) { "ties opp" } else { "$spdEdge vs opp" }
            $tierLbl = if ($c._Tier) { "[$($c._Tier)]" } else { "" }
            $traits  = if ($TraitIndex -and $TraitIndex.ContainsKey($c.CHARACTERS)) { ($TraitIndex[$c.CHARACTERS] -join ", ") } else { "" }
            $col     = if ($spdEdge -gt 0) { "Green" } elseif ($spdEdge -eq 0) { "Yellow" } else { "White" }
            $spdDisp = if ($boost) { "$effSPD [base $baseSPD, $($boost.BoostNote)]" } else { "$effSPD" }
            Write-Host ("  {0,-35} SPD {1,-30}  ({2,12})  {3,-4}  {4}" -f $c.CHARACTERS, $spdDisp, $edgeStr, $tierLbl, $traits) -ForegroundColor $col
        }
        $myEffSpds    = @($MyTeamChars | ForEach-Object {
            $nm = $_.CHARACTERS
            if ($mySpeedBoosts.ContainsKey($nm)) { $mySpeedBoosts[$nm].EffSPD } else { [int]$_.SPEED }
        })
        $myMinSpd     = ($myEffSpds | Measure-Object -Minimum).Minimum
        $myMaxSpd     = ($myEffSpds | Measure-Object -Maximum).Maximum
        $beatOppCount = ($myEffSpds | Where-Object { $_ -gt $maxSpeed }).Count
        $nukeNote     = if ($beatOppCount -ge 4) { "Speed nuke likely ($beatOppCount/5 go first)" } `
                        elseif ($beatOppCount -ge 2) { "Partial speed edge ($beatOppCount/5 go first)" } `
                        else { "No speed advantage -- needs control or sustain" }
        Write-Host ("  SPD band {0}-{1} | {2}" -f $myMinSpd, $myMaxSpd, $nukeNote) -ForegroundColor DarkGray

        # Layer 6 passive adjustments
        if (Get-Command Show-PassiveAdjustedStats -ErrorAction SilentlyContinue) {
            Show-PassiveAdjustedStats -MyTeamChars $MyTeamChars -OpponentChars $opponentChars -PassivesData $passivesData -TraitIndex $TraitIndex
        }

        # Layer 7 damage threshold analysis
        if (Get-Command Invoke-LayerSevenAnalysis -ErrorAction SilentlyContinue) {
            $abilityData = Load-AbilityData
            if ($abilityData) {
                $atkStats = @($MyTeamChars | ForEach-Object {
                    Resolve-EffectiveStats -Char $_ -AllAllies $MyTeamChars -PassivesData $passivesData -TraitIndex $TraitIndex
                })
                $defStats = @($opponentChars | ForEach-Object {
                    Resolve-EffectiveStats -Char $_ -AllAllies $opponentChars -PassivesData $passivesData -TraitIndex $TraitIndex
                })
                $l7 = Invoke-LayerSevenAnalysis -AttackerStats $atkStats -DefenderStats $defStats -AbilityData $abilityData
                Show-LayerSevenReport -Analysis $l7
            }
        }

        # Layer 8 — Combat Flow
        if (Get-Command Show-LayerEightReport -ErrorAction SilentlyContinue) {
            Show-LayerEightReport `
                -MyTeamChars   $MyTeamChars `
                -OpponentChars $opponentChars `
                -PassivesData  $passivesData `
                -TraitIndex    $TraitIndex `
                -AbilityData   $abilityData `
                -KitData       $kitData `
                -UserInput     $UserInput
        }

    } else {
        # =====================================================================
        # SUGGESTION MODE — no team specified, suggest from roster (3d baseline)
        # =====================================================================
        Write-Host ""
        Write-Host "  RECOMMENDED OFFENSE TEAMS" -ForegroundColor Cyan
        Write-Host ("  (roster at {0}; ranked by speed edge then power)" -f $Tier) -ForegroundColor DarkGray

        if ($teams.Count -eq 0) {
            Write-Host "  Not enough eligible characters to form a full team." -ForegroundColor Red
            return
        }

        $teamNum = 1
        foreach ($team in $teams) {
            $teamSpeeds   = @($team | ForEach-Object { $_.Speed })
            $teamMinSpd   = ($teamSpeeds | Measure-Object -Minimum).Minimum
            $teamMaxSpd   = ($teamSpeeds | Measure-Object -Maximum).Maximum
            $beatOppCount = @($team | Where-Object { $_.Speed -gt $maxSpeed }).Count

            $allTraits    = @($team | ForEach-Object { $_.Traits } | ForEach-Object { $_ })
            $sharedTraits = @($allTraits | Group-Object | Where-Object { $_.Count -ge 2 } | Sort-Object Count -Descending | Select-Object -First 5)
            $synergyStr   = if ($sharedTraits.Count -gt 0) { ($sharedTraits | ForEach-Object { $_.Name }) -join ", " } else { "mixed" }

            Write-Host ""
            Write-Host ("  -- Team {0} -------------------------------------------------------" -f $teamNum) -ForegroundColor White

            $membersSorted = @($team | Sort-Object -Property @{Expression={$_.Speed}; Descending=$true})
            foreach ($member in $membersSorted) {
                $c         = $member.Char
                $spdEdge   = $member.Speed - $maxSpeed
                $edgeStr   = if ($spdEdge -gt 0) { "+$spdEdge vs opp" } elseif ($spdEdge -eq 0) { "ties opp" } else { "$spdEdge vs opp" }
                $bonStr    = if ($member.Bonuses.Count -gt 0) { " *BONUS*" } else { "" }
                $traitStr  = if ($member.Traits.Count -gt 0) { "[" + ($member.Traits -join ",") + "]" } else { "" }
                $col       = if ($spdEdge -gt 0) { "Green" } elseif ($spdEdge -eq 0) { "Yellow" } else { "White" }
                Write-Host ("  {0,-35} SPD {1,3}  ({2,12})  Sc:{3,7}  {4}{5}" -f $c.CHARACTERS, $member.Speed, $edgeStr, $member.Score, $traitStr, $bonStr) -ForegroundColor $col
            }

            $nukeNote = if ($beatOppCount -ge 4) { "Speed nuke likely ($beatOppCount/5 go first)" } `
                        elseif ($beatOppCount -ge 2) { "Partial speed edge ($beatOppCount/5 go first)" } `
                        else { "No speed advantage -- needs control or sustain" }
            Write-Host ("  SPD band {0}-{1} | {2} | Synergy: {3}" -f $teamMinSpd, $teamMaxSpd, $nukeNote, $synergyStr) -ForegroundColor DarkGray

            $teamNum++
        }

        # -- Top speed list ---------------------------------------------------
        Write-Host ""
        Write-Host ("  TOP SPEED CHARACTERS available (SPD > {0})" -f $maxSpeed) -ForegroundColor Cyan
        $topSpeed = @($scored | Where-Object { $_.Speed -gt $maxSpeed } | Select-Object -First 15)
        if ($topSpeed.Count -eq 0) {
            Write-Host ("  None in available roster beat opponent max speed ({0})." -f $maxSpeed) -ForegroundColor Red
        } else {
            foreach ($s in $topSpeed) {
                $trStr = if ($s.Traits.Count -gt 0) { "[" + ($s.Traits -join ",") + "]" } else { "" }
                Write-Host ("  {0,-35} SPD {1,3}  PWR {2,10}  {3}" -f $s.Char.CHARACTERS, $s.Speed, $s.Char.POWER, $trStr) -ForegroundColor Green
            }
        }
    }

    # -- VP tips --------------------------------------------------------------
    Write-Host ""
    Write-Host "  VP OPTIMIZATION NOTES" -ForegroundColor Cyan
    Write-Host "  -------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  * Clear in 1 attack: lead with your fastest team (highest avg SPD)" -ForegroundColor White
    Write-Host "  * Fewer turns = more VP: speed nuke teams maximize VP if they one-shot" -ForegroundColor White
    Write-Host "  * More HP remaining = more VP: go first, eliminate threats before they act" -ForegroundColor White

    # -- Speed mechanic conflict report ---------------------------------------
    if (Get-Command Resolve-SpeedConflicts -ErrorAction SilentlyContinue) {
        $atkNames = @()
        if ($MyTeamChars.Count -gt 0) {
            $atkNames = @($MyTeamChars | ForEach-Object { $_.CHARACTERS })
        }
        $defNames  = @($opponentChars | ForEach-Object { $_.CHARACTERS })
        $spdIndex  = @{}
        foreach ($c in $opponentChars) { $spdIndex[$c.CHARACTERS] = [int]$c.SPEED }
        if ($MyTeamChars.Count -gt 0) {
            foreach ($c in $MyTeamChars) { $spdIndex[$c.CHARACTERS] = [int]$c.SPEED }
        }
        $conflicts = Resolve-SpeedConflicts -AttackerNames $atkNames -DefenderNames $defNames -KitData $kitData
        Show-SpeedConflictReport -ConflictReport $conflicts -SpeedIndex $spdIndex
    }
    Write-Host ""

    # Return top team names to pipeline when called from multioffense
    if ($PassThru -and $teams.Count -gt 0) {
        $topTeamNames = @($teams[0] | ForEach-Object { $_.Char.CHARACTERS })
        return [PSCustomObject]@{ TopTeam = $topTeamNames }
    }
}

function Test-PassiveCondition {
    # Returns $true if a condition string is satisfied by the given team trait data.
    # Handles: N_or_more_TRAIT_allies, N_or_more_TRAIT1_or_TRAIT2_allies, crucible.
    param([string]$Condition, [hashtable]$TraitIndex, [array]$TeamChars)
    if (-not $Condition) { return $true }
    $c = $Condition.ToLower()
    if ($c -match '\bcrucible\b' -and $c -notmatch '\d+_or_more') { return $true }

    # Strip trailing _AND_crucible — crucible is always true, just check the rest
    $c = $c -replace '_and_crucible$', '' -replace '_and_crucible\b', ''

    # Pattern: "N_or_more_TRAIT1_or_TRAIT2_allies" — multi-trait OR union
    if ($c -match '(\d+)_or_more_(.+?)_allies') {
        $needed    = [int]$Matches[1]
        $traitPart = $Matches[2]  # e.g. "hfc_or_accursed", "accursed", "hellfire_club"
        # Split on _or_ to get individual trait tokens, then normalise
        $traitTokens = $traitPart -split '_or_' | ForEach-Object { $_ -replace '_', '' }

        $count = 0
        foreach ($char in $TeamChars) {
            $charTraits = if ($TraitIndex -and $TraitIndex.ContainsKey($char.CHARACTERS)) {
                $TraitIndex[$char.CHARACTERS] | ForEach-Object { $_.ToLower() -replace '[^a-z]', '' }
            } else { @() }
            $hasMatch = $false
            foreach ($tok in $traitTokens) {
                if ($charTraits | Where-Object { $_ -eq $tok -or $_.Contains($tok) }) { $hasMatch = $true; break }
            }
            if ($hasMatch) { $count++ }
        }
        # "allies" = others on the team, not the passive holder itself → subtract 1
        return ($count - 1) -ge $needed
    }
    return $null  # unknown condition — cannot evaluate
}

function Resolve-SpawnSpeedBoosts {
    # Returns a hashtable: charName -> @{ BaseSPD=int; EffSPD=int; BoostNote=string; Blocked=bool; BlockedBy=string }
    # Checks self AND allies for spawn_stat_boost passives that apply to each character.
    # Also checks opponent KitData for blocks_speed_stat_increase mechanics that negate the boost.
    # E.g. NT's permanent passive blocks Franklin's +50% stat boost — it is NOT a buff, so
    # blocks_speed_up_buff alone is insufficient. The blocks_speed_stat_increase entry on NT handles this.
    param(
        [array]$TeamChars,
        [object]$PassivesData,
        [hashtable]$TraitIndex,
        [array]$OpponentChars = @(),
        [array]$KitData       = @()   # kit-mechanics.json .characters array
    )
    $boosts = @{}
    if (-not $PassivesData -or -not $PassivesData.characters) { return $boosts }

    # Pre-compute which opponent characters have a blocks_speed_stat_increase mechanic whose
    # condition is met given the opponent team composition and the Crucible game mode.
    $activeStatBlockers = @()
    if ($KitData -and $OpponentChars.Count -gt 0) {
        foreach ($opp in $OpponentChars) {
            $oppName  = $opp.CHARACTERS
            $kitEntry = @($KitData | Where-Object { $_.character -eq $oppName })[0]
            if (-not $kitEntry) { continue }
            $blockerMechanics = @($kitEntry.mechanics | Where-Object { $_.type -eq "blocks_speed_stat_increase" })
            foreach ($bm in $blockerMechanics) {
                # Check game mode — we are always in Crucible
                if ($bm.game_mode_restriction -and $bm.game_mode_restriction -notmatch "crucible") { continue }
                # Evaluate condition
                $condMet = $true
                if ($bm.condition -and $bm.condition -ne "") {
                    # "3+ Daring Warrior allies AND crucible_or_battleworld"
                    if ($bm.condition -match "(\d+)\+\s*Daring Warrior allies") {
                        $needed = [int]$Matches[1]
                        $dwCount = ($OpponentChars | Where-Object {
                            $_.CHARACTERS -ne $oppName -and
                            $TraitIndex -and $TraitIndex.ContainsKey($_.CHARACTERS) -and
                            ($TraitIndex[$_.CHARACTERS] | Where-Object { $_ -imatch "DaringWarrior" })
                        }).Count
                        if ($dwCount -lt $needed) { $condMet = $false }
                    }
                }
                if ($condMet) {
                    $activeStatBlockers += $oppName
                    break
                }
            }
        }
    }

    foreach ($char in $TeamChars) {
        $charName   = $char.CHARACTERS
        $baseSPD    = [int]$char.SPEED
        $charTraits = if ($TraitIndex -and $TraitIndex.ContainsKey($charName)) { @($TraitIndex[$charName]) } else { @() }
        $bestPct    = 0.0

        # Check every team member as a potential source of a speed boost for this char
        foreach ($source in $TeamChars) {
            $srcName  = $source.CHARACTERS
            $srcEntry = @($PassivesData.characters | Where-Object { $_.character -eq $srcName })[0]
            if (-not $srcEntry) { continue }

            $speedPassives = @($srcEntry.passives | Where-Object { $_.type -eq "spawn_stat_boost" -and $null -ne $_.speed_pct })
            foreach ($p in $speedPassives) {
                # scope "self" only applies to the source character itself
                if ($p.scope -eq "self" -and $srcName -ne $charName) { continue }
                # trait_required: recipient must have that trait
                if ($p.trait_required -and -not ($charTraits | Where-Object { $_ -imatch [regex]::Escape($p.trait_required) })) { continue }

                $condMet = if ($null -eq $p.condition -or $p.condition -eq "") {
                    $true
                } else {
                    Test-PassiveCondition -Condition $p.condition -TraitIndex $TraitIndex -TeamChars $TeamChars
                }
                if ($condMet -eq $true) {
                    $pct = [double]$p.speed_pct
                    if ($pct -gt $bestPct) { $bestPct = $pct }
                }
            }
        }

        if ($bestPct -gt 0) {
            if ($activeStatBlockers.Count -gt 0) {
                # Boost exists but is blocked by opponent passive stat increase prevention
                $blockerList = $activeStatBlockers -join ", "
                $boosts[$charName] = @{
                    BaseSPD   = $baseSPD
                    EffSPD    = $baseSPD   # boost does NOT apply
                    BoostNote = "+$([int]($bestPct * 100))% Speed BLOCKED by $blockerList (passive stat increase, not a buff)"
                    Blocked   = $true
                    BlockedBy = $blockerList
                }
            } else {
                $effSPD = [int]($baseSPD * (1 + $bestPct))
                $boosts[$charName] = @{
                    BaseSPD   = $baseSPD
                    EffSPD    = $effSPD
                    BoostNote = "+$([int]($bestPct * 100))% Speed"
                    Blocked   = $false
                    BlockedBy = ""
                }
            }
        }
    }
    return $boosts
}

function Show-LayerEightReport {
    param(
        [array]$MyTeamChars,
        [array]$OpponentChars,
        [object]$PassivesData,
        [hashtable]$TraitIndex,
        [object]$AbilityData,
        [array]$KitData       = @(),
        [string]$UserInput = ""
    )

    Write-Host ""
    Write-Host "  LAYER 8 -- COMBAT FLOW" -ForegroundColor Cyan
    Write-Host ("  " + ("=" * 61)) -ForegroundColor DarkGray

    # --- Resolve pre-first-turn speed boosts (Franklin, Mephisto, etc.) ---
    $speedBoosts = Resolve-SpawnSpeedBoosts -TeamChars $MyTeamChars -PassivesData $PassivesData -TraitIndex $TraitIndex -OpponentChars $OpponentChars -KitData $KitData

    # --- Speed-ordered turn sequence ---
    $allChars = @()
    foreach ($c in $MyTeamChars) {
        $boost  = if ($speedBoosts.ContainsKey($c.CHARACTERS)) { $speedBoosts[$c.CHARACTERS] } else { $null }
        $effSPD = if ($boost) { $boost.EffSPD } else { [int]$c.SPEED }
        $note   = if ($boost) { $boost.BoostNote } else { "" }
        $allChars += [PSCustomObject]@{ Name=$c.CHARACTERS; Speed=$effSPD; BaseSPD=[int]$c.SPEED; Note=$note; Side="ATK" }
    }
    foreach ($c in $OpponentChars) {
        $allChars += [PSCustomObject]@{ Name=$c.CHARACTERS; Speed=[int]$c.SPEED; BaseSPD=[int]$c.SPEED; Note=""; Side="OPP" }
    }
    $turnOrder = @($allChars | Sort-Object -Property Speed -Descending)

    Write-Host ""
    Write-Host "  Turn 1 speed order:" -ForegroundColor White
    foreach ($t in $turnOrder) {
        $label   = if ($t.Side -eq "ATK") { "[ATK]" } else { "[OPP]" }
        $col     = if ($t.Side -eq "ATK") { "Green" } else { "Yellow" }
        $spdStr  = if ($t.Note) { "$($t.Speed) [base $($t.BaseSPD), $($t.Note)]" } else { "$($t.Speed)" }
        Write-Host ("    {0} {1,-35} SPD {2}" -f $label, $t.Name, $spdStr) -ForegroundColor $col
    }

    # --- Attacker condition audit ---
    $oppTraits = [System.Collections.Generic.HashSet[string]]::new()
    foreach ($c in $OpponentChars) {
        $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($c.CHARACTERS)) { $TraitIndex[$c.CHARACTERS] } else { @() }
        foreach ($tr in $traits) { $oppTraits.Add($tr.ToUpper()) | Out-Null }
    }

    $oppRoles = @($OpponentChars | ForEach-Object {
        if ($TraitIndex -and $TraitIndex.ContainsKey($_.CHARACTERS)) { $TraitIndex[$_.CHARACTERS] } else { @() }
    } | ForEach-Object { $_ } | Where-Object { $_ -imatch 'Protector|Controller|Support|Blaster|Brawler' } | Select-Object -Unique)

    if ($PassivesData -and $PassivesData.characters) {
        $hasConditionPassives = $false
        foreach ($atk in $MyTeamChars) {
            $charEntry = @($PassivesData.characters | Where-Object { $_.character -eq $atk.CHARACTERS })[0]
            if (-not $charEntry) { continue }

            $condPassives = @($charEntry.passives | Where-Object { $_.condition -and $_.condition -ne 'null' })
            if ($condPassives.Count -eq 0) { continue }

            if (-not $hasConditionPassives) {
                Write-Host ""
                Write-Host "  Condition-dependent passives:" -ForegroundColor White
                $hasConditionPassives = $true
            }

            foreach ($p in $condPassives) {
                $met = Test-PassiveCondition -Condition $p.condition -TraitIndex $TraitIndex -TeamChars $MyTeamChars
                $metStr = if ($met -eq $true) { "ACTIVE" } elseif ($met -eq $false) { "INACTIVE" } else { "UNKNOWN" }
                $col    = if ($met -eq $true) { "Green" } elseif ($met -eq $false) { "Red" } else { "Yellow" }
                Write-Host ("    {0} — {1}" -f $atk.CHARACTERS, $p.passive_name) -ForegroundColor $col
                Write-Host ("      Condition: {0} [{1}]" -f $p.condition, $metStr) -ForegroundColor $col
                Write-Host ("      Effect: {0}" -f $p.value) -ForegroundColor DarkGray

                # Cliff warning: how many losses break the condition?
                if ($p.condition -match '(\d+)_or_more_(\w+)_allies') {
                    $needed = [int]$Matches[1]
                    $trait  = $Matches[2].ToUpper()
                    $traitCount = 0
                    foreach ($c in $MyTeamChars) {
                        $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($c.CHARACTERS)) { $TraitIndex[$c.CHARACTERS] } else { @() }
                        if ($trait -in ($traits | ForEach-Object { $_.ToUpper() })) { $traitCount++ }
                    }
                    $allies   = $traitCount - 1   # allies of the passive holder
                    $canLose  = $allies - $needed
                    if ($canLose -le 0) {
                        Write-Host ("      ! Condition breaks immediately if any {0} ally dies." -f $trait) -ForegroundColor Red
                    } elseif ($canLose -eq 1) {
                        Write-Host ("      Condition holds if 1 {0} ally dies; breaks at 2." -f $trait) -ForegroundColor Yellow
                    } else {
                        Write-Host ("      Condition holds until {0} {1} allies lost." -f $canLose, $trait) -ForegroundColor DarkGray
                    }
                }

                # Surface relevant interactions vs opponent roles
                if ($p.value -imatch 'cannot gain Taunt') {
                    $oppProtectors = @($OpponentChars | Where-Object {
                        $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($_.CHARACTERS)) { $TraitIndex[$_.CHARACTERS] } else { @() }
                        'Protector' -in ($traits | ForEach-Object { $_.ToUpper() })
                    })
                    if ($oppProtectors.Count -gt 0) {
                        $names = ($oppProtectors | ForEach-Object { $_.CHARACTERS }) -join ", "
                        Write-Host ("      -> HERO Protectors ({0}) cannot gain Taunt. Redirects blocked." -f $names) -ForegroundColor Green
                    }
                }
                if ($p.value -imatch 'cannot gain.*Defense Up|Defense Up.*blocked') {
                    Write-Host "      -> Enemies cannot stack Defense Up. Piercing and non-Piercing damage both unmitigated." -ForegroundColor Green
                }
                if ($p.value -imatch 'cannot gain.*Charged') {
                    Write-Host "      -> Enemies cannot gain Charged. Energy-gate and Charged-based passives non-functional." -ForegroundColor Green
                }
            }
        }
    }

    # --- Off-turn passive triggers (on_ally_ultimate etc.) ---
    # These fire WITHOUT the character taking a turn — invisible to turn-order analysis.
    if ($PassivesData -and $PassivesData.characters -and $AbilityData) {
        $offTurnEntries = [System.Collections.Generic.List[object]]::new()
        foreach ($atk in $MyTeamChars) {
            $charEntry = @($PassivesData.characters | Where-Object { $_.character -eq $atk.CHARACTERS })[0]
            if (-not $charEntry) { continue }
            $offTurnPassives = @($charEntry.passives | Where-Object { $_.type -eq "on_ally_ultimate" })
            if ($offTurnPassives.Count -eq 0) { continue }

            # Count how many allies can fire their Ultimate on turn 1 or turn 2
            $ult1Allies = [System.Collections.Generic.List[string]]::new()
            $ult2Allies = [System.Collections.Generic.List[string]]::new()
            foreach ($ally in $MyTeamChars) {
                if ($ally.CHARACTERS -eq $atk.CHARACTERS) { continue }
                $allyEntry = @($PassivesData.characters | Where-Object { $_.character -eq $ally.CHARACTERS })[0]
                $startE = if ($allyEntry -and $null -ne $allyEntry.starting_energy) { [int]$allyEntry.starting_energy } else { -1 }
                $allyAbil = @($AbilityData.characters | Where-Object { $_.character -imatch [regex]::Escape($ally.CHARACTERS) })[0]
                $ultCost  = if ($allyAbil -and $allyAbil.abilities -and $null -ne $allyAbil.abilities.ultimate) { [int]$allyAbil.abilities.ultimate.energy_cost } else { $null }
                if ($startE -ge 0 -and $null -ne $ultCost) {
                    if ($startE -ge $ultCost)     { $ult1Allies.Add($ally.CHARACTERS) | Out-Null }
                    elseif (($startE + 1) -ge $ultCost) { $ult2Allies.Add($ally.CHARACTERS) | Out-Null }
                }
            }
            $offTurnEntries.Add([PSCustomObject]@{
                Char         = $atk.CHARACTERS
                Passives     = $offTurnPassives
                Ult1Allies   = @($ult1Allies)
                Ult2Allies   = @($ult2Allies)
            }) | Out-Null
        }

        if ($offTurnEntries.Count -gt 0) {
            Write-Host ""
            Write-Host "  Off-turn passive triggers (fire without this character acting):" -ForegroundColor Cyan
            foreach ($entry in $offTurnEntries) {
                foreach ($p in $entry.Passives) {
                    $t1Count = $entry.Ult1Allies.Count
                    $t2Count = $entry.Ult2Allies.Count
                    Write-Host ("    {0} -- {1}" -f $entry.Char, $p.passive_name) -ForegroundColor Green
                    Write-Host ("      Trigger: {0}" -f $p.trigger) -ForegroundColor DarkGray
                    $effectStr = if ($p.value.Length -gt 120) { $p.value.Substring(0,120) + "..." } else { $p.value }
                    Write-Host ("      Effect:  {0}" -f $effectStr) -ForegroundColor White
                    if ($t1Count -gt 0) {
                        Write-Host ("      Turn 1: fires {0}x -- {1}" -f $t1Count, ($entry.Ult1Allies -join ", ")) -ForegroundColor Green
                    }
                    if ($t2Count -gt 0) {
                        Write-Host ("      Turn 2: fires {0}x more -- {1}" -f $t2Count, ($entry.Ult2Allies -join ", ")) -ForegroundColor Green
                    }
                    $totalTriggers = $t1Count + $t2Count
                    if ($totalTriggers -gt 0) {
                        Write-Host ("      Total: {0}x free Piercing attacks in turns 1-2 rotation" -f $totalTriggers) -ForegroundColor Green
                    } else {
                        Write-Host "      No allies fire Ultimate in turns 1-2 -- passive idle initially" -ForegroundColor Yellow
                    }
                }
            }
        }
    }

    # --- Incoming threat scan (opponents who act before attacker team) ---
    $myEffSpeeds  = @($allChars | Where-Object { $_.Side -eq "ATK" } | ForEach-Object { $_.Speed })
    $myMinSpeed   = ($myEffSpeeds | Measure-Object -Minimum).Minimum
    $threatsFirst = @($allChars | Where-Object { $_.Side -eq "OPP" -and $_.Speed -gt $myMinSpeed } | Sort-Object -Property Speed -Descending)

    if ($threatsFirst.Count -gt 0) {
        Write-Host ""
        Write-Host "  Opponents acting before your slowest character:" -ForegroundColor White
        foreach ($t in $threatsFirst) {
            $tName = $t.Name
            $charEntry = if ($PassivesData -and $PassivesData.characters) {
                @($PassivesData.characters | Where-Object { $_.character -eq $tName })[0]
            } else { $null }

            $threatFlags = [System.Collections.Generic.List[string]]::new()
            if ($charEntry) {
                foreach ($p in $charEntry.passives) {
                    if ($p.type -imatch 'counterattack|death_prevention|revive|spawn_buff_grant') {
                        $threatFlags.Add($p.passive_name) | Out-Null
                    }
                }
            }

            $flagStr = if ($threatFlags.Count -gt 0) { "  Flags: " + ($threatFlags -join "; ") } else { "" }
            $traits  = if ($TraitIndex -and $TraitIndex.ContainsKey($tName)) { $TraitIndex[$tName] } else { @() }
            $role    = ($traits | Where-Object { $_ -imatch 'Protector|Controller|Support|Blaster|Brawler' } | Select-Object -First 1)
            Write-Host ("    {0,-35} SPD {1,3}  [{2}]{3}" -f $tName, $t.Speed, $role, $flagStr) -ForegroundColor Yellow

            if (-not $charEntry) {
                Write-Host ("      ! No passive data -- cannot assess incoming threat. Check character_abilities.md / passives.json.") -ForegroundColor DarkGray
            }
        }
        Write-Host ""
        Write-Host "  [FLAG] If any of the above kills an attacker before your team completes its rotation," -ForegroundColor Yellow
        Write-Host "         re-check all condition-dependent passives above against the reduced ally count." -ForegroundColor Yellow
    }

    # --- Incoming damage analysis ---
    $myFastest = ($myEffSpeeds | Measure-Object -Maximum).Maximum
    $mySlowest = ($myEffSpeeds | Measure-Object -Minimum).Minimum
    if ($AbilityData) {
        $incomingResults = Invoke-IncomingDamageAnalysis `
            -OpponentChars     $OpponentChars `
            -MyTeamChars       $MyTeamChars `
            -AbilityData       $AbilityData `
            -PassivesData      $PassivesData `
            -TraitIndex        $TraitIndex
        Show-IncomingDamageReport `
            -OpponentResults   $incomingResults `
            -MyTeamChars       $MyTeamChars `
            -MyFastestSpeed    $myFastest `
            -MySlowestSpeed    $mySlowest `
            -PassivesData      $PassivesData `
            -TraitIndex        $TraitIndex
    }

    # --- UserInput plan evaluation ---
    if ($UserInput -and $UserInput.Trim() -ne "") {
        Write-Host ""
        Write-Host "  Your plan (from -UserInput):" -ForegroundColor Cyan
        Write-Host ("  {0}" -f $UserInput.Trim()) -ForegroundColor White
        Write-Host ""
        Write-Host "  Plan evaluation against Layer 8:" -ForegroundColor White

        # Check if plan mentions a specific kill target
        # Determine if Taunt is already resolved by an active team_immunity passive
        $tauntBlocked = $false
        if ($PassivesData -and $PassivesData.characters) {
            foreach ($atk in $MyTeamChars) {
                $charEntry = @($PassivesData.characters | Where-Object { $_.character -eq $atk.CHARACTERS })[0]
                if (-not $charEntry) { continue }
                foreach ($p in $charEntry.passives) {
                    if ($p.type -eq 'team_immunity' -and $p.value -imatch 'cannot gain Taunt') {
                        $met = Test-PassiveCondition -Condition $p.condition -TraitIndex $TraitIndex -TeamChars $MyTeamChars
                        if ($met -eq $true) { $tauntBlocked = $true; break }
                    }
                }
                if ($tauntBlocked) { break }
            }
        }

        foreach ($opp in $OpponentChars) {
            $name = $opp.CHARACTERS
            if ($UserInput -imatch [regex]::Escape($name) -or $UserInput -imatch ($name -replace ' ', '.*')) {
                Write-Host ("    [TARGET] {0} mentioned in plan." -f $name) -ForegroundColor DarkGray
                $traits = if ($TraitIndex -and $TraitIndex.ContainsKey($name)) { $TraitIndex[$name] } else { @() }
                if ('Protector' -in ($traits | ForEach-Object { $_.ToUpper() })) {
                    if ($tauntBlocked) {
                        Write-Host ("      -> {0} is a Protector. Taunt blocked by team passive — redirects not a concern." -f $name) -ForegroundColor Green
                    } else {
                        Write-Host ("      -> {0} is a Protector. Verify Taunt status before directing single-target abilities at it." -f $name) -ForegroundColor Yellow
                    }
                }
            }
        }

        # Check cleanse mention — require character name within ~60 chars of cleans/clear keyword
        if ($UserInput -imatch 'cleans|clear') {
            $cleanser = $null
            foreach ($atk in $MyTeamChars) {
                $escapedName = [regex]::Escape($atk.CHARACTERS)
                # Match name within 60 chars of cleanse/clear in either direction
                if ($UserInput -imatch "(?i)($escapedName.{0,40}(?:cleans|clear)|(?:cleans|clear).{0,40}$escapedName)") {
                    $cleanser = $atk.CHARACTERS; break
                }
            }
            if ($cleanser) {
                $cleanserSpd = ($MyTeamChars | Where-Object { $_.CHARACTERS -eq $cleanser } | Select-Object -First 1).SPEED
                $fasterOpps  = @($OpponentChars | Where-Object { [int]$_.SPEED -gt [int]$cleanserSpd })
                if ($fasterOpps.Count -gt 0) {
                    $fasterNames = ($fasterOpps | ForEach-Object { $_.CHARACTERS }) -join ", "
                    Write-Host ("    [CLEANSE] {0} (SPD {1}) cleanses after: {2} — damage from those opponents lands before cleanse." -f `
                        $cleanser, $cleanserSpd, $fasterNames) -ForegroundColor Yellow
                } else {
                    Write-Host ("    [CLEANSE] {0} acts first — cleanses before any opponent." -f $cleanser) -ForegroundColor Green
                }
            }
        }
    }

    Write-Host ""
}

Export-ModuleMember -Function Get-OffenseSuggestions, Show-LayerEightReport, Test-PassiveCondition, Resolve-SpawnSpeedBoosts
