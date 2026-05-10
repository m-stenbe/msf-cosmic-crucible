# parse-passive-triggers.ps1
# Extracts structured passive triggers from character_abilities.md and stores them
# in character_abilities.json as abilities.passive.triggers[].
# Run AFTER parse-ability-effects.ps1 and AFTER patch-key-effects.ps1.
#
# Trigger schema stored per entry:
#   when:   enemy_spawn | on_spawn | on_spawn_attack | block_window | on_turn | on_kill | on_death | on_attacked | on_enemy_buff | on_team_debuff
#   action: block_buff | grant_buff | heal | heal_cleanse | speed_mod | fill_speed_bar | grant_energy | grant_block_window | attack_highest_speed
#   target: self | all_allies | all_enemies | self_and_allies | random_ally | trait_allies:TRAIT
#   value:  string | string[] | integer  (buff name, buff list, pct, or energy count)
#   confidence: likely | confirmed

param([switch]$Force)

$jsonPath = Join-Path $PSScriptRoot "data\character_abilities.json"
$mdPath   = Join-Path $PSScriptRoot "data\character_abilities.md"

Write-Host "Loading..." -ForegroundColor Cyan
$jsonRaw = Get-Content $jsonPath -Raw -Encoding UTF8
$json    = $jsonRaw | ConvertFrom-Json
$md      = Get-Content $mdPath -Raw -Encoding UTF8

# ── Pattern definitions ───────────────────────────────────────────────────────
# Each pattern fires once per match found in the passive text.
# ValueFn receives the [System.Text.RegularExpressions.Match] and returns the value to store.
# TargetFn (optional) overrides the static Target field.

$BuffNames = 'Defense Up|Offense Up|Speed Up|Immunity|Stealth|Deathproof|Safeguard|Charged|Taunt|Regeneration|Counter|Revive Once|Barrier'

$patterns = @(
    # 1. Enemy cannot spawn with X — blocks opponent's spawn buff
    @{
        Id      = 'enemy_spawn_block'
        Regex   = '(?i)enemy characters? cannot spawn with ([A-Za-z ]+?)[\.\,\n]'
        When    = 'enemy_spawn'
        Action  = 'block_buff'
        Target  = 'all_enemies'
        ValueFn = {
            param($m)
            $raw = $m.Groups[1].Value.Trim()
            @($raw -split ',\s*' | ForEach-Object { ($_ -replace '^\s*and\s+','').Trim() } | Where-Object { $_.Length -gt 1 })
        }
    }

    # 2. On Spawn, gain X [, Y [, and Z]]  (self)
    @{
        Id      = 'on_spawn_gain_self'
        Regex   = '(?i)On Spawn[^,\n]*,\s*[Gg]ain\s+((?:[A-Za-z ]+(?:,\s*|\s+and\s+))*[A-Za-z ]+?)(?:\.|,|\n|for \d|$)'
        When    = 'on_spawn'
        Action  = 'grant_buff'
        Target  = 'self'
        ValueFn = {
            param($m)
            $raw = $m.Groups[1].Value.Trim()
            @($raw -split ',\s*' | ForEach-Object { ($_ -replace '^\s*and\s+','').Trim() } | Where-Object { $_.Length -gt 1 })
        }
    }

    # 3. On Spawn, apply X to [all] [TRAIT] allies
    @{
        Id      = 'on_spawn_grant_allies'
        Regex   = '(?i)On Spawn[^\n]*?[Aa]pply\s+((?:[A-Za-z ]+(?:,\s*|\s+and\s+))*[A-Za-z ]+?)\s+(?:for \d+ turns?\s+)?to (?:self and )?all ([A-Z][A-Z ]+?) allies'
        When    = 'on_spawn'
        Action  = 'grant_buff'
        Target  = 'all_allies'   # overridden by TargetFn
        TargetFn = {
            param($m)
            $trait = $m.Groups[2].Value.Trim().ToUpper()
            "trait_allies:$trait"
        }
        ValueFn = {
            param($m)
            $raw = $m.Groups[1].Value.Trim()
            @($raw -split ',\s*' | ForEach-Object { ($_ -replace '^\s*and\s+','').Trim() } | Where-Object { $_.Length -gt 1 })
        }
    }

    # 4. On Turn/any Turn, heal self for X% of Max Health
    @{
        Id      = 'on_turn_heal_self'
        Regex   = '(?i)On.{0,12}[Tt]urn.{0,50}[Hh]eal (?:self|this character) for (\d+)% of.{0,30}Max Health'
        When    = 'on_turn'
        Action  = 'heal'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 5. On Turn, heal self AND all allies for X% of Max Health
    @{
        Id      = 'on_turn_heal_all'
        Regex   = '(?i)On.{0,12}[Tt]urn.{0,60}[Hh]eal (?:self and all allies|all allies|self and all \w+ allies) for (\d+)% of.{0,30}Max Health'
        When    = 'on_turn'
        Action  = 'heal'
        Target  = 'self_and_allies'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 6. Apply -X% Speed to all enemies (permanent passive — always active, applied at spawn)
    @{
        Id      = 'always_speed_reduce'
        Regex   = '(?i)Apply\s+-(\d+)%\s+Speed\b[^\n]{0,60}all enemies'
        When    = 'always'
        Action  = 'speed_mod'
        Target  = 'all_enemies'
        ValueFn = { param($m) -[int]$m.Groups[1].Value }  # negative = reduction
    }

    # 7. On Kill, heal self for X% of Max Health
    @{
        Id      = 'on_kill_heal'
        Regex   = '(?i)On (?:an enemy )?(?:[Kk]ill|[Dd]eath|dying)[^\n]{0,120}[Hh]eal.{0,30}for (\d+)% of.{0,30}Max Health'
        When    = 'on_kill'
        Action  = 'heal'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 8. On Kill, fill Speed Bar by X%
    @{
        Id      = 'on_kill_speed_fill'
        Regex   = '(?i)On (?:an enemy )?(?:[Kk]ill|[Dd]eath|dying)[^\n]{0,200}fill.{0,30}Speed Bar.{0,25}by (\d+)%'
        When    = 'on_kill'
        Action  = 'fill_speed_bar'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 9. On Kill, generate X Ability Energy
    @{
        Id      = 'on_kill_energy'
        Regex   = '(?i)On (?:an enemy )?(?:[Kk]ill|[Dd]eath|dying)[^\n]{0,200}[Gg]enerat.{0,30}(\d+)\s+(?:\w+ )?Abilit[y|ies] Energy'
        When    = 'on_kill'
        Action  = 'grant_energy'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 10. On attacked, fill Speed Bar by X%
    @{
        Id      = 'on_attacked_speed_fill'
        Regex   = '(?i)(?:On attacked|When.{0,20}attacked).{0,80}fill.{0,30}Speed Bar.{0,25}by (\d+)%'
        When    = 'on_attacked'
        Action  = 'fill_speed_bar'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 11. On Turn, cleanse self (clear all negative effects)
    @{
        Id      = 'on_turn_cleanse_self'
        Regex   = '(?i)On.{0,12}[Tt]urn[^\n]{0,60}[Cc]lear all negative effects on this character'
        When    = 'on_turn'
        Action  = 'cleanse'
        Target  = 'self'
        ValueFn = { param($m) 'self' }
    }

    # 12. When an enemy gains a positive effect → heal self for X%
    @{
        Id      = 'on_enemy_buff_heal'
        Regex   = '(?i)(?:when an? enemy|enemy characters?)[^\n]{0,40}gains? (?:a )?positive effect[^.]{0,300}[Hh]eal (?:self|this character) for (\d+)%'
        When    = 'on_enemy_buff'
        Action  = 'heal'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 13. When an enemy gains a positive effect → fill Speed Bar by X%
    @{
        Id      = 'on_enemy_buff_speed'
        Regex   = '(?i)(?:when an? enemy|enemy characters?)[^\n]{0,40}gains? (?:a )?positive effect[^.]{0,300}fill[^.]{0,30}Speed Bar[^.]{0,20}by (\d+)%'
        When    = 'on_enemy_buff'
        Action  = 'fill_speed_bar'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 14. When this character or an ally gains a negative effect → heal self for X%
    @{
        Id      = 'on_team_debuff_heal'
        Regex   = '(?i)(?:when (?:this character|an? ally)|this character or an? ally)[^\n]{0,40}gains? (?:a )?negative effect[^.]{0,300}[Hh]eal (?:self|this character) for (\d+)%'
        When    = 'on_team_debuff'
        Action  = 'heal'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 15. When this character or an ally gains a negative effect → fill Speed Bar by X%
    @{
        Id      = 'on_team_debuff_speed'
        Regex   = '(?i)(?:when (?:this character|an? ally)|this character or an? ally)[^\n]{0,40}gains? (?:a )?negative effect[^.]{0,300}fill[^.]{0,30}Speed Bar[^.]{0,20}by (\d+)%'
        When    = 'on_team_debuff'
        Action  = 'fill_speed_bar'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 16. Protection block window: +N% Block Chance and +M% Block Amount (capped at X%) for self + trait allies
    #     Fires from On Spawn or conditional Crucible/Battleworld passive. Expires after source takes N turns.
    #     e.g. Eclipse: "If this character has 3 DARING WARRIOR allies, until this character takes their
    #     second Turn, gain +100% Block Chance and +50% Block Amount, up to a maximum of +75%..."
    @{
        Id      = 'spawn_block_window'
        Regex   = '(?is)if this character has (\d+) ([A-Z][A-Z ]+?) allies.{0,300}gain \+(\d+)%\s+Block Chance and \+(\d+)%\s+Block Amount.{0,100}maximum of \+?(\d+)%'
        When    = 'block_window'
        Action  = 'grant_block_window'
        Target  = 'self'
        TargetFn = { param($m) "trait_allies:$($m.Groups[2].Value.Trim().ToUpper())" }
        ValueFn = {
            param($m)
            [PSCustomObject]@{
                conditionTrait    = $m.Groups[2].Value.Trim().ToUpper()
                conditionCount    = [int]$m.Groups[1].Value
                blockChanceMod    = [int]$m.Groups[3].Value
                blockAmountMod    = [int]$m.Groups[4].Value
                blockAmountMax    = [int]$m.Groups[5].Value
                expiresAfterTurns = 2
            }
        }
    }

    # 18. On Spawn, apply X to self and all allies (no trait filter)
    #     Distinct from #3 which requires an explicit TRAIT keyword.
    #     e.g. "On Spawn, gain Defense Up for 2 turns and apply Immunity for 2 turns to self and all allies."
    #     e.g. "On Spawn, apply Offense Up for 2 turns and 1 Regeneration to self and all allies."
    @{
        Id      = 'on_spawn_grant_all_allies_untrait'
        Regex   = '(?i)On Spawn[^\n]{0,150}(?:apply|gain)\s+((?:[A-Za-z0-9 ]+(?:,\s*|\s+and\s+))*[A-Za-z0-9 ]+?)\s+(?:for \d+ turns?\s+)?to (?:self and )?all allies(?!\s+with\b)(?!\s+who\b)(?!\s+[A-Z]{2})'
        When    = 'on_spawn'
        Action  = 'grant_buff'
        Target  = 'all_allies'
        ValueFn = {
            param($m)
            $raw = $m.Groups[1].Value.Trim() -replace '^\d+\s+',''   # strip leading stack count e.g. "1 Regeneration"
            @($raw -split ',\s*' | ForEach-Object { ($_ -replace '^\s*and\s+','').Trim() } | Where-Object { $_.Length -gt 1 })
        }
    }

    # 19. On Turn, generate X Ability Energy for self
    #     e.g. "On Turn, generate 2 Ability Energy."
    #     e.g. "On Turn, gain 1 Ability Energy."
    @{
        Id      = 'on_turn_energy_self'
        Regex   = '(?i)On.{0,12}[Tt]urn[^\n]{0,80}(?:generat|gain)\s+(\d+)\s+Abilit[yi]\w* Energy(?:\s+for self|\s*\.|\s*$)'
        When    = 'on_turn'
        Action  = 'grant_energy'
        Target  = 'self'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 20. Reduce Speed Bar of all enemies by X% (passive, fires on own turn)
    #     e.g. "Reduce Speed Bar for all enemies by 2%"
    #     e.g. "Reduce the Speed Bar of all enemies by 25%"
    #     Stored as on_turn since it appears as a standalone passive statement.
    @{
        Id      = 'on_turn_reduce_sb_enemies'
        Regex   = '(?i)Reduce(?:\s+the)?\s+Speed Bar(?:\s+of)?\s+(?:for\s+)?all enemies by (\d+)%'
        When    = 'on_turn'
        Action  = 'reduce_speed_bar'
        Target  = 'all_enemies'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 21. When attacked, gain buff (self)
    #     e.g. "On Attacked, gain +1 Charged, up to a maximum of 5."
    #     e.g. "When this character is attacked, gain +1 Counter + apply Slow to the attacker."
    #     Captures the first buff name after "gain" — stops at punctuation, "up to", or "+"
    @{
        Id      = 'on_attacked_grant_buff'
        Regex   = '(?i)(?:On Attacked|When this character is attacked|When attacked)[^\n]{0,60}(?<!\b\w{20})gain\s+\+?(?:\d+\s+)?([A-Za-z][A-Za-z ]{1,30}?)(?:\s*[\.,\+]|\s+up to|\s+and\s|\s*$)'
        When    = 'on_attacked'
        Action  = 'grant_buff'
        Target  = 'self'
        ValueFn = {
            param($m)
            @($m.Groups[1].Value.Trim())
        }
    }

    # 22. Counterattack passive (self) — triggers when attacked
    #     e.g. "Gain +100% chance to Counterattack."
    #     e.g. "Gain +40% chance to Counterattack + 15% for each VILLAIN ally."
    #     Stored as on_attacked/counterattack so engine checks it when damage is taken.
    @{
        Id      = 'counterattack_self'
        Regex   = '(?i)(?:Gain|have|grants?)\s+\+?(\d+)%\s+(?:chance to )?[Cc]ounterattack(?!\s+to all)'
        When    = 'on_attacked'
        Action  = 'counterattack'
        Target  = 'attacker'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 23. Reduce/lower Assist Chance for all enemies by X% (permanent passive, conditional variants handled at runtime)
    #     e.g. "lower the Assist Chance for all enemies by 100%"
    #     e.g. "lower the Assist Chance for all COSMIC BRAWLER enemies by 100%"
    #     e.g. "Reduce enemy Assist Chance by 100%"
    #     Stored as when=always so engine checks it unconditionally at assist resolution.
    #     Runtime conditions (e.g. "While not Blind", "if 4+ allies") stored in condition_note value field.
    @{
        Id      = 'anti_assist'
        Regex   = '(?i)(?:lower|reduce)\s+(?:the\s+)?(?:enemy\s+)?[Aa]ssist Chance\s+(?:for\s+)?(?:all\s+)?(?:[A-Z][A-Z ]+\s+)?enemies\s+by\s+(\d+)%'
        When    = 'always'
        Action  = 'reduce_assist_chance'
        Target  = 'all_enemies'
        ValueFn = { param($m) [int]$m.Groups[1].Value }
    }

    # 17. On Spawn, attack highest-speed enemy TRAIT for X% damage (+ conditional debuffs)
    #     e.g. Eclipse: "attack the enemy PROTECTOR with the highest Speed for 200% damage +
    #     in CRUCIBLE or BATTLEWORLD, if this character has 3 DARING WARRIOR allies,
    #     apply Trauma for 2 turns and Silence for 2 turns"
    @{
        Id      = 'on_spawn_attack_trait'
        Regex   = '(?is)On Spawn[^>]*>\s*[Bb]efore other characters[^\n]*attack the enemy ([A-Z][A-Z ]+?) with the highest Speed for (\d+)%'
        When    = 'on_spawn_attack'
        Action  = 'attack_highest_speed'
        Target  = 'self'   # overridden by TargetFn
        TargetFn = { param($m) "highest_speed_enemy:$($m.Groups[1].Value.Trim().ToUpper())" }
        ValueFn = {
            param($m)
            [PSCustomObject]@{
                pct              = [int]$m.Groups[2].Value
                conditionTrait   = 'DARING WARRIOR'   # Crucible/Battleworld condition (hardcoded for now)
                conditionCount   = 3
                conditionalEffects = @('Trauma', 'Silence')
                effectDuration   = 2
            }
        }
    }
)

# ── MD parsing helpers ────────────────────────────────────────────────────────

$reNextH2     = [regex]::new('(?m)^## ')
$reAbilHeader = [regex]::new('(?m)^\s{0,4}\*\*([^*]+)\*\*')
$reAbilText   = [regex]::new('(?m)^\s{0,4}\*\*')

function Get-CharMDSection {
    param([string]$CharName, [string]$MD)
    $escaped = [regex]::Escape($CharName)
    $m = [regex]::Match($MD, "(?im)^## $escaped\s*[\(\n]")
    if (-not $m.Success) { $m = [regex]::Match($MD, "(?im)^## $escaped\b") }
    if (-not $m.Success) { return $null }
    $start  = $m.Index
    $nextH2 = $reNextH2.Match($MD, $start + 4)
    $end    = if ($nextH2.Success) { $nextH2.Index } else { $MD.Length }
    return $MD.Substring($start, $end - $start)
}

$reSubSection = [regex]::new('(?m)^(?:---|\s*### )')

function Get-PassiveTextFromSection {
    # Returns the text block of the passive ability (last ability with no energy cost in name)
    # Stops at '---' or '### ' subsection headers (e.g. Empowered forms, alternate forms)
    param([string]$CharSection)

    # Truncate at first subsection separator (--- or ###) so alternate forms don't pollute search
    $subSep = $reSubSection.Match($CharSection)
    $searchIn = if ($subSep.Success) { $CharSection.Substring(0, $subSep.Index) } else { $CharSection }

    $all = $reAbilHeader.Matches($searchIn)
    $lastPassive = $null
    foreach ($ab in $all) {
        $n = $ab.Groups[1].Value.Trim()
        if ($n -notmatch '\(\d+\)' -and $n -ne 'Assist/Counter') { $lastPassive = $ab }
    }
    if (-not $lastPassive) { return $null }
    $textStart  = $lastPassive.Index + $lastPassive.Length
    $nextHeader = $reAbilText.Match($searchIn, $textStart)
    $textEnd    = if ($nextHeader.Success) { $nextHeader.Index } else { $searchIn.Length }
    return $searchIn.Substring($textStart, $textEnd - $textStart)
}

function Extract-Triggers {
    param([string]$PassiveText)
    $results = [System.Collections.Generic.List[object]]::new()
    $seen    = [System.Collections.Generic.HashSet[string]]::new()  # deduplicate by id+value

    foreach ($p in $patterns) {
        $matches = [regex]::Matches($PassiveText, $p.Regex)
        foreach ($m in $matches) {
            $val = & $p.ValueFn $m
            $tgt = if ($p.TargetFn) { & $p.TargetFn $m } else { $p.Target }

            # Deduplicate: same action+value combination
            $dedupeKey = "$($p.When):$($p.Action):$($p.Id):$(($val | Out-String).Trim())"
            if (-not $seen.Add($dedupeKey)) { continue }

            # Skip empty values
            if ($null -eq $val -or ($val -is [array] -and $val.Count -eq 0)) { continue }
            if ($val -is [string] -and $val.Trim() -eq '') { continue }

            $entry = [ordered]@{
                when       = $p.When
                action     = $p.Action
                target     = $tgt
                value      = $val
                confidence = 'likely'
            }
            $results.Add([PSCustomObject]$entry) | Out-Null
        }
    }
    return @($results)
}

# ── Main processing loop ──────────────────────────────────────────────────────
# Triggers are stored at the CHARACTER entry level as passive_triggers[].
# This avoids requiring an abilities.passive slot (the parser doesn't create one).

$updated = 0
$skipped = 0

foreach ($charEntry in $json.characters) {
    $name = $charEntry.character

    # Skip if triggers already present and not forcing
    if (-not $Force -and $charEntry.PSObject.Properties['passive_triggers'] -and
        @($charEntry.passive_triggers).Count -gt 0) {
        $skipped++; continue
    }

    # Find the character's section in MD
    $section = Get-CharMDSection -CharName $name -MD $md
    if (-not $section) { continue }

    # Get passive ability text (last no-energy-cost ability in the section)
    $passiveText = Get-PassiveTextFromSection -CharSection $section
    if (-not $passiveText -or $passiveText.Trim().Length -lt 20) { continue }

    # Extract triggers
    $triggers = @(Extract-Triggers -PassiveText $passiveText)
    if ($triggers.Count -eq 0) { continue }

    $charEntry | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue $triggers -Force
    $updated++
    Write-Host ("  {0,-30} {1} triggers" -f $name, $triggers.Count) -ForegroundColor Green
}

Write-Host ""
Write-Host "Updated $updated characters. Skipped $skipped (already had triggers)." -ForegroundColor Cyan

Write-Host "Saving..." -ForegroundColor Cyan
$out = $json | ConvertTo-Json -Depth 15
[System.IO.File]::WriteAllText($jsonPath, $out, [System.Text.Encoding]::UTF8)
Write-Host "Done." -ForegroundColor Green
