# patch-key-effects.ps1
# Sets precise effects[] for characters where auto-parser can't get it right
# (trait-filtered conditionals, implicit targets, etc.)
# Run this AFTER parse-ability-effects.ps1

$jsonPath = Join-Path $PSScriptRoot "data\character_abilities.json"
$jsonRaw  = Get-Content $jsonPath -Raw -Encoding UTF8
$jsonObj  = $jsonRaw | ConvertFrom-Json

function Set-AbilityBasic {
    # Replaces the basic ability's name + damage_hits when auto-parser assigns the passive as basic
    param([object]$JsonObj, [string]$CharName, [string]$AbilityName, [int]$Hits, [bool]$IsPiercing = $false)
    $c = $JsonObj.characters | Where-Object { $_.character -eq $CharName }
    if (-not $c) { Write-Host "NOT FOUND: $CharName" -ForegroundColor Red; return }
    $ab = $c.abilities.basic
    if (-not $ab) { Write-Host "NO BASIC FOR $CharName" -ForegroundColor Red; return }
    $ab | Add-Member -NotePropertyName 'name' -NotePropertyValue $AbilityName -Force
    $hitObjs = 1..$Hits | ForEach-Object {
        [PSCustomObject]@{ pct = 3.0; target = 'primary'; is_piercing = $IsPiercing }
    }
    $ab | Add-Member -NotePropertyName 'damage_hits' -NotePropertyValue @($hitObjs) -Force
    Write-Host "  Fixed basic: $CharName -> $AbilityName ($Hits hits)" -ForegroundColor Green
}

function Set-AbilityEffects {
    param([object]$JsonObj, [string]$CharName, [string]$Slot, [array]$Effects)
    $c = $JsonObj.characters | Where-Object { $_.character -eq $CharName }
    if (-not $c) { Write-Host "NOT FOUND: $CharName" -ForegroundColor Red; return }
    $ab = $c.abilities.$Slot
    if (-not $ab) { Write-Host "NO SLOT $Slot FOR $CharName" -ForegroundColor Red; return }

    $effObjs = $Effects | ForEach-Object {
        $h = $_
        $props = [ordered]@{}
        $arrayKeys = @('include_traits','exclude_traits','include_traits_all','exclude_traits_all')
        foreach ($k in @('type','name','target','duration','stacks','include_traits','exclude_traits','include_traits_all','exclude_traits_all','condition_note')) {
            if ($h.ContainsKey($k) -and $null -ne $h[$k]) {
                $v = $h[$k]
                if ($k -in $arrayKeys -and @($v).Count -eq 0) { continue }
                $props[$k] = $v
            }
        }
        [PSCustomObject]$props
    }
    $ab | Add-Member -NotePropertyName 'effects' -NotePropertyValue @($effObjs) -Force
    Write-Host "  Patched: $CharName.$Slot ($($effObjs.Count) effects)" -ForegroundColor Green
}

function Set-AbilityHealHits {
    param([object]$JsonObj, [string]$CharName, [string]$Slot, [array]$HealHits)
    $c = $JsonObj.characters | Where-Object { $_.character -eq $CharName }
    if (-not $c) { Write-Host "NOT FOUND: $CharName" -ForegroundColor Red; return }
    $ab = $c.abilities.$Slot
    if (-not $ab) { Write-Host "NO SLOT $Slot FOR $CharName" -ForegroundColor Red; return }

    $healObjs = $HealHits | ForEach-Object {
        $h = $_
        $props = [ordered]@{}
        foreach ($k in @('target','heal_pct')) {
            if ($h.ContainsKey($k) -and $null -ne $h[$k]) { $props[$k] = $h[$k] }
        }
        [PSCustomObject]$props
    }
    $ab | Add-Member -NotePropertyName 'heal_hits' -NotePropertyValue @($healObjs) -Force
    Write-Host "  Patched heal_hits: $CharName.$Slot ($($healObjs.Count) heals)" -ForegroundColor Green
}

# ── CANNONBALL ────────────────────────────────────────────────────────────────
# Blazing Barrage (basic): primary+adjacent → Offense Down + Slow
Set-AbilityEffects $jsonObj 'CANNONBALL' 'basic' @(
    @{ type='debuff'; name='Offense Down'; target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Slow';         target='all_enemies'; duration=2 }
)
# Broadside (special): AoE with crucible 3+NM conditional lockdown
Set-AbilityEffects $jsonObj 'CANNONBALL' 'special' @(
    @{ type='debuff'; name='Offense Down';  target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Blind';         target='all_enemies'; duration=1; condition_note='Crucible 3+ NM' }
    @{ type='debuff'; name='Trauma';        target='all_enemies'; duration=1; condition_note='Crucible 3+ NM' }
    @{ type='debuff'; name='Ability Block'; target='all_enemies'; duration=1; include_traits_all=@('Mythic','Protector'); condition_note='Crucible 3+ NM -- Mythic Protector only (e.g. Mephisto)' }
    @{ type='debuff'; name='Stun';          target='all_enemies'; duration=1; include_traits=@('Protector'); exclude_traits=@('Mythic'); condition_note='Crucible 3+ NM -- Protector role, non-Mythic' }
    @{ type='buff';   name='Immunity';      target='all_allies';  duration=2; include_traits=@('NEW MUTANT');      condition_note='Crucible 3+ NM -- self + NM allies' }
)
# Blast Field (ultimate): Stun to primary, then AoE damage
Set-AbilityEffects $jsonObj 'CANNONBALL' 'ultimate' @(
    @{ type='debuff'; name='Stun'; target='primary'; duration=1 }
)

# ── BLUE MARVEL ───────────────────────────────────────────────────────────────
# Dark Matter Destruction (ultimate): Disrupted + Trauma AoE (on defense = all enemies)
Set-AbilityEffects $jsonObj 'BLUE MARVEL' 'ultimate' @(
    @{ type='debuff'; name='Disrupted'; target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Trauma';    target='all_enemies'; duration=1 }
)

# ── HELLVERINE ────────────────────────────────────────────────────────────────
# Hellfire Claws (basic): Defense Down to primary
Set-AbilityEffects $jsonObj 'HELLVERINE' 'basic' @(
    @{ type='debuff'; name='Defense Down'; target='primary'; duration=2 }
)
# Demon Fire (ultimate): AoE debuffs
Set-AbilityEffects $jsonObj 'HELLVERINE' 'ultimate' @(
    @{ type='debuff'; name='Defense Down';  target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Trauma';        target='all_enemies'; duration=1 }
    @{ type='debuff'; name='Ability Block'; target='all_enemies'; duration=1 }
    @{ type='debuff'; name='Disrupted';     target='all_enemies'; duration=2 }
)

# ── ODIN ──────────────────────────────────────────────────────────────────────
# Gungnir's Onslaught (basic): AoE Piercing — no direct effects
Set-AbilityEffects $jsonObj 'ODIN' 'basic' @()
# Odin Sleep (special): flip negatives (cleanse), Heal 50% MaxHP all allies,
#   OffUp+DefUp+SpeedUp+Immunity 2T to all allies
Set-AbilityHealHits $jsonObj 'ODIN' 'special' @(
    @{ target='all_allies'; heal_pct=50 }
)
Set-AbilityEffects $jsonObj 'ODIN' 'special' @(
    @{ type='cleanse';  name='Cleanse';     target='all_allies' }
    @{ type='buff';     name='Offense Up';  target='all_allies'; duration=2 }
    @{ type='buff';     name='Defense Up';  target='all_allies'; duration=2 }
    @{ type='buff';     name='Speed Up';    target='all_allies'; duration=2 }
    @{ type='buff';     name='Immunity';    target='all_allies'; duration=2 }
)
# Rune Strike (ultimate): Disrupted + Slow to all enemies
Set-AbilityEffects $jsonObj 'ODIN' 'ultimate' @(
    @{ type='debuff'; name='Disrupted'; target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Slow';      target='all_enemies'; duration=2 }
)

# ── THE HOOD ─────────────────────────────────────────────────────────────────
# Hellish Munitions (basic): Piercing to primary — no direct effects listed
Set-AbilityEffects $jsonObj 'THE HOOD' 'basic' @()

# ── AZAZEL ───────────────────────────────────────────────────────────────────
# Tailored Strikes (special): Bleed to all + Blind to primary
Set-AbilityEffects $jsonObj 'AZAZEL' 'special' @(
    @{ type='debuff'; name='Bleed'; target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Blind'; target='primary';     duration=1 }
)

# ── SATANA ───────────────────────────────────────────────────────────────────
# Need to look at her actual ability text — placeholder
# Set-AbilityEffects $jsonObj 'SATANA' 'special' @(...)

# ── WOLFSBANE ────────────────────────────────────────────────────────────────
# Beast Within (special): Counter to NM allies, Bleed+Heal Block to all enemies
Set-AbilityEffects $jsonObj 'WOLFSBANE' 'special' @(
    @{ type='buff';   name='Counter';    target='all_allies';  duration=2; include_traits=@('NEW MUTANT') }
    @{ type='debuff'; name='Bleed';      target='all_enemies'; duration=2; stacks=2 }
    @{ type='debuff'; name='Heal Block'; target='all_enemies'; duration=2 }
)

# ── WARLOCK ──────────────────────────────────────────────────────────────────
# placeholder — auto-parser handled his abilities

# ── SUNSPOT ──────────────────────────────────────────────────────────────────
# Heatstroke (special) and Solar Burst (ultimate) — auto-parser handled

# ── OLD MAN LOGAN ─────────────────────────────────────────────────────────────
# Auto-parser assigns passive "Better with Age" as basic — fix it
Set-AbilityBasic $jsonObj 'OLD MAN LOGAN' 'Wasteland Strike' 1 $false
# Wasteland Strike (basic): Disrupted to primary
Set-AbilityEffects $jsonObj 'OLD MAN LOGAN' 'basic' @(
    @{ type='debuff'; name='Disrupted'; target='primary'; duration=2 }
)
# Logan's Fury (special): Stun primary + 2 Bleed to all (chain), self Deathproof+Immunity+Safeguard
Set-AbilityEffects $jsonObj 'OLD MAN LOGAN' 'special' @(
    @{ type='debuff'; name='Stun';       target='primary';     duration=1 }
    @{ type='debuff'; name='Bleed';      target='all_enemies'; duration=2; stacks=2 }
    @{ type='buff';   name='Deathproof'; target='self';        duration=2; stacks=2 }
    @{ type='buff';   name='Immunity';   target='self';        duration=2 }
    @{ type='buff';   name='Safeguard';  target='self';        duration=2 }
)
# Still the Best. (ultimate): AoE 2 Bleed + Defense Down + Disrupted + Trauma + Ability Block highest Damage
Set-AbilityEffects $jsonObj 'OLD MAN LOGAN' 'ultimate' @(
    @{ type='debuff'; name='Bleed';         target='all_enemies'; duration=2; stacks=2 }
    @{ type='debuff'; name='Defense Down';  target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Disrupted';     target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Trauma';        target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Ability Block'; target='primary';     duration=2; condition_note='Highest Damage enemy (simplified to primary)' }
)

# ── BLACK KNIGHT ──────────────────────────────────────────────────────────────
# Flesh Wound (basic): clears 1 positive from primary + self Deflect — no direct debuffs
Set-AbilityEffects $jsonObj 'BLACK KNIGHT' 'basic' @()
# None Shall Pass (special): cleanse allies + Ability Block primary + Speed Up + Immunity + Taunt + Safeguard self
Set-AbilityEffects $jsonObj 'BLACK KNIGHT' 'special' @(
    @{ type='cleanse'; name='Cleanse';       target='all_allies' }
    @{ type='debuff';  name='Ability Block'; target='primary';    duration=1 }
    @{ type='buff';    name='Speed Up';      target='self';       duration=2 }
    @{ type='buff';    name='Immunity';      target='self';       duration=2 }
    @{ type='buff';    name='Taunt';         target='self';       duration=2 }
    @{ type='buff';    name='Safeguard';     target='self';       duration=2 }
)
Set-AbilityHealHits $jsonObj 'BLACK KNIGHT' 'special' @(
    @{ target='self'; heal_pct=20 }
)
# 'Tis but a Slash (ultimate): Defense Up all allies + Offense Up BRAWLER allies
Set-AbilityEffects $jsonObj 'BLACK KNIGHT' 'ultimate' @(
    @{ type='buff'; name='Defense Up'; target='all_allies'; duration=2 }
    @{ type='buff'; name='Offense Up'; target='all_allies'; duration=2; include_traits=@('Brawler'); condition_note='BRAWLER allies only' }
)

# ── DAKEN ─────────────────────────────────────────────────────────────────────
# Claw and Fang (basic): no standalone debuff effects (flip Stealth in damage)
Set-AbilityEffects $jsonObj 'DAKEN' 'basic' @()
# Can't Run, Can't Hide (special): 2 Bleed + Slow to all enemies + Immunity self
Set-AbilityEffects $jsonObj 'DAKEN' 'special' @(
    @{ type='debuff'; name='Bleed'; target='all_enemies'; duration=1; stacks=2 }
    @{ type='debuff'; name='Slow';  target='all_enemies'; duration=2 }
    @{ type='buff';   name='Immunity'; target='self';     duration=2 }
)
# Cut to Pieces (ultimate): 2 Bleed to primary + adjacent (primary for simplicity)
Set-AbilityEffects $jsonObj 'DAKEN' 'ultimate' @(
    @{ type='debuff'; name='Bleed'; target='all_enemies'; duration=2; stacks=2 }
)

# ── EMMA FROST ────────────────────────────────────────────────────────────────
# Diamond Form (special): cleanse all allies + Immunity MUTANT+VILLAIN allies + Slow all enemies + Charged self
Set-AbilityEffects $jsonObj 'EMMA FROST' 'special' @(
    @{ type='cleanse'; name='Cleanse';  target='all_allies' }
    @{ type='buff';    name='Immunity'; target='all_allies'; duration=2; include_traits_all=@('Mutant','Villain') }
    @{ type='debuff';  name='Slow';     target='all_enemies'; duration=2 }
    @{ type='buff';    name='Charged';  target='self';        duration=2 }
)
# Turn the Tables (ultimate): cleanse all enemies (clear positives), Blind primary
Set-AbilityEffects $jsonObj 'EMMA FROST' 'ultimate' @(
    @{ type='debuff'; name='Blind'; target='primary'; duration=1 }
)

# ── KNULL ─────────────────────────────────────────────────────────────────────
# Void Slash (basic): 270% Piercing primary+adj + Darkness stacks to primary
Set-AbilityEffects $jsonObj 'KNULL' 'basic' @(
    @{ type='debuff'; name='Darkness'; target='primary'; stacks=1 }
)
# Oblivion Calls (ultimate): 320% Piercing AoE + Slow + Darkness to all enemies
# (parser left junk include_traits from "...to that enemy" text — replace entirely)
Set-AbilityEffects $jsonObj 'KNULL' 'ultimate' @(
    @{ type='debuff'; name='Darkness'; target='all_enemies'; stacks=1 }
    @{ type='debuff'; name='Slow';     target='all_enemies'; duration=2 }
    @{ type='debuff'; name='Trauma';   target='all_enemies'; duration=1 }
)

# ── THANOS (EMPOWERED) ────────────────────────────────────────────────────────
# Infinity Blast (basic): Bleed to primary+adjacent; Counter to self
Set-AbilityEffects $jsonObj 'THANOS (EMPOWERED)' 'basic' @(
    @{ type='debuff'; name='Bleed';   target='all_enemies'; duration=2; condition_note='primary and adjacent targets' }
    @{ type='buff';   name='Counter'; target='self';        stacks=2 }
)
# Time Shift (special): mass flip — no standard effects[] targets; Taunt to Cull Obsidian/COSMIC VILLAIN ally
Set-AbilityEffects $jsonObj 'THANOS (EMPOWERED)' 'special' @(
    @{ type='buff'; name='Taunt'; target='all_allies'; duration=2; include_traits=@('Black Order'); condition_note='Applied to Cull Obsidian ally; falls back to random COSMIC VILLAIN ally' }
)
# Celestial Barrage (ultimate): SB reduce 20% all enemies
Set-AbilityEffects $jsonObj 'THANOS (EMPOWERED)' 'ultimate' @()
# Ultimate Power (passive): always lowers enemy Damage+Armor by 10%; threshold SB fill (unmodeled)
function Add-ThanosEmpPassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'THANOS (EMPOWERED)' }
    if (-not $c) { Write-Host "NOT FOUND: THANOS (EMPOWERED)" -ForegroundColor Red; return }
    $existing = @()
    if ($c.PSObject.Properties['passive_triggers']) { $existing = @($c.passive_triggers) }
    $toAdd = @(
        # Lowers Damage + Armor 10% for all enemies — permanent spawn-time stat reduction
        [PSCustomObject]@{
            when           = 'always'
            action         = 'stat_debuff'
            target         = 'all_enemies'
            value          = @{ Damage = -0.10; Armor = -0.10 }
            condition_note = 'Permanent -10% Damage and Armor to all enemies (applies at spawn)'
            confidence     = 'likely'
        }
        # Threshold trigger: first time self or BO ally drops below 50% → SB+50% + 2 Regen
        [PSCustomObject]@{
            when           = 'on_hp_threshold'
            action         = 'fill_speed_bar'
            target         = 'self'
            value          = 50
            condition_note = 'First time self or BLACK ORDER ally drops below 50% HP (once per fight)'
            confidence     = 'likely'
        }
    )
    foreach ($t in $toAdd) {
        $dupe = $existing | Where-Object {
            [string]$_.when -eq [string]$t.when -and [string]$_.action -eq [string]$t.action
        }
        if (-not $dupe) { $existing += $t }
    }
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($existing) -Force
    Write-Host "  Patched passive_triggers: THANOS (EMPOWERED) ($($existing.Count) triggers)" -ForegroundColor Green
}
Add-ThanosEmpPassiveTriggers $jsonObj

# ── THANOS ────────────────────────────────────────────────────────────────────
# Power Punch (basic): gains 2 Counter (self buff)
Set-AbilityEffects $jsonObj 'THANOS' 'basic' @(
    @{ type='buff'; name='Counter'; target='self'; stacks=2 }
)
# Brutal Assault (special): Offense Down + Taunt to self
Set-AbilityEffects $jsonObj 'THANOS' 'special' @(
    @{ type='debuff'; name='Offense Down'; target='primary'; duration=2 }
    @{ type='buff';   name='Taunt';        target='self';    duration=2 }
)
# Energy Bomb (ultimate): Taunt self (WAR+3SC if HP>50%)
Set-AbilityEffects $jsonObj 'THANOS' 'ultimate' @(
    @{ type='buff'; name='Taunt'; target='self'; duration=2; condition_note='WAR with 3 SHADOW CONCLAVE allies, if HP > 50%' }
)
# Titan Eternal (passive): On Spawn SB+50% (WAR+3SC), On Death → energy for self + COSMIC allies
function Add-ThanosPassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'THANOS' }
    if (-not $c) { Write-Host "NOT FOUND: THANOS" -ForegroundColor Red; return }
    $existing = @()
    if ($c.PSObject.Properties['passive_triggers']) { $existing = @($c.passive_triggers) }
    $toAdd = @(
        [PSCustomObject]@{
            when           = 'on_spawn'
            action         = 'fill_speed_bar'
            target         = 'self'
            value          = 50
            condition_note = 'WAR with 3 SHADOW CONCLAVE allies only'
            confidence     = 'likely'
        }
        [PSCustomObject]@{
            when       = 'on_kill'
            action     = 'grant_energy'
            target     = 'self'
            value      = 1
            confidence = 'likely'
        }
    )
    foreach ($t in $toAdd) {
        $dupe = $existing | Where-Object {
            [string]$_.when -eq [string]$t.when -and [string]$_.action -eq [string]$t.action -and [string]$_.target -eq [string]$t.target
        }
        if (-not $dupe) { $existing += $t }
    }
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($existing) -Force
    Write-Host "  Patched passive_triggers: THANOS ($($existing.Count) triggers)" -ForegroundColor Green
}
Add-ThanosPassiveTriggers $jsonObj

# ── MALEKITH ──────────────────────────────────────────────────────────────────
# Dark Elf Slash (basic): WAR+3SC Blind to primary — no standard effects in base sandbox
Set-AbilityEffects $jsonObj 'MALEKITH' 'basic' @(
    @{ type='debuff'; name='Blind'; target='primary'; duration=1; condition_note='WAR with 3 SHADOW CONCLAVE allies' }
)
# Shadow Sorcery (special): Blind to primary; WAR+3SC: 2 Bleed 2T
Set-AbilityEffects $jsonObj 'MALEKITH' 'special' @(
    @{ type='debuff'; name='Blind'; target='primary'; duration=1 }
    @{ type='debuff'; name='Bleed'; target='primary'; stacks=2; duration=2; condition_note='WAR with 3 SHADOW CONCLAVE allies' }
)
# Svartalfheim Oblivion (ultimate): Heal Block 2T to primary
Set-AbilityEffects $jsonObj 'MALEKITH' 'ultimate' @(
    @{ type='debuff'; name='Heal Block'; target='primary'; duration=2 }
)
# The Accursed (passive): On Spawn Immunity to self + SC allies; On Turn flip Darkness → Offense Up
function Add-MalekithPassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'MALEKITH' }
    if (-not $c) { Write-Host "NOT FOUND: MALEKITH" -ForegroundColor Red; return }
    $existing = @()
    if ($c.PSObject.Properties['passive_triggers']) { $existing = @($c.passive_triggers) }
    $toAdd = @(
        [PSCustomObject]@{
            when = 'on_spawn'; action = 'grant_buff'; target = 'self'
            value = @('Immunity'); duration = 2; confidence = 'likely'
        }
        [PSCustomObject]@{
            when = 'on_spawn'; action = 'grant_buff'; target = 'trait_allies:SHADOW CONCLAVE'
            value = @('Immunity'); duration = 2; confidence = 'likely'
        }
        [PSCustomObject]@{
            when = 'on_turn'; action = 'flip_darkness_to_offense_up'; target = 'self'
            value = 0; condition_note = 'Flips all Darkness stacks on self to Offense Up (WAR+3SC: also SC allies)'
            confidence = 'likely'
        }
    )
    foreach ($t in $toAdd) {
        $dupe = $existing | Where-Object {
            [string]$_.when -eq [string]$t.when -and [string]$_.action -eq [string]$t.action -and [string]$_.target -eq [string]$t.target
        }
        if (-not $dupe) { $existing += $t }
    }
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($existing) -Force
    Write-Host "  Patched passive_triggers: MALEKITH ($($existing.Count) triggers)" -ForegroundColor Green
}
Add-MalekithPassiveTriggers $jsonObj

# ── SYLVIE ────────────────────────────────────────────────────────────────────
# Slashing Fury (basic): flips positives — no standard debuff target; no effects[] entry
Set-AbilityEffects $jsonObj 'SYLVIE' 'basic' @()
# Variant Vendetta (special): Stun + Offense Down to primary; Offense Down to chain targets
Set-AbilityEffects $jsonObj 'SYLVIE' 'special' @(
    @{ type='debuff'; name='Stun';         target='primary';     duration=2 }
    @{ type='debuff'; name='Offense Down'; target='all_enemies'; duration=2 }
)
# Timeless Trickster (ultimate): +1 Slow (stacking) to all; WAR+3SC: +2 Disrupted
Set-AbilityEffects $jsonObj 'SYLVIE' 'ultimate' @(
    @{ type='debuff'; name='Slow';      target='all_enemies'; stacks=1; condition_note='Up to max 3 stacks' }
    @{ type='debuff'; name='Disrupted'; target='all_enemies'; stacks=2; condition_note='WAR with 3 SHADOW CONCLAVE allies, up to max 3' }
)
# Goddess of Mischief (passive): On Turn heal + On Turn mind control random enemy
function Add-SylviePassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'SYLVIE' }
    if (-not $c) { Write-Host "NOT FOUND: SYLVIE" -ForegroundColor Red; return }
    $existing = @()
    if ($c.PSObject.Properties['passive_triggers']) { $existing = @($c.passive_triggers) }
    $toAdd = @(
        [PSCustomObject]@{
            when       = 'on_turn'
            action     = 'heal'
            target     = 'self'
            value      = 5
            condition_note = '+5% per non-minion ASGARDIAN ally (variable — base 5% modeled)'
            confidence = 'likely'
        }
        [PSCustomObject]@{
            when           = 'on_turn'
            action         = 'mind_control_random'
            target         = 'random_enemy'
            value          = 75
            condition_note = 'Random enemy attacks different random enemy +75% DMG (+175% if Loki or Executioner ally)'
            confidence     = 'likely'
        }
    )
    foreach ($t in $toAdd) {
        $dupe = $existing | Where-Object {
            [string]$_.when -eq [string]$t.when -and [string]$_.action -eq [string]$t.action
        }
        if (-not $dupe) { $existing += $t }
    }
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($existing) -Force
    Write-Host "  Patched passive_triggers: SYLVIE ($($existing.Count) triggers)" -ForegroundColor Green
}
Add-SylviePassiveTriggers $jsonObj

# ── HIGH EVOLUTIONARY ─────────────────────────────────────────────────────────
# Perfected Blast (basic): Offense Up self + Offense Down to primary
Set-AbilityEffects $jsonObj 'HIGH EVOLUTIONARY' 'basic' @(
    @{ type='buff';   name='Offense Up';   target='self';    duration=2 }
    @{ type='debuff'; name='Offense Down'; target='primary'; duration=2 }
)
# Unnatural Selection (special): 2 Bleed to all enemies; WAR+3SC flips positives on enemies / negatives on SC allies
Set-AbilityEffects $jsonObj 'HIGH EVOLUTIONARY' 'special' @(
    @{ type='debuff'; name='Bleed'; target='all_enemies'; duration=2; stacks=2 }
)
# Survival of the Fittest (ultimate): cleanse self+SC allies, Defense Down +1 to all enemies
Set-AbilityEffects $jsonObj 'HIGH EVOLUTIONARY' 'ultimate' @(
    @{ type='cleanse'; name='Cleanse';      target='all_allies'; include_traits=@('Shadow Conclave'); condition_note='Self and SHADOW CONCLAVE allies only' }
    @{ type='debuff';  name='Defense Down'; target='all_enemies'; stacks=1; condition_note='+1 stacking' }
)
# Intelligent Designer (passive): On Spawn Defense Up to self + SC allies
# Speed protection: SC allies Speed can only be reduced by Slow (not passive speed_mod)
function Add-HighEvolutionaryPassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'HIGH EVOLUTIONARY' }
    if (-not $c) { Write-Host "NOT FOUND: HIGH EVOLUTIONARY" -ForegroundColor Red; return }
    # Keep existing auto-parsed triggers, add missing ones not covered by parser
    $existing = @()
    if ($c.PSObject.Properties['passive_triggers']) { $existing = @($c.passive_triggers) }
    $toAdd = @(
        # on_spawn Defense Up to self (parser only caught SC allies version)
        [PSCustomObject]@{
            when = 'on_spawn'; action = 'grant_buff'; target = 'self'
            value = @('Defense Up'); duration = 2; confidence = 'likely'
        }
        # Speed protection for self+SC allies: Speed can only be reduced by Slow
        [PSCustomObject]@{
            when = 'always'; action = 'speed_protection'
            target = 'self_and_trait_allies:SHADOW CONCLAVE'; value = 'slow_only'
            condition_note = 'Speed can only be reduced by Slow debuff, not passive speed_mod reductions'
            confidence = 'likely'
        }
    )
    # Deduplicate: skip if same when+action+target already present
    foreach ($t in $toAdd) {
        $dupe = $existing | Where-Object {
            [string]$_.when -eq [string]$t.when -and
            [string]$_.action -eq [string]$t.action -and
            [string]$_.target -eq [string]$t.target
        }
        if (-not $dupe) { $existing += $t }
    }
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($existing) -Force
    Write-Host "  Patched passive_triggers: HIGH EVOLUTIONARY ($($existing.Count) triggers)" -ForegroundColor Green
}
Add-HighEvolutionaryPassiveTriggers $jsonObj

# ── EXECUTIONER ───────────────────────────────────────────────────────────────
# Blood Axe Barrage (basic): Heal Block to primary+adjacent
Set-AbilityEffects $jsonObj 'EXECUTIONER' 'basic' @(
    @{ type='debuff'; name='Heal Block'; target='all_enemies'; duration=2; condition_note='primary and adjacent targets' }
)
# Execute (special): +1 Heal Block to primary (stacking)
Set-AbilityEffects $jsonObj 'EXECUTIONER' 'special' @(
    @{ type='debuff'; name='Heal Block'; target='primary'; stacks=1; condition_note='Up to max 3 stacks' }
)
# Mag Dump (ultimate): Ability Block to primary; WAR+3SC: Ability Block + 2 Trauma to all enemies
Set-AbilityEffects $jsonObj 'EXECUTIONER' 'ultimate' @(
    @{ type='debuff'; name='Ability Block'; target='primary'; duration=2 }
    @{ type='debuff'; name='Ability Block'; target='all_enemies'; duration=2; condition_note='WAR with 3 SHADOW CONCLAVE allies' }
    @{ type='debuff'; name='Trauma';        target='all_enemies'; stacks=2;   condition_note='WAR with 3 SHADOW CONCLAVE allies, up to max 4' }
)
# Behold My Stuff (passive): reactive counterattack when enemy attacks self or SC ally (300%)
# + no_revive_on_kill is on all abilities (flagged in JSON)
function Add-ExecutionerPassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'EXECUTIONER' }
    if (-not $c) { Write-Host "NOT FOUND: EXECUTIONER" -ForegroundColor Red; return }
    $triggers = @(
        [PSCustomObject]@{
            when       = 'on_attacked'
            action     = 'counterattack'
            target     = 'attacker'
            value      = 300
            condition_note = 'When enemy attacks self OR a SHADOW CONCLAVE ally'
            confidence = 'likely'
        }
    )
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($triggers) -Force
    Write-Host "  Patched passive_triggers: EXECUTIONER (1 trigger)" -ForegroundColor Green
}
Add-ExecutionerPassiveTriggers $jsonObj

# ── ECHO ──────────────────────────────────────────────────────────────────────
# Tonfa Bash (special): +2 Evade to self and YOUNG AVENGER allies
Set-AbilityEffects $jsonObj 'ECHO' 'special' @(
    @{ type='buff'; name='Evade'; target='self';        stacks=2; condition_note='Up to max 5' }
    @{ type='buff'; name='Evade'; target='all_allies';  stacks=2; include_traits=@('Young Avenger'); condition_note='YOUNG AVENGER allies only, up to max 5' }
)
# Debilitating Brawl (ultimate): Slow 2T to chain targets; SB reduce if no Slow
Set-AbilityEffects $jsonObj 'ECHO' 'ultimate' @(
    @{ type='debuff'; name='Slow'; target='all_enemies'; duration=2; condition_note='Chain targets (rebound chain 4-6 adjacent)' }
)
# Perfect Mimicry (passive): On Spawn Defense Up to self + YOUNG AVENGER allies
# Add missing passive_triggers: on_spawn Defense Up, reactive counterattack (when enemy attacks YA ally → 250%)
function Add-EchoPassiveTriggers {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'ECHO' }
    if (-not $c) { Write-Host "NOT FOUND: ECHO" -ForegroundColor Red; return }

    $triggers = @(
        [PSCustomObject]@{
            when       = 'on_spawn'
            action     = 'grant_buff'
            target     = 'self'
            value      = @('Defense Up')
            duration   = 2
            confidence = 'likely'
        }
        [PSCustomObject]@{
            when       = 'on_spawn'
            action     = 'grant_buff'
            target     = 'trait_allies:YOUNG AVENGER'
            value      = @('Defense Up')
            duration   = 2
            confidence = 'likely'
        }
        [PSCustomObject]@{
            when           = 'always'
            action         = 'reduce_assist_chance'
            target         = 'all_enemies'
            value          = 100
            condition_note = 'While not Blind (checked at runtime)'
            confidence     = 'likely'
        }
    )

    # Merge: keep any existing triggers that are NOT reduce_assist_chance (already parsed), add new ones
    $existing = @()
    if ($c.PSObject.Properties['passive_triggers']) {
        $existing = @($c.passive_triggers | Where-Object { [string]$_.action -ne 'reduce_assist_chance' })
    }
    $merged = @($existing) + @($triggers)
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($merged) -Force
    Write-Host "  Patched passive_triggers: ECHO (3 triggers)" -ForegroundColor Green
}
Add-EchoPassiveTriggers $jsonObj

# ── ANNIHILUS ─────────────────────────────────────────────────────────────────
# Negative Zone Power (basic): +15% SB fill, CCR-conditional summon
# Decimate and Eradicate (special): flip all positive effects, cannot_be_blocked
# Annihilation Wave (ultimate): clear Deathproof to 0, cannot_be_blocked/dodged (no_revive already parsed)
function Add-AnnihilusPatches {
    param([object]$JsonObj)
    $c = $JsonObj.characters | Where-Object { $_.character -eq 'ANNIHILUS' }
    if (-not $c) { Write-Host "NOT FOUND: ANNIHILUS" -ForegroundColor Red; return }

    # Basic effects: SB fill for self
    Set-AbilityEffects $JsonObj 'ANNIHILUS' 'basic' @(
        @{ type='buff'; name='Speed Bar Fill'; target='self'; condition_note='+15% Speed Bar fill after attack' }
    )

    # Special flags: add cannot_be_blocked
    $spec = $c.abilities.special
    $specFlags = @($spec.flags) + @('cannot_be_blocked')
    $spec | Add-Member -NotePropertyName 'flags' -NotePropertyValue @($specFlags) -Force

    # Special effects: flip all positive effects on all enemies
    Set-AbilityEffects $JsonObj 'ANNIHILUS' 'special' @(
        @{ type='debuff'; name='Flip Positive'; target='all_enemies'; condition_note='Flip all positive effects into negative on all enemies' }
    )

    # Ultimate flags: add cannot_be_blocked, cannot_be_dodged (no_revive_on_kill already auto-parsed)
    $ult = $c.abilities.ultimate
    $ultFlags = @($ult.flags) + @('cannot_be_blocked', 'cannot_be_dodged')
    $ult | Add-Member -NotePropertyName 'flags' -NotePropertyValue @($ultFlags) -Force

    # Ultimate effects: clear all Deathproof before attack, double damage vs DefUp (condition_note)
    Set-AbilityEffects $JsonObj 'ANNIHILUS' 'ultimate' @(
        @{ type='cleanse'; name='Deathproof'; target='all_enemies'; condition_note='Reduce Deathproof count to 0 on all enemies before attack' }
    )

    # Ultimate conditions: double damage vs DefUp targets; +300% bonus vs below 50% HP
    $ult | Add-Member -NotePropertyName 'conditions' -NotePropertyValue @(
        [PSCustomObject]@{ requires='target_has_defense_up';  flags_added=@('double_damage') }
        [PSCustomObject]@{ requires='target_below_50pct_hp';  flags_added=@('bonus_300pct') }
    ) -Force

    # Basic conditions: double damage vs DefUp; CCR active = summon + transfer negatives
    $basic = $c.abilities.basic
    $basic | Add-Member -NotePropertyName 'conditions' -NotePropertyValue @(
        [PSCustomObject]@{ requires='target_has_defense_up';     flags_added=@('double_damage') }
        [PSCustomObject]@{ requires='has_cosmic_control_rod';    flags_added=@('summon_insectoids','transfer_negatives_to_insectoid') }
    ) -Force

    # Confirmed passive_triggers (replaces auto-parsed on_spawn)
    $triggers = @(
        [PSCustomObject]@{
            when           = 'on_spawn'
            action         = 'grant_buff'
            target         = 'self'
            value          = 'Cosmic Control Rod'
            condition_note = 'Once per CRUCIBLE or WAR; grants full CCR passive block'
            confidence     = 'confirmed'
        }
        [PSCustomObject]@{
            when           = 'always'
            action         = 'cosmic_control_rod_effects'
            target         = 'self'
            value          = 'on_enemy_turn_basic,survival_reset,block_bfe,block_mind_control,block_charged,effect_immunity'
            condition_note = 'While CCR active: counter every enemy turn with basic (L7); survive 1 lethal hit (HP=1, heal 100%, clear negatives, clear CCR); block BFE/MC/Charged; immune Stun/Darkness/Bleed/Deathproof/Exhausted/Exposed'
            confidence     = 'confirmed'
        }
        [PSCustomObject]@{
            when           = 'on_kill'
            action         = 'block_max_health_reduce'
            target         = 'all_enemies'
            value          = 'until_end_of_turn'
            condition_note = 'Enemies cannot reduce Max Health of any target until end of Annihilus turn'
            confidence     = 'confirmed'
        }
    )
    $c | Add-Member -NotePropertyName 'passive_triggers' -NotePropertyValue @($triggers) -Force
    Write-Host "  Patched: ANNIHILUS (basic/special/ultimate flags + effects + CCR triggers)" -ForegroundColor Green
}
Add-AnnihilusPatches $jsonObj

Write-Host ""
Write-Host "Saving..." -ForegroundColor Cyan
$out = $jsonObj | ConvertTo-Json -Depth 15
[System.IO.File]::WriteAllText($jsonPath, $out, [System.Text.Encoding]::UTF8)
Write-Host "Done." -ForegroundColor Green
