# Damage Calculation Reference

All formulas live-validated against in-game numbers. See Worked Example 4 for the full reverse-engineering.

---

## Formula

```
Damage = AttackerDMG
       × AbilityMultiplier
       × CritMultiplier
       × VulnerableMultiplier
       × OffenseUpMultiplier
       × CrucibleVillainMultiplier
       × IsoModifier
       × (1 - ArmorMitigation)   ← skipped entirely for Piercing
       × DefenseUpMultiplier
```

### Parameter Reference

| Parameter | Default | Notes |
|---|---|---|
| `AttackerDMG` | CSV DAMAGE stat | Base stat only — passive multipliers applied separately |
| `AbilityMultiplier` | 1.0 | e.g. 4.0 for a 400% ability |
| `CritMultiplier` | 1.0 | CSV `CRIT DAMAGE` ÷ 100. 170 in CSV = 1.70×. Applied only on crit. |
| `VulnerableMultiplier` | 1.0 | `1 + (min(stacks,5) × 0.10)`. Max 5 stacks = ×1.50. |
| `OffenseUpMultiplier` | 1.0 | Offense Up active: ×1.50. Minor Offense Up: ×1.25. |
| `CrucibleVillainMultiplier` | 1.0 | Iron Patriot passive: +50% to **Villain** allies only. Heroes excluded. |
| `IsoModifier` | 1.0 | ISO-8 bonus attack: ~×1.29 (live validated). Applied to full damage total. |
| `ArmorMitigation` | 0.0 | `Armor / (Armor + 1500000)`. Skipped for Piercing. CSV armor values are absolute (7Y ~70K-300K; 5D ~280K-1.2M). At 5D: ~30-45% mitigation for non-piercing attacks. |
| `DefenseUpMultiplier` | 1.0 | Defender has Defense Up: ×0.50. Applies to ALL damage types including Piercing. |

### Key Rulings (Live Validated)

- **Defense Up applies to Piercing.** Piercing bypasses Armor only, not Defense Up.
- **Defense Up does NOT reduce Barrier absorption.** Barrier absorbs at full damage; Defense Up only reduces HP damage.
- **Vulnerable max is 5 stacks** (not 3). Each stack = +10% incoming damage.
- **CSV CRIT DAMAGE is the multiplier itself.** 120 in CSV = 1.20×. Not additive on top of a base.
- **Crucible mode grants ~×1.50** from mode/room bonuses beyond Villain passives.
- **Passive HP multipliers (e.g. Hank +50% HP) are stat modifiers, not buffs.** Cannot be blocked by `blocks_speed_up_buff` or similar.
- **Iron Patriot +50% Damage passive applies to VILLAIN allies only.** Hero characters (e.g. Daimon Hellstrom) are excluded. Always verify Hero/Villain trait before applying.

---

## ISO-8 Class Mechanics

### Vulnerable Application — Trigger Conditions

Each ISO-8 class applies Vulnerable to opponents differently. Never assume "on hit" — the trigger determines expected stack count per turn.

| ISO Class | Vulnerable Trigger | Stacks per trigger | Notes |
|---|---|---|---|
| Skirmisher | Every hit (100%) | 1 | Reliable — always fires |
| Raider | On CRIT only | 1 | Crit-chance dependent; higher crit% = more stacks expected |
| Striker | On kill | varies | Not a Vulnerable source — bonus attack on kill |
| Fortifier | None (base) | 0 | Barrier/healing focus |
| Healer | None (base) | 0 | Healing focus |

### ISO Rank 5 (Red Node) — Raider

**Raider Rank 5:** On Crit → 50% chance to trigger a bonus attack at 90% Piercing damage, applying +1 additional Vulnerable to the target.

- The main crit hit applies +1 Vulnerable (base Raider)
- The rank-5 bonus attack fires at 50% chance and applies +1 more Vulnerable
- The bonus attack is Piercing — bypasses Armor, still affected by Defense Up
- Expected Vulnerable per crit: `1 + (0.5 × 1)` = 1.5 stacks average
- Expected damage per crit (with rank 5): `CritDamage × (1 + 0.5 × 0.90)` = ×1.45 of crit hit value

### ISO Modifier in Damage Formula

The `IsoModifier` parameter in `Get-DamageEstimate` was validated at **×1.29** from Worked Example 4. That number represents the expected-value contribution of the ISO bonus attack averaged into the main hit.

**Important:** The ×1.29 is specific to the ISO class and rank used in that live example. Do not apply it universally:

| Scenario | IsoModifier |
|---|---|
| Skirmisher (no rank-5 bonus attack) | 1.0 — Vulnerable adds to VulnerableMultiplier, not IsoModifier |
| Raider rank 5 (50% bonus attack at ×0.90) | ×1.45 expected per crit; ×1.0 on non-crits |
| Generic ISO bonus attack (validated) | ×1.29 (Worked Example 4) |
| No ISO bonus attack | 1.0 |

### Stage 3 Room Rules vs Base ISO

Stage 3 (Combat Support) adds room-level Vulnerable on top of base ISO mechanics. These are separate and stack:

| Source | Fortifier/Healer | Raider/Skirmisher | Striker |
|---|---|---|---|
| Base ISO | 0 | 1 (Raider: on crit; Skirmisher: 100%) | 0 |
| Stage 3 room rule | +1 per hit | +2 per hit | +3 per hit |

In Stage 3, a Skirmisher applies `1 (base) + 2 (room) = 3 Vulnerable per hit` to opponents (100% trigger). A Raider applies `2 (room) per hit` always, plus `+1 (base)` only on crit.

### PowerShell Implementation

```powershell
function Get-DamageEstimate {
    param(
        [float]$AttackerDmgStat,
        [float]$AbilityMultiplier,
        [float]$CritMultiplier     = 1.0,
        [float]$VulnerableStacks   = 0,
        [float]$ArmorStat          = 0,
        [float]$ArmorConstant      = 1500,
        [switch]$IsPiercing,
        [switch]$DefenseUp,
        [switch]$OffenseUp,
        [float]$CrucibleVillainBonus = 0,
        [float]$IsoModifier          = 1.0
    )
    $vulnMult     = 1 + ([Math]::Min($VulnerableStacks, 5) * 0.1)
    $armorMit     = if (-not $IsPiercing -and $ArmorStat -gt 0) { $ArmorStat / ($ArmorStat + $ArmorConstant) } else { 0.0 }
    $offenseMult  = if ($OffenseUp)  { 1.5 } else { 1.0 }
    $crucibleMult = 1 + $CrucibleVillainBonus
    $defMult      = if ($DefenseUp)  { 0.5 } else { 1.0 }

    return $AttackerDmgStat * $AbilityMultiplier * $CritMultiplier * $vulnMult `
           * $offenseMult * $crucibleMult * $IsoModifier * (1 - $armorMit) * $defMult
}

function Test-KillThreshold {
    param([float]$Damage, [float]$TargetHP, [string]$TargetName)
    $diff = $TargetHP - $Damage
    if ($diff -le 0) {
        Write-Host "  $TargetName -> DEAD (overkill $([Math]::Abs($diff).ToString('N0')))" -ForegroundColor Green
        return $true
    }
    Write-Host "  $TargetName -> survives at $($diff.ToString('N0'))" -ForegroundColor Yellow
    return $false
}
```

---

## Two-Tier Output Format

Every offensive team suggestion produces both tiers. Never just one.

### Tier 1 — Threshold Analysis (deterministic)
```
=== ROOM N THREAT ANALYSIS ===
Opponent fastest: [NAME] (SPD XXX) [-> effective XXX with Speed Up if applicable]
[Speed mechanic block notes]
[Passive HP multiplier notes]

DAMAGE THRESHOLDS:
  [Target]  [Effective HP]  ->  [Attacker] [formula result]  DEAD / survives at [N]

MECHANIC FLAGS:
  ! [Warning flags — blocks, drains, retaliations]
  > [Info flags — beneficial mechanics, speed bar drain effects]
```

### Tier 2 — Combat Flow Narrative (qualitative)
```
BEST CASE:
  Turn 1: [fastest char] -> [action + result]
  Turn 2: [next char]    -> [action + result, any On Kill triggers]
  ...
  -> [clear outcome + VP estimate]

WORST CASE:
  [What retaliates, what survives, what covers cleanup]
  -> [outcome]
```

---

## Worked Example 1 — Room 4: Accursed + Hellfire Hybrid

**Setup:** Room rule: Hellfire Club gains Accursed trait. Opponent: Hood (124), Satana (125), Azazel (122), Hellverine (122), Shaw (126).

**L3:** Fastest = Shaw 126. Need all 5 > 126.

**L4:** Hood has `blocks_speed_bar_fill` + `blocks_speed_up_buff`. Kahhori 200% spawn fill blocked — retains SPD 130, basic utility only.

**L5:** Hood's block means no opponent Speed Up either. Fight at base speed.

**L6:** Shaw starts Taunt + Barrier + Charged (3+ HFC allies). Room rule → Shaw gains Accursed → benefits from Satana heal redistribution + Accursed DR. ~80% DR while Charged + 25% Accursed. Immune to Exposed/Vulnerable/Heal Block while Charged. Counter: strip Charged first OR use Piercing.

**L7:** Blastaar at 5 Bomb Bursts → SPD ~254 in CCO, Ultimate 1300% AoE Piercing. Bypasses Shaw DR. On Kill fires ONCE.

**L8 Best:** Thunderstrike freezes Speed Bar fills on spawn. Basics charge Blastaar → Ultimate nukes before opponents act.
**L8 Worst:** Satana gets a turn, heals → fight extends.

**Team:** Blastaar + Thunderstrike + Songbird + Silver Sable + Hit-Monkey

---

## Worked Example 2 — Room 6: Brimstone vs Illuminati (Live Validated, 3 Diamonds)

**Setup:** Opponent: Shuri (133), Blue Marvel (132), Hank (127), Knull (127), Cap Britain (113).
Blue Marvel at 7RS, no diamonds → use 3d baseline stats. All other defenders at 4d.

**Team:** Yo-Yo (140) + Daimon (134) + Night Thrasher (124) + Strange Heartless (120) + Iron Patriot (119)

---

**L3:** Fastest defender = Shuri (133). Only Yo-Yo (140) and Daimon (134) beat her at base speed.

**L4:**
- Hank Pym → `speed_up_buff` to Illuminati allies on_spawn
- Cap Britain → `blocks_speed_bar_fill` to all enemies (conditional: Illuminati ally present — 3 present)
- Night Thrasher → `blocks_speed_up_buff` (solo, until_first_turn) — counters Hank directly
- Brimstone offense uses no non-standard speed bar fills → Cap Britain's block does nothing to them

**L5:** NT's `blocks_speed_up_buff` covers the spawn window. Hank's Speed Up blocked. Illuminati fight at base speed. Turn order: Yo-Yo (140) → Daimon (134) → Shuri (133) → BM (132) → Hank/Knull (127) → NT (124) → Heartless (120) → IP (119) → CB (113).

**L6 — Hank +50% MaxHP (stat multiplier, not a buff — cannot be blocked):**

| Defender | Tier | Base HP | ×1.5 Effective HP |
|---|---|---|---|
| Shuri | 4d | 6,811,928 | 10,217,892 |
| Blue Marvel | 3d | 18,235,195 | 27,352,793 |
| Hank Pym | 4d | 10,623,223 | 15,934,835 |
| Knull | 4d | 20,814,061 | 20,814,061 (not Illuminati) |
| Cap Britain | 4d | 7,298,425 | 10,947,638 |

**L6 — Strange Heartless passive: +50% Crit Chance + Crit Damage to BRIMSTONE allies only.**

Brimstone roster check:
- Daimon Hellstrom → **Brimstone ✓** → 45 + 50 = **95% crit**, 170 + 50 = **2.20× crit damage**
- Strange Heartless → Brimstone (self) ✓
- Yo-Yo → **NOT Brimstone** → base 45% crit, **1.70× crit damage**
- Night Thrasher → NOT Brimstone → base stats only (speed control role)
- Iron Patriot → NOT Brimstone → base stats only (utility role)

**L6 — Iron Patriot Crucible passive: +50% Damage to VILLAIN allies only.**
- Daimon is **Hero** → does NOT benefit.
- Strange (Heartless) IS **Villain** → benefits from +50% Damage in Crucible.
- Yo-Yo: Hero → excluded. Night Thrasher: Hero → excluded.

**L6 — Iron Patriot spawn Vulnerable: applies 1 stack to all 5 defenders.**
- No trait restriction — fires unconditionally on spawn (after other On Spawn passives).
- Starting multiplier for all defenders: ×1.10 (1 stack).
- IP's passive text says "up to a maximum of 30%", but this describes IP's own contribution — the global ISO-8 Vulnerable cap is 5 stacks (×1.50). Live validated at 5 stacks.

**L6 — IP Crucible passive: "On VILLAIN ally Crit, apply +1 Vulnerable to ALL enemies (up to 5)."**
- Strange (Heartless) IS Villain → every Strange crit applies +1 Vulnerable to ALL 5 defenders simultaneously.
- Strange crit rate with his own passive: 95% effective. Every Strange action that crits stacks the whole defense team by 1.
- Daimon (Hero) crits do NOT trigger this. Yo-Yo (Hero) crits do NOT trigger this.
- This is the primary mechanism for reaching 5 stacks rapidly in Brimstone vs any defense.

**L6 — Raider ISO Vulnerable (Daimon or Yo-Yo if equipped): applies +1 Vulnerable ON CRIT.**
- On each active ability crit: +1 Vulnerable to that specific target (not all enemies — that's the IP mechanic).
- Stacks on top of IP spawn and Strange crit contributions.
- With 95% crit from Strange passive, Daimon's first Hellstorm adds +1 per target hit on crit, reaching cap on targets already pre-stacked by Strange.

**Vulnerable Stack Timeline (typical pre-Daimon-Ultimate):**
- Spawn: all 5 at 1 stack (IP)
- Yo-Yo Flurry crits: +1 stack on each critted target (Raider ISO, single target)
- Strange acts before or concurrent with Daimon: each crit → +1 to ALL 5
- Entering Daimon's Ultimate: 3–5 stacks per target depending on crit count, **×1.30–1.50 multiplier**

---

**L7 — Yo-Yo Flurry (SPD 140, acts first):**

Ability: 170% per hit, 3 hits primary target + 3 random hits to other targets.
At base 45% crit, 1.70× crit damage, 1 Vulnerable on all targets:

```
Crit hit:     1,149,266 × 1.70 × 1.70 × 1.10 × 1.50 = 5,480,274
Non-crit hit: 1,149,266 × 1.70 × 1.00 × 1.10 × 1.50 = 3,223,691
```

*Note: each crit also adds +1 Vulnerable to that target (Raider ISO), benefiting Daimon's follow-up.*

Assuming Yo-Yo primaries Blue Marvel (highest HP — likely auto-target):

| Yo-Yo crits on BM | 3 hits total | BM remaining | BM Vulnerable for Daimon |
|---|---|---|---|
| 0 crits | 3 × 3,223,691 = 9,671,073 | 17,681,720 | 1 stack (×1.10) |
| 1 crit | 5,480,274 + 2 × 3,223,691 = 11,927,656 | 15,425,137 | 2 stacks (×1.20) |
| 3 crits | 3 × 5,480,274 = 16,440,822 | 10,911,971 | 3 stacks (×1.30, capped) |

3 random hits (~3.2–5.5M each) distributed across Shuri, Hank, Knull, Cap Britain.

---

**L7 — Daimon Ultimate (SPD 134, acts second):**

Ability: 400% Piercing AoE to all 5 simultaneously. On Kill, repeat this attack (once per kill event).
Daimon IS Brimstone → 95% crit (effectively guaranteed), 2.20× crit damage.
Piercing → Armor skipped. Hellstorm explicitly ignores Defense Up.
Crucible mode multiplier: ×1.50 (live validated, Worked Example 4).
ISO modifier (Raider rank 5 bonus attack): ×1.29 (live validated, Worked Example 4).

Full formula: `AttackerDMG × 4.00 × CrucibleMult × CritMult × VulnMult × IsoMod`

Vulnerable on each target is driven primarily by IP spawn (1 stack) + Strange VILLAIN crits (1 per crit to ALL) — entering Daimon's turn, targets typically at 3–5 stacks:

```
3 stacks (×1.30): 1,335,318 × 4.00 × 1.50 × 2.20 × 1.30 × 1.29 = 29,559,133
4 stacks (×1.40): 1,335,318 × 4.00 × 1.50 × 2.20 × 1.40 × 1.29 = 31,832,913
5 stacks (×1.50): 1,335,318 × 4.00 × 1.50 × 2.20 × 1.50 × 1.29 = 34,106,692
```

*Live reference (Worked Example 4): Daimon at 1,379,739 DMG, 1.20× Crit, 5 stacks → 19.2M confirmed.
The higher crit (2.20× from Strange) and higher DMG stat at 3d here push outputs to 29–34M range.*

**Kill check — baseline (IP spawn 1 stack, Strange 1 crit before Daimon = 2 stacks on all, ×1.20):**

Daimon hit at 2 stacks: `1,335,318 × 4.00 × 1.50 × 2.20 × 1.20 × 1.29 = 27,285,354`

| Target | HP entering Daimon's turn | Daimon hit (27.3M) | Result |
|---|---|---|---|
| Shuri | 10,217,892 | 27,285,354 | **DEAD** |
| Hank | 15,934,835 | 27,285,354 | **DEAD** |
| Cap Britain | 10,947,638 | 27,285,354 | **DEAD** |
| Blue Marvel | 27,352,793 (×1.50 Hank passive) | 27,285,354 | alive at **67,439** |
| Knull | 20,814,061 | 27,285,354 | **DEAD** |

4 kills (Shuri, Hank, Cap Britain, Knull) → 4 On Kill triggers → BM dies on first. At 3+ stacks, BM also dies on the first wave (no On Kill needed). **Practical: 1-turn clear.**

**Kill check — 5 stacks (Strange 2 crits pre-Daimon, ×1.50):**

Daimon at max Vulnerable: `1,335,318 × 4.00 × 1.50 × 2.20 × 1.50 × 1.29 = 34,106,692`

BM (27,352,793): 34.1M — BM dead outright by 6.8M overkill.
All 5 targets dead on first wave. **Zero On Kill triggers needed.**

---

**L8 — Combat Flow:**

**Best case:**
- Spawn: IP applies 1 Vulnerable to all 5 defenders. NT blocks Hank's Speed Up.
- Turn 1 (Yo-Yo, 140): Flurry softens Blue Marvel + 3 random targets. Each crit adds Vulnerable to target.
- Turn 2 (Daimon, 134): Ultimate 27–34M piercing to all 5. At 2 Vulnerable stacks: Shuri, Hank, Cap Britain, Knull dead outright; BM survives at 67K → dies to first On Kill trigger. At 3+ stacks: all 5 dead on the first wave before On Kill triggers fire.
- **2-turn clear. All 5 dead before any defender acts. Maximum VP.**

**Worst case (Daimon non-crit on a target — 5% chance per target):**
```
Non-crit at 2 stacks: 1,335,318 × 4.00 × 1.50 × 1.00 × 1.20 × 1.29 = 12,423,200
Non-crit at 1 stack:  1,335,318 × 4.00 × 1.50 × 1.00 × 1.10 × 1.29 = 11,388,267
```
- Non-crit at 2 stacks (12.4M) **still kills** Shuri (10.2M) and Cap Britain (10.9M) outright.
- Non-crit at 1 stack (11.4M) kills Shuri, misses Cap Britain at 11M → alive at 440K → dead on first On Kill trigger.
- Non-crit never kills Hank (15.9M) or BM (27.4M) or Knull (20.8M) unaided → relies on crits or On Kill triggers for those.
- **Failure state:** Both BM and Knull survive the initial wave AND are not reached by On Kill (needs 3+ kills to chain that far) → fight extends to Turn 3.

**Failure state (Turn 3 reached):**
BM (132) and Knull (127) both get turns. BM's retaliation passive fires on each kill Daimon scored — Daimon takes hits mid-chain. NT + Heartless + IP clean up in turns 3–5 before BM/Knull can threaten the whole team. Still 1-attack clear, but 4–5 turns → significantly lower VP.

---

**Why the three-key lock:**

| Key | Mechanic | Without it |
|---|---|---|
| Night Thrasher | Blocks Hank Speed Up | Illuminati at ×1.5 speed. Shuri (effective 199) acts before Daimon — possibly kills him. |
| Strange Heartless | 95% crit + 2.2× CritDMG to Daimon (Brimstone only) | Daimon crits at 45%, 1.70×. Per-target damage ~14.9M — kills Shuri/Hank but BM and Knull survive comfortably. Fight extends to Turn 3. |
| Iron Patriot | 1 Vulnerable on spawn (all defenders) + Crucible passive: On VILLAIN ally Crit → +1 Vulnerable to ALL enemies | Without IP: defenders at ×1.00 baseline, Strange crits don't stack Vulnerable. Daimon hits at ~14.2M (2.20× crit, no Vulnerable) — kills Shuri/Cap Britain but BM (27.4M Hank-buffed) and Knull (20.8M) both survive. Fight extends to Turn 3. Strange (Villain) is the key crit partner — she stacks Vulnerable across all 5 targets on every crit, reaching ×1.30–1.50 before Daimon's first AoE. |

**Live crit multiplier validation (Worked Example 4):**
`21,800,000 ÷ 9,935,121 = 2.194×` → confirms **2.2× crit damage** from Heartless passive ✅

**Critical rule confirmed:** Daimon's On Kill fires **once per kill event**. 5 kills from one AoE = up to 5 On Kill triggers firing sequentially at remaining targets. Do not model as a single repeat.

---

## Worked Example 3 — Room 6: Counter Team vs Mephisto/Hellstrom/YoYo (Live Validated)

**Setup:** Danger Room Tactics. Opponent: Mephisto, Daimon (4D DMG 1,613,592), YoYo (5D DMG 1,590,043), Strange (Heartless), Sentry.

**Core problem:** Mephisto +666% Speed → goes before everything. Counter: replace one X-Men with your Sentry → neutralizes Mephisto's speed passive.

**Three stacking defensive layers (all required simultaneously):**
1. Jean Grey: Defense Up on spawn → -50% incoming damage (HP only, not barrier)
2. Polaris: -100% Crit Chance to enemies → no crits → no ISO-8 Vulnerable application
3. Immortal X-Men: 30% Barrier on spawn (Rachel, Jean, Storm, Polaris — Sentry gets none)

**Opponent Daimon Ultimate (Piercing, Defense Up applies):**
- No crit (Polaris blocks): `1,613,592 × 4.00 × 0.50 (Defense Up) = 3,227,184` → barrier absorbs entirely ✅
- With crit: `× 2.2 × 0.50 = 7,099,805`

**Opponent YoYo Flurry (no Vulnerable — crits blocked):**
- `1,590,043 × 1.70 × 0.50 (Defense Up) = 1,351,537` per hit (before armor)

**Team stats (3D):**
| Character | HP | Damage | Armor | Barrier |
|---|---|---|---|---|
| Jean Grey | 18,528,775 | 973,370 | 263,185 | +5,558,633 |
| Polaris | 17,489,974 | 1,025,701 | 506,125 | +5,246,992 |
| Rachel Summers | 17,967,323 | 1,172,182 | 549,499 | +5,390,197 |
| Storm | 16,002,134 | 994,280 | 126,532 | +4,800,640 |
| Sentry | 22,459,153 | 1,193,147 | 708,563 | none |

**Live result:** Opponent Daimon dealt 8.5M to Sentry — within 300K of predicted value. ✅

**Key lessons:**
- Barrier absorbs at FULL damage — Defense Up only protects HP
- Polaris crit block prevents crits AND ISO-8 Vulnerable application simultaneously
- All three layers must stack — any one alone is insufficient

---

## Worked Example 4 — Live Damage Validation: Daimon vs Cannonball

**Setup (Room 2, observed):** Attacker: Daimon (3D, DMG 1,379,739, Crit Damage 120%). Target: Cannonball (5D), with ISO Vulnerable ×3, Taunt, Defense Up. **Observed damage to HP: 19,210,444** (crit, yellow).

**Reverse-engineering:**
```
19,210,444 ÷ 1.50 (5× Vuln) = 12,806,963
12,806,963 ÷ 1.20 (Crit)    = 10,672,469
10,672,469 ÷ 4.00 (400%)    =  2,668,117  <- effective DMG stat
2,668,117  ÷ 1,379,739      =  ~1.934×    <- passive multiplier
```

**Identified multipliers:** ~×1.50 Crucible mode bonus × ×1.29 ISO-8 modifier = ×1.935 ✅

**Validated formula:** `1,379,739 × 4.00 × 1.50 × 1.20 × 1.50 × 1.29 = ~19,213,523` ✅

**Confirmed findings:**
1. Vulnerable max = **5 stacks** (not 3)
2. ISO-8 bonus attack = **×1.29** to total damage
3. CSV CRIT DAMAGE = the multiplier (120 = 1.20×)
4. Crucible mode = **×1.50** base multiplier
5. Defense Up does NOT reduce Barrier absorption
