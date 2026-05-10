#!/usr/bin/env pwsh
# msf.ps1 -- Cosmic Crucible Competitive Helper
# Usage: .\msf.ps1 <command> [options]

param(
    [Parameter(Position=0)] [string]$Command = "",
    [string]$Tier    = "5d",
    [Parameter(Position=1)] [string]$CharName  = "",
    [Parameter(Position=2)] [string]$CharName2 = "",
    [int]$Room     = 0,
    [int]$Top      = 10,
    [int]$MinSpeed = 0,        # speed command: only show chars with Speed >= this value
    [switch]$Available,        # speed command: exclude defense-locked + already-used offense chars
    [string]$Opponent          = "",
    [string]$Goal              = "clear in 1 attack",
    [string]$MyDefenseLocked   = "",
    [string]$Roster            = "",
    [string]$Query             = "",
    [string]$UserInput         = "",  # free-form notes/observations appended to command output
    [string]$MyTeam            = "",  # your team: "BW-4D, Strange-5D, ..." (blank = suggest from 3d roster)
    # multioffense: opponent list per room (omit rooms you're skipping)
    [string]$Room1             = "",
    [string]$Room2             = "",
    [string]$Room3             = "",
    [string]$Room4             = "",
    [string]$Room5             = "",
    [string]$Room6             = "",
    # sandbox command
    [string]$Mode              = "interactive",  # "auto" for full unattended simulation
    [int]$Turns                = 40              # max turns before draw
)

Set-StrictMode -Off
$ErrorActionPreference = "Stop"

$scriptDir = $PSScriptRoot
if (-not $scriptDir) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Definition }

$moduleDir = Join-Path $scriptDir "modules"
Import-Module (Join-Path $moduleDir "Stats.psm1")     -Force
Import-Module (Join-Path $moduleDir "PalApi.psm1")    -Force
Import-Module (Join-Path $moduleDir "Speed.psm1")          -Force
Import-Module (Join-Path $moduleDir "SpeedMechanics.psm1") -Force
Import-Module (Join-Path $moduleDir "RoomRules.psm1")      -Force
Import-Module (Join-Path $moduleDir "DamageCalc.psm1")   -Force
Import-Module (Join-Path $moduleDir "SeasonPlan.psm1") -Force
Import-Module (Join-Path $moduleDir "Offense.psm1")    -Force
Import-Module (Join-Path $moduleDir "Defense.psm1")   -Force
Import-Module (Join-Path $moduleDir "Api.psm1")       -Force
Import-Module (Join-Path $moduleDir "Sandbox.psm1")   -Force

function Show-Help {
    Write-Host ""
    Write-Host "Cosmic Crucible Helper" -ForegroundColor Cyan
    Write-Host "--------------------------------------------------------------" -ForegroundColor DarkGray
    Write-Host "  .\msf.ps1 stat <name> [-Tier 3d|4d|5d]" -ForegroundColor White
    Write-Host "  .\msf.ps1 compare <name1> <name2> [-Tier 5d]" -ForegroundColor White
    Write-Host "  .\msf.ps1 search <query>" -ForegroundColor White
    Write-Host "  .\msf.ps1 room <number>" -ForegroundColor White
    Write-Host "  .\msf.ps1 speed [-Room <n>] [-Top <n>] [-MinSpeed <n>] [-Available] [-MyDefenseLocked 'X,Y'] [-Tier 5d]" -ForegroundColor White
    Write-Host "    -MinSpeed   Only show characters with base Speed >= this value" -ForegroundColor DarkGray
    Write-Host "    -Available  Exclude characters locked to defense or already used on offense" -ForegroundColor DarkGray
    Write-Host "    Example: .\msf.ps1 speed -MinSpeed 126 -Available   (plug-and-play fast chars for CC mode)" -ForegroundColor DarkGray
    Write-Host "  .\msf.ps1 offense -Room <n> -Opponent 'A-3D,B-4D,C' [-MyTeam 'X-4D-Raider,Y-5D-Striker'] [-MyDefenseLocked 'X,Y'] [-Goal '...'] [-Tier 5d]" -ForegroundColor White
    Write-Host "    -Opponent   Opponent characters with optional tier tag: 'Thor-3D, Hulk-7R5D, Cap'" -ForegroundColor DarkGray
    Write-Host "    -MyTeam     Your team with tier and optional ISO class: 'Daimon-3D-Raider, Yo-Yo-5D-Striker'" -ForegroundColor DarkGray
    Write-Host "                ISO classes: Striker | Raider | Skirmisher | Fortifier | Healer" -ForegroundColor DarkGray
    Write-Host "                ISO bonuses applied to HP, DMG, Armor, Focus, Resist (and Crit stats for Raider)" -ForegroundColor DarkGray
    Write-Host "  .\msf.ps1 defense" -ForegroundColor White
    Write-Host "  .\msf.ps1 plan <subcommand> [-Room N] [-Roster 'A,B,C,D,E'] [-Query 'Season name']" -ForegroundColor White
    Write-Host "    init                   Create blank season-plan.json (once per season)" -ForegroundColor DarkGray
    Write-Host "    show                   Display defense/offense budget summary" -ForegroundColor DarkGray
    Write-Host "    set-defense  -Room N   Assign 5 defense characters to a room  (-Roster required)" -ForegroundColor DarkGray
    Write-Host "    clear-defense -Room N  Remove defense assignment for a room" -ForegroundColor DarkGray
    Write-Host "    use-offense  -Room N   Record characters as used on offense    (-Roster required)" -ForegroundColor DarkGray
    Write-Host "    reset-offense [-Room N] Clear offense tracking (all rooms, or one room)" -ForegroundColor DarkGray
    Write-Host "  .\msf.ps1 multioffense -Room2 'A-7R,B-5D,...' [-Room1 '...'] [-Room3 '...'] ... [-MyDefenseLocked 'X,Y']" -ForegroundColor White
    Write-Host "    Analyzes multiple rooms in one pass. Pool tracks character usage across rooms." -ForegroundColor DarkGray
    Write-Host "    Default assumption: all characters at 3D with Raider ISO." -ForegroundColor DarkGray
    Write-Host "    Specify any combination of -Room1 through -Room6 for the rooms you are attacking." -ForegroundColor DarkGray
    Write-Host "  .\msf.ps1 abilities [<type>]" -ForegroundColor White
    Write-Host "    Query passives.json by mechanic type. No arg = list all types." -ForegroundColor DarkGray
    Write-Host "    Types from passives.json: assist_now  on_kill_ability_repeat  on_kill_passive" -ForegroundColor DarkGray
    Write-Host "      counterattack  revive  death_prevention  stat_multiplier  damage_bonus  hp_percent_damage" -ForegroundColor DarkGray
    Write-Host "      spawn_buff_grant  passive_buff_grant  team_immunity  no_revive_on_kill  protection_window  passive_cliff" -ForegroundColor DarkGray
    Write-Host "    Aliases: assists  on_kill  damage  crit  revive  no_revive  barrier  energy  debuff  buff  protection" -ForegroundColor DarkGray
    Write-Host "    Examples: .\msf.ps1 abilities assists" -ForegroundColor DarkGray
    Write-Host "              .\msf.ps1 abilities on_kill" -ForegroundColor DarkGray
    Write-Host "              .\msf.ps1 abilities stat_multiplier" -ForegroundColor DarkGray
    Write-Host "  .\msf.ps1 sandbox -MyTeam 'A-4D-Raider,B-3D' -Opponent 'X-5D,Y-5D' [-Mode auto|interactive] [-Turns 40]" -ForegroundColor White
    Write-Host "    Turn-by-turn combat sandbox. Interactive = you pick abilities; auto = full simulation." -ForegroundColor DarkGray
    Write-Host ""
    Write-Host "  Common flags:" -ForegroundColor DarkGray
    Write-Host "    -UserInput 'your notes'   Append your own observations to the output" -ForegroundColor DarkGray
    Write-Host ""
}

function Get-TraitIndex {
    param([array]$RosterData)
    # Primary: data/teams.json (361 chars, sourced from MSF2CSV/official API)
    # PAL API is currently unreachable - skip the network call
    return Build-TraitIndex -CsvRoster $RosterData -PalChars @()
}

function Get-LockedNames {
    # Returns a list of UPPERCASE CSV names that are unavailable for offense:
    #   1. Characters locked to defense in season-plan.json
    #   2. Characters already assigned to offense in season-plan.json
    #   3. Any additional names passed inline via -MyDefenseLocked
    param([string[]]$InlineNames = @())

    $locked = [System.Collections.Generic.HashSet[string]]::new()

    # Inline names (from -MyDefenseLocked flag on the command line)
    foreach ($n in $InlineNames) {
        if ($n) { $locked.Add($n.ToUpper().Trim()) | Out-Null }
    }

    # season-plan.json (optional - degrades gracefully if missing)
    $planPath = Join-Path $scriptDir "data\season-plan.json"
    if (Test-Path $planPath) {
        try {
            $plan = Get-Content $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
            # Defense assignments: { "room1": ["CHAR A","CHAR B",...], ... }
            if ($plan.defense) {
                foreach ($prop in $plan.defense.PSObject.Properties) {
                    foreach ($c in @($prop.Value)) {
                        if ($c) { $locked.Add($c.ToString().ToUpper().Trim()) | Out-Null }
                    }
                }
            }
            # Already-used offense assignments
            if ($plan.offense_used) {
                foreach ($prop in $plan.offense_used.PSObject.Properties) {
                    foreach ($c in @($prop.Value)) {
                        if ($c) { $locked.Add($c.ToString().ToUpper().Trim()) | Out-Null }
                    }
                }
            }
        } catch {
            Write-Host "  WARNING: Could not read season-plan.json ($($_.Exception.Message))" -ForegroundColor Yellow
        }
    }

    return @($locked)
}

function Invoke-AbilitySearch {
    param([string]$TagOrText)

    $passivesPath = Join-Path $scriptDir "data\passives.json"
    if (-not (Test-Path $passivesPath)) {
        Write-Host "ERROR: data\passives.json not found" -ForegroundColor Red
        return
    }

    $data = Get-Content $passivesPath -Raw -Encoding UTF8 | ConvertFrom-Json

    # Friendly aliases -> one or more passives.json type strings
    $aliases = @{
        'assists'                    = @('assist_now')
        'on_kill'                    = @('on_kill_ability_repeat','on_kill_passive')
        'on_kill_repeat'             = @('on_kill_ability_repeat')
        'stat_boost'                 = @('stat_multiplier')
        'damage'                     = @('damage_bonus','hp_percent_damage')
        'hp_damage'                  = @('hp_percent_damage')
        'crit'                       = @('crit_chance_bonus','crit_damage_bonus')
        'spawn_buff'                 = @('spawn_buff_grant')
        'counterattack'              = @('counterattack')
        'revive'                     = @('revive')
        'death_prevention'           = @('death_prevention')
        'barrier'                    = @('barrier_grant')
        'energy'                     = @('energy_gain_passive')
        'team_immunity'              = @('team_immunity')
        'no_revive'                  = @('no_revive_on_kill')
        'ignore_threshold'           = @('ignores_threshold_passive')
        'no_counterattack'           = @('cannot_be_counterattacked')
        'protection'                 = @('protection_window')
        'passive_cliff'              = @('passive_cliff')
        'debuff'                     = @('passive_debuff_apply')
        'buff'                       = @('passive_buff_grant')
    }

    if (-not $TagOrText) {
        # List all available types from the schema
        Write-Host ""
        Write-Host "  Usage: .\msf.ps1 abilities <type>" -ForegroundColor Cyan
        Write-Host ""
        Write-Host "  Mechanic types (from passives.json):" -ForegroundColor Yellow
        $data._schema.mechanic_types.PSObject.Properties | ForEach-Object {
            Write-Host ("    {0,-35} {1}" -f $_.Name, ($_.Value -replace '(.{60}).*','$1...')) -ForegroundColor White
        }
        Write-Host ""
        Write-Host "  Friendly aliases:" -ForegroundColor Yellow
        $aliases.GetEnumerator() | Sort-Object Key | ForEach-Object {
            Write-Host ("    {0,-30} -> {1}" -f $_.Key, ($_.Value -join ', ')) -ForegroundColor DarkGray
        }
        Write-Host ""
        Write-Host ("  {0} characters indexed in passives.json" -f $data.characters.Count) -ForegroundColor DarkGray
        return
    }

    $key = $TagOrText.ToLower().Trim()

    # Resolve to type list: alias -> types, exact type -> single, else treat as raw value search
    $targetTypes = $null
    if ($aliases.ContainsKey($key)) {
        $targetTypes = $aliases[$key]
    } else {
        # Check if it's a known type in the schema
        $knownTypes = @($data._schema.mechanic_types.PSObject.Properties.Name)
        if ($knownTypes -contains $key) {
            $targetTypes = @($key)
        }
    }

    if ($targetTypes) {
        # Structured search: query by type field
        $results = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($char in $data.characters) {
            $matches = @($char.passives | Where-Object { $targetTypes -contains $_.type })
            if ($matches.Count -gt 0) {
                $results.Add(@{ Character = $char.character; Passives = $matches })
            }
        }

        $label = $TagOrText
        if ($aliases.ContainsKey($key)) {
            $label = "$TagOrText [-> $($targetTypes -join ', ')]"
        }

        Write-Host ""
        Write-Host ("  passives.json  |  type: {0}  |  {1} character(s)" -f $label, $results.Count) -ForegroundColor Cyan
        Write-Host ""

        if ($results.Count -eq 0) {
            Write-Host "  No entries found. This type may not be indexed yet." -ForegroundColor Yellow
            Write-Host "  Characters currently in passives.json: $($data.characters.Count)" -ForegroundColor DarkGray
            return
        }

        foreach ($entry in $results) {
            Write-Host ("  {0}" -f $entry.Character) -ForegroundColor Green
            foreach ($p in $entry.Passives) {
                $condStr = if ($p.condition) { " [if: $($p.condition)]" } else { "" }
                $modeStr = if ($p.game_mode_restriction) { " [$($p.game_mode_restriction)]" } else { "" }
                Write-Host ("    [{0}] {1}" -f $p.type, $p.passive_name) -ForegroundColor Cyan
                Write-Host ("      {0}{1}{2}" -f $p.value, $condStr, $modeStr) -ForegroundColor White
                if ($p.note) {
                    Write-Host ("      NOTE: {0}" -f ($p.note -replace '(.{100}).*','$1...')) -ForegroundColor DarkGray
                }
            }
            Write-Host ""
        }
    } else {
        # Free-text fallback: search passive_name and value fields in passives.json
        $pattern = [regex]::Escape($TagOrText)
        $results = [System.Collections.Generic.List[hashtable]]::new()
        foreach ($char in $data.characters) {
            $hits = @($char.passives | Where-Object {
                $_.passive_name -match $pattern -or $_.value -match $pattern -or $_.note -match $pattern
            })
            if ($hits.Count -gt 0) {
                $results.Add(@{ Character = $char.character; Passives = $hits })
            }
        }

        Write-Host ""
        Write-Host ("  passives.json  |  text: `"{0}`"  |  {1} character(s)" -f $TagOrText, $results.Count) -ForegroundColor Cyan
        Write-Host ""

        if ($results.Count -eq 0) {
            Write-Host "  No matches in passives.json for `"$TagOrText`"." -ForegroundColor Yellow
            Write-Host "  Try: .\msf.ps1 abilities   (no args) to list all available types." -ForegroundColor DarkGray
            return
        }

        foreach ($entry in $results) {
            Write-Host ("  {0}" -f $entry.Character) -ForegroundColor Green
            foreach ($p in $entry.Passives) {
                Write-Host ("    [{0}] {1}" -f $p.type, $p.passive_name) -ForegroundColor Cyan
                Write-Host ("      {0}" -f $p.value) -ForegroundColor White
            }
            Write-Host ""
        }
    }
}

function Invoke-Stat {
    param([string]$Name, [string]$TierArg)
    if (-not $Name) { Write-Host "Usage: .\msf.ps1 stat <name> [-Tier 3d|4d|5d]" -ForegroundColor Red; return }
    $result = Get-CharacterStats -Name $Name -Tier $TierArg
    if ($result) { $result | Format-List }
}

function Invoke-Compare {
    param([string]$N1, [string]$N2, [string]$TierArg)
    if (-not $N1 -or -not $N2) { Write-Host "Usage: .\msf.ps1 compare <name1> <name2> [-Tier 5d]" -ForegroundColor Red; return }
    $r  = Load-Tier -Tier $TierArg
    $c1 = @(Find-Character -Query $N1 -Roster $r)[0]
    $c2 = @(Find-Character -Query $N2 -Roster $r)[0]
    if (-not $c1) { Write-Host "Not found: $N1" -ForegroundColor Red; return }
    if (-not $c2) { Write-Host "Not found: $N2" -ForegroundColor Red; return }
    Write-Host ""
    Write-Host ("  {0,-35}  {1,-35}" -f $c1.CHARACTERS, $c2.CHARACTERS) -ForegroundColor Cyan
    Write-Host "  ------------------------------------------------------------------" -ForegroundColor DarkGray
    $stats = @("SPEED","POWER","HEALTH","DAMAGE","ARMOR","FOCUS","RESIST","CRIT DAMAGE","CRIT CHANCE","ACCURACY")
    foreach ($stat in $stats) {
        $v1 = [double]($c1.$stat -replace ',','')
        $v2 = [double]($c2.$stat -replace ',','')
        $col1 = if ($v1 -gt $v2) { "Green" } elseif ($v1 -lt $v2) { "Red" } else { "White" }
        $col2 = if ($v2 -gt $v1) { "Green" } elseif ($v2 -lt $v1) { "Red" } else { "White" }
        Write-Host ("  {0,-14}" -f $stat) -NoNewline -ForegroundColor DarkGray
        Write-Host ("{0,12}" -f $c1.$stat) -NoNewline -ForegroundColor $col1
        Write-Host "  vs  " -NoNewline -ForegroundColor DarkGray
        Write-Host ("{0,12}" -f $c2.$stat) -ForegroundColor $col2
    }
    Write-Host ""
}

function Invoke-Search {
    param([string]$Q, [string]$TierArg)
    if (-not $Q) { Write-Host "Usage: .\msf.ps1 search <query>" -ForegroundColor Red; return }
    $r = Load-Tier -Tier $TierArg
    $found = @(Find-Character -Query $Q -Roster $r)
    if ($found.Count -eq 0) {
        Write-Host "No characters found matching '$Q'" -ForegroundColor Red
        return
    }
    Write-Host ""
    Write-Host "Matches for '$Q' (Tier: $TierArg):" -ForegroundColor Cyan
    Write-Host ""
    $sorted = $found | Sort-Object -Property @{Expression={[int]$_.SPEED}; Descending=$true}
    foreach ($c in $sorted) {
        Write-Host (Format-StatRow -Char $c -Compact) -ForegroundColor White
    }
}

function Invoke-Room {
    param([int]$RoomNum, [string]$TierArg)
    if ($RoomNum -lt 1 -or $RoomNum -gt 6) { Write-Host "Usage: .\msf.ps1 room <1-6>" -ForegroundColor Red; return }
    $r        = Load-Tier -Tier $TierArg
    $tIdx     = Get-TraitIndex -RosterData $r
    $rules    = Get-RoomRules -Room $RoomNum
    $eligible = Get-EligibleCharacters -Roster $r -RoomRules $rules -TraitIndex $tIdx
    Write-Host ""
    Write-Host "  Room $RoomNum -- Eligible Characters (Tier: $TierArg)" -ForegroundColor Cyan
    if ($rules -and $rules.rules -and @($rules.rules).Count -gt 0) {
        Write-Host "  Rules:" -ForegroundColor Yellow
        foreach ($rule in $rules.rules) {
            Write-Host ("    [{0}] {1}" -f $rule.type, $rule.value) -ForegroundColor Yellow
        }
    } else {
        Write-Host "  No rules configured -- all characters eligible." -ForegroundColor Yellow
        Write-Host "  Edit data\room-rules.json to add this season's room rules." -ForegroundColor DarkGray
    }
    Write-Host ""
    $sorted = @($eligible) | Sort-Object -Property @{Expression={[int]$_.SPEED}; Descending=$true}
    foreach ($c in $sorted) {
        Write-Host (Format-StatRow -Char $c -Compact) -ForegroundColor White
    }
}

function Invoke-Speed {
    param(
        [int]$RoomNum,
        [int]$TopN,
        [string]$TierArg,
        [int]$MinSpeedArg   = 0,
        [bool]$AvailableOnly = $false,
        [string[]]$LockedNames = @()
    )
    $r = Load-Tier -Tier $TierArg
    if ($RoomNum -gt 0) {
        $tIdx  = Get-TraitIndex -RosterData $r
        $rules = Get-RoomRules -Room $RoomNum
        $pool  = Get-EligibleCharacters -Roster $r -RoomRules $rules -TraitIndex $tIdx
    } else {
        $pool = $r
    }

    $label     = if ($RoomNum -gt 0) { "Room $RoomNum" } else { "All Characters" }
    $exclude   = if ($AvailableOnly) { $LockedNames } else { @() }

    if ($MinSpeedArg -gt 0) {
        # --- MinSpeed mode: plug-and-play fast character finder ---
        $results = @(Get-FastPlugins -Roster $pool -MinSpeed $MinSpeedArg -ExcludeNames $exclude)
        $availNote = if ($AvailableOnly) { " | Available only" } else { "" }

        Write-Host ""
        Write-Host "  Speed >= $MinSpeedArg -- $label$availNote (Tier: $TierArg)" -ForegroundColor Cyan
        if ($AvailableOnly -and $LockedNames.Count -gt 0) {
            Write-Host ("  Excluding {0} locked/used characters" -f $LockedNames.Count) -ForegroundColor DarkGray
        }
        Write-Host ("  {0} characters found" -f $results.Count) -ForegroundColor DarkGray
        Write-Host ""

        if ($results.Count -eq 0) {
            Write-Host "  No characters found above Speed $MinSpeedArg." -ForegroundColor Yellow
        } else {
            foreach ($c in $results) {
                $spd    = [int]$c.SPEED
                $threat = Get-SpeedThreatLevel -Speed $spd
                $col    = switch ($threat) {
                    "EXTREME" { "Red"    }
                    "HIGH"    { "Yellow" }
                    default   { "White"  }
                }
                Write-Host (Format-StatRow -Char $c -Compact) -ForegroundColor $col
            }
            Write-Host ""
            Write-Host ("  EXTREME (135+): {0}   HIGH (125-134): {1}   MEDIUM (115-124): {2}" -f
                (@($results | Where-Object { [int]$_.SPEED -ge 135 }).Count),
                (@($results | Where-Object { [int]$_.SPEED -ge 125 -and [int]$_.SPEED -lt 135 }).Count),
                (@($results | Where-Object { [int]$_.SPEED -ge 115 -and [int]$_.SPEED -lt 125 }).Count)
            ) -ForegroundColor DarkGray
        }
    } else {
        # --- Standard mode: top N fastest ---
        Write-Host ""
        Write-Host "  Top $TopN Fastest -- $label (Tier: $TierArg)" -ForegroundColor Cyan
        Write-Host ""
        $sorted = @($pool) | Sort-Object -Property @{Expression={[int]$_.SPEED}; Descending=$true} | Select-Object -First $TopN
        foreach ($c in $sorted) {
            Write-Host (Format-StatRow -Char $c -Compact) -ForegroundColor Green
        }
    }
}

function Invoke-Sandbox {
    param([string]$MyTeamStr, [string]$OpponentStr, [string]$TierArg, [string]$ModeArg, [int]$MaxTurns)

    if (-not $MyTeamStr) {
        Write-Host "  -MyTeam is required. Example: -MyTeam 'Hellverine-4D-Raider,Odin-4D,Satana-3D'" -ForegroundColor Red; return
    }
    if (-not $OpponentStr) {
        Write-Host "  -Opponent is required. Example: -Opponent 'BM-5D,Cannonball-5D,Warlock-5D'" -ForegroundColor Red; return
    }

    $myEntries  = $MyTeamStr.Split(',')  | ForEach-Object { $_.Trim() } | Where-Object { $_ }
    $oppEntries = $OpponentStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }

    if ($myEntries.Count -lt 1 -or $myEntries.Count -gt 5) {
        Write-Host "  -MyTeam must have 1-5 characters" -ForegroundColor Red; return
    }
    if ($oppEntries.Count -lt 1 -or $oppEntries.Count -gt 5) {
        Write-Host "  -Opponent must have 1-5 characters" -ForegroundColor Red; return
    }

    $myRaw  = @(Resolve-CharacterList -Entries $myEntries  -DefaultTier $TierArg)
    $oppRaw = @(Resolve-CharacterList -Entries $oppEntries -DefaultTier $TierArg)

    if ($myRaw.Count -eq 0)  { Write-Host "  No valid characters in -MyTeam"  -ForegroundColor Red; return }
    if ($oppRaw.Count -eq 0) { Write-Host "  No valid characters in -Opponent" -ForegroundColor Red; return }

    $passivesData = Get-PassivesData
    $abilityData  = Load-AbilityData
    $fullRoster   = @(Load-Tier)
    $tIdx         = Get-TraitIndex -RosterData $fullRoster

    # Resolve effective stats (passives + barriers applied)
    $myStats  = @($myRaw  | ForEach-Object { Resolve-EffectiveStats -Char $_ -AllAllies $myRaw  -PassivesData $passivesData -TraitIndex $tIdx })
    $oppStats = @($oppRaw | ForEach-Object { Resolve-EffectiveStats -Char $_ -AllAllies $oppRaw -PassivesData $passivesData -TraitIndex $tIdx })

    $modeClean = if ($ModeArg -eq "auto") { "auto" } else { "interactive" }

    Write-Host ""
    Write-Host "  YOUR TEAM:" -ForegroundColor Green
    foreach ($s in $myStats) {
        Write-Host ("    {0,-30} HP {1,15}  SPD {2}  DMG {3,13}" -f $s.Name, $s.EffectiveHP.ToString('N0'), $s.Speed, $s.EffectiveDMG.ToString('N0')) -ForegroundColor Green
    }
    Write-Host ""
    Write-Host "  OPPONENTS:" -ForegroundColor Red
    foreach ($s in $oppStats) {
        Write-Host ("    {0,-30} HP {1,15}  SPD {2}  DMG {3,13}" -f $s.Name, $s.EffectiveHP.ToString('N0'), $s.Speed, $s.EffectiveDMG.ToString('N0')) -ForegroundColor Red
    }
    Write-Host ""

    $state = Initialize-CombatState `
        -MyTeamStats   $myStats `
        -OpponentStats $oppStats `
        -AbilityData   $abilityData `
        -PassivesData  $passivesData `
        -Mode          $modeClean `
        -MaxTurns      $MaxTurns `
        -TraitLookup   $tIdx

    Start-Sandbox -State $state -AbilityData $abilityData -PassivesData $passivesData
}

function Invoke-Offense {
    param([int]$RoomNum, [string]$TierArg, [string]$OpponentStr, [string]$MyTeamStr, [string]$LockedStr, [string]$GoalStr, [string]$UserInputStr)
    if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
        Write-Host "Usage: .\msf.ps1 offense -Room 1-6 -Opponent 'A,B,C,D,E'" -ForegroundColor Red; return
    }
    if (-not $OpponentStr) {
        Write-Host "-Opponent is required. Example: -Opponent 'Thor-3D, Iron Man-4D, Hulk'" -ForegroundColor Red; return
    }

    # Parse opponents - per-char tiers, default to $TierArg for untagged entries
    $oppEntries       = $OpponentStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
    $resolvedOpponents = @(Resolve-CharacterList -Entries $oppEntries -DefaultTier $TierArg)

    # Parse MyTeam - per-char tiers, default to $TierArg for untagged entries
    $myTeamChars = @()
    if ($MyTeamStr) {
        $myEntries   = $MyTeamStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
        $myTeamChars = @(Resolve-CharacterList -Entries $myEntries -DefaultTier $TierArg)
    }

    # Roster for suggestions: 3d when MyTeam blank (conservative baseline)
    $rosterTier = if ($MyTeamStr) { $TierArg } else { "3d" }
    $r     = Load-Tier -Tier $rosterTier
    $tIdx  = Get-TraitIndex -RosterData $r
    $rules = Get-RoomRules -Room $RoomNum

    $lockedList = if ($LockedStr) {
        $LockedStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' -and $_ -ne '...' }
    } else { @() }

    Get-OffenseSuggestions `
        -Room              $RoomNum `
        -Tier              $rosterTier `
        -ResolvedOpponents $resolvedOpponents `
        -MyTeamChars       $myTeamChars `
        -LockedDefense     $lockedList `
        -Goal              $GoalStr `
        -FullRoster        $r `
        -TraitIndex        $tIdx `
        -RoomRules         $rules `
        -UserInput         $UserInputStr
}

function Invoke-MultiOffense {
    param([System.Collections.Specialized.OrderedDictionary]$RoomSpecs, [string]$LockedStr)

    # Build initial locked set from -MyDefenseLocked
    $lockedUpper = [System.Collections.Generic.HashSet[string]]::new()
    if ($LockedStr) {
        $LockedStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ } |
            ForEach-Object { $lockedUpper.Add($_.ToUpper()) | Out-Null }
    }
    # Also pull in season-plan.json defense + offense_used
    $planLocked = @(Get-LockedNames -InlineNames @())
    foreach ($n in $planLocked) { $lockedUpper.Add($n) | Out-Null }

    # Default pool: all chars at 3D with Raider ISO applied
    $refRoster   = @(Load-Tier -Tier "3d")
    $raidedRoster = @($refRoster | ForEach-Object { Apply-IsoStats -Char $_ -IsoClass "Raider" })
    $tIdx        = Get-TraitIndex -RosterData $refRoster

    $roomNums    = @($RoomSpecs.Keys | Sort-Object)
    $committedPerRoom = [ordered]@{}

    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host "  MULTI-ROOM OFFENSE PLAN" -ForegroundColor Cyan
    Write-Host ("  Rooms: {0}  |  Default ISO: Raider  |  Base tier: 3D" -f ($roomNums -join ", ")) -ForegroundColor Cyan
    Write-Host ("  Pool: {0} chars total, {1} defense/plan locked" -f $raidedRoster.Count, $lockedUpper.Count) -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan

    foreach ($roomNum in $roomNums) {
        $oppStr  = $RoomSpecs[$roomNum]
        $rules   = Get-RoomRules -Room $roomNum

        # Available pool this room = full raided roster minus cumulative locked
        $pool = @($raidedRoster | Where-Object { $_.CHARACTERS -notin $lockedUpper })

        # Resolve opponents (default 3D for untagged opponents)
        $oppEntries   = $oppStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
        $resolvedOpps = @(Resolve-CharacterList -Entries $oppEntries -DefaultTier "3d")

        Write-Host ""
        Write-Host ("  -- Room {0} -- [{1} chars in pool] ----------------------------" -f $roomNum, $pool.Count) -ForegroundColor DarkGray

        $result = Get-OffenseSuggestions `
            -Room              $roomNum `
            -Tier              "3d" `
            -ResolvedOpponents $resolvedOpps `
            -MyTeamChars       @() `
            -LockedDefense     @() `
            -Goal              "clear in 1 attack" `
            -FullRoster        $pool `
            -TraitIndex        $tIdx `
            -RoomRules         $rules `
            -PassThru

        # Auto-commit top suggested team - remove from pool for next rooms
        if ($result -and $result.TopTeam -and $result.TopTeam.Count -gt 0) {
            $committedPerRoom[$roomNum] = $result.TopTeam
            foreach ($charName in $result.TopTeam) {
                $lockedUpper.Add($charName) | Out-Null
            }
            Write-Host ("  >> Room {0} committed: {1}" -f $roomNum, ($result.TopTeam -join " / ")) -ForegroundColor Green
        }
    }

    # Cross-room summary
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host "  MULTI-ROOM SUMMARY" -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan
    $totalCommitted = 0
    foreach ($roomNum in $roomNums) {
        if ($committedPerRoom.ContainsKey($roomNum)) {
            $team = $committedPerRoom[$roomNum]
            Write-Host ("  Room {0}: {1}" -f $roomNum, ($team -join " / ")) -ForegroundColor Green
            $totalCommitted += $team.Count
        }
    }
    $remaining = $raidedRoster.Count - $lockedUpper.Count
    Write-Host ""
    Write-Host ("  Offense slots used: {0}  |  Pool remaining: {1} chars" -f $totalCommitted, $remaining) -ForegroundColor White
    Write-Host ("  NOTE: Committed teams are suggestions - override by re-running with -MyTeam on specific rooms." -f "") -ForegroundColor DarkGray
    Write-Host ""
}

function Invoke-Plan {
    param([string]$SubCmd, [int]$RoomNum, [string]$CharsStr, [string]$SeasonStr)
    if (-not $SubCmd) { $SubCmd = "show" }
    $sub = $SubCmd.ToLower().Trim()
    switch ($sub) {
        "init" {
            Initialize-SeasonPlan -Season $SeasonStr
        }
        "show" {
            Show-SeasonPlan
        }
        "set-defense" {
            if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
                Write-Host "  Usage: .\msf.ps1 plan set-defense -Room N -Roster 'A,B,C,D,E'" -ForegroundColor Red; return
            }
            if (-not $CharsStr) {
                Write-Host "  -Roster is required. Example: -Roster 'Thor,Hulk,Cap,Iron Man,BW'" -ForegroundColor Red; return
            }
            $chars = $CharsStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
            Set-DefenseRoom -RoomNum $RoomNum -Chars $chars
        }
        "clear-defense" {
            if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
                Write-Host "  Usage: .\msf.ps1 plan clear-defense -Room N" -ForegroundColor Red; return
            }
            Clear-DefenseRoom -RoomNum $RoomNum
        }
        "use-offense" {
            if ($RoomNum -lt 1 -or $RoomNum -gt 6) {
                Write-Host "  Usage: .\msf.ps1 plan use-offense -Room N -Roster 'A,B,C,D,E'" -ForegroundColor Red; return
            }
            if (-not $CharsStr) {
                Write-Host "  -Roster is required. Example: -Roster 'Daimon,Yo-Yo,Blue Marvel,Knull,Thor'" -ForegroundColor Red; return
            }
            $chars = $CharsStr.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ }
            Add-OffenseUsed -RoomNum $RoomNum -Chars $chars
        }
        "reset-offense" {
            Reset-OffenseUsed -RoomNum $RoomNum
        }
        default {
            Write-Host ("  Unknown plan subcommand: '{0}'" -f $SubCmd) -ForegroundColor Red
            Write-Host "  Subcommands: init  show  set-defense  clear-defense  use-offense  reset-offense" -ForegroundColor DarkGray
        }
    }
}

# -- Router --
$cmd = $Command.ToLower().Trim()

$_nameArg  = if ($CharName)  { $CharName  } else { if ($args.Count -gt 0) { $args[0] } else { '' } }
$_name2Arg = if ($CharName2) { $CharName2 } else { if ($args.Count -gt 1) { $args[1] } else { '' } }
$_queryArg = if ($Query) { $Query } elseif ($CharName) { $CharName } else { if ($args.Count -gt 0) { $args[0] } else { '' } }
$_roomArg  = if ($Room -gt 0) { $Room } elseif ($CharName -match '^\d+$') { [int]$CharName } else { 0 }

if     ($cmd -eq "stat")    { Invoke-Stat    -Name    $_nameArg  -TierArg $Tier }
elseif ($cmd -eq "compare") { Invoke-Compare -N1      $_nameArg  -N2 $_name2Arg  -TierArg $Tier }
elseif ($cmd -eq "search")  { Invoke-Search  -Q       $_queryArg -TierArg $Tier }
elseif ($cmd -eq "room")    { Invoke-Room    -RoomNum $_roomArg   -TierArg $Tier }
elseif ($cmd -eq "speed") {
    $inlineNames = if ($MyDefenseLocked) {
        $MyDefenseLocked.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ -ne '' }
    } else { @() }
    $lockedNames = Get-LockedNames -InlineNames $inlineNames
    Invoke-Speed -RoomNum $Room -TopN $Top -TierArg $Tier `
                 -MinSpeedArg $MinSpeed -AvailableOnly $Available.IsPresent -LockedNames $lockedNames
}
elseif ($cmd -eq "offense") { Invoke-Offense -RoomNum $Room -TierArg $Tier -OpponentStr $Opponent -MyTeamStr $MyTeam -LockedStr $MyDefenseLocked -GoalStr $Goal -UserInputStr $UserInput }
elseif ($cmd -eq "multioffense") {
    # Collect only the rooms the user specified
    $roomSpecs = [ordered]@{}
    if ($Room1) { $roomSpecs[1] = $Room1 }
    if ($Room2) { $roomSpecs[2] = $Room2 }
    if ($Room3) { $roomSpecs[3] = $Room3 }
    if ($Room4) { $roomSpecs[4] = $Room4 }
    if ($Room5) { $roomSpecs[5] = $Room5 }
    if ($Room6) { $roomSpecs[6] = $Room6 }

    if ($roomSpecs.Count -eq 0) {
        Write-Host "multioffense: specify at least one room with -Room1 through -Room6." -ForegroundColor Red
        Write-Host "Example: .\msf.ps1 multioffense -Room2 'BM-7R, Knull-5D, ...' -Room4 '...'" -ForegroundColor DarkGray
    } else {
        Invoke-MultiOffense -RoomSpecs $roomSpecs -LockedStr $MyDefenseLocked
    }
}
elseif ($cmd -eq "plan") {
    $_planSub = if ($CharName) { $CharName } elseif ($args.Count -gt 0) { $args[0] } else { 'show' }
    Invoke-Plan -SubCmd $_planSub -RoomNum $Room -CharsStr $Roster -SeasonStr $Query
}
elseif ($cmd -eq "abilities") {
    $abilitiesQuery = if ($Query) { $Query } elseif ($CharName) { $CharName } else { $args[0] }
    Invoke-AbilitySearch -TagOrText $abilitiesQuery
}
elseif ($cmd -eq "sandbox") {
    Invoke-Sandbox -MyTeamStr $MyTeam -OpponentStr $Opponent -TierArg $Tier -ModeArg $Mode -MaxTurns $Turns
}
elseif ($cmd -eq "defense") {
    $r    = Load-Tier -Tier $Tier
    $tIdx = Get-TraitIndex -RosterData $r
    $allRules = 1..6 | ForEach-Object { Get-RoomRules -Room $_ }
    Get-DefenseSuggestions -Roster $r -TraitIndex $tIdx -RoomRulesList $allRules -OffenseLocked @()
}
else {
    if ($cmd) { Write-Host "Unknown command: $cmd" -ForegroundColor Red }
    Show-Help
}
