# MSF Cosmic Crucible Helper

A PowerShell CLI for **Cosmic Crucible** — the competitive 6v6 game mode in Marvel Strike Force. Built iteratively over several months as a personal engineering challenge.

---

## The Problem

Cosmic Crucible forces a hard constraint satisfaction problem every season:

- **6 rooms**, each with unique rules that change every season
- **30 characters locked to defense** (5 per room) — permanently removed from your offensive roster
- **3 attack attempts per room**, each team used offensively is permanently consumed
- **Goal**: clear every opponent room in exactly 1 attack to maximize VP

You cannot plan one room in isolation. Every character assigned to defense in room 1 is unavailable for offense in rooms 2–6 — and every team used offensively shrinks the pool further. The tool models this as a global constraint, never room-by-room.

---

## What It Does

```
.\msf.ps1 stat "Daimon Hellstrom" -Tier 5d
.\msf.ps1 compare "Yo-Yo" "Blue Marvel" -Tier 5d
.\msf.ps1 speed -Room 3 -Top 10 -Available -Tier 5d
.\msf.ps1 offense -Room 2 -Opponent "BM-5D, Cannonball-5D, Warlock-5D, Wolfsbane-5D, Sunspot-5D" -Tier 5d
.\msf.ps1 plan show
.\msf.ps1 plan set-defense -Room 1 -Roster "Odin, Hela, Thor, Sif, Valkyrie"
.\msf.ps1 sandbox -MyTeam "Hellverine-4D-Raider, Odin-4D-Raider, Satana-3D-Striker, Hood-3D-Raider, Azazel-3D-Raider" `
                  -Opponent "BM-5D, Cannonball-5D, Warlock-5D, Wolfsbane-5D, Sunspot-5D" -Mode auto
```

---

## Architecture

### The 8-Layer Reasoning Chain

Every offensive team suggestion runs through 8 ordered layers — none are skipped:

| Layer | Name | What it does |
|---|---|---|
| 1 | Stat Filter | Eliminates ~73% of the roster via HP + Damage thresholds |
| 2 | Character Budget | Removes defense-locked and already-used characters (global constraint) |
| 3 | Base Speed | Checks if your team beats the fastest opponent |
| 4 | Speed Mechanics | Flags `blocks_speed_bar_fill` / `blocks_speed_up_buff` mechanics |
| 5 | Effective Speed | Resolves on-spawn Speed Up timing (on_spawn vs until_first_turn) |
| 6 | Team Synergy | Checks passive database for trait-gated stat multipliers and damage bonuses |
| 7 | Damage Threshold | Tests kill potential against effective HP with ISO, Vulnerable stacks, Defense Up |
| 8 | Combat Flow | Outputs best-case sweep AND worst-case counterattack/revive/threshold scenarios |

### Modules

| Module | Purpose |
|---|---|
| `Stats.psm1` | CSV loading, manual header parsing (PS 5.1 BOM bug workaround), tier scaling, stat filter |
| `Speed.psm1` | Speed analysis, outspeed checks, Speed Up math |
| `SpeedMechanics.psm1` | Kit mechanic taxonomy, self-populating protocol |
| `RoomRules.psm1` | Room rule loading, trait grant cascade resolution |
| `DamageCalc.psm1` | Full damage formula — armor, Piercing, Vulnerable, crit, Defense Up, passive stat multipliers |
| `SeasonPlan.psm1` | 6-room plan management, duplicate detection, budget tracking |
| `Offense.psm1` | 8-layer offensive team analysis |
| `Defense.psm1` | Defensive team suggestions (stub) |
| `Sandbox.psm1` | Turn-based combat simulator — real stats, real abilities, real passives |
| `PalApi.psm1` | Local teams.json trait lookup |

---

## Data Pipeline

Character ability data is parsed from a markdown source into structured JSON:

```
data/character_abilities.md          ← source of truth (ability text for ~300 characters)
    ↓  parse-ability-effects.ps1     → extracts damage_hits[], effects[], energy_cost
    ↓  parse-passive-triggers.ps1    → extracts passive_triggers[] per character
    ↓  patch-key-effects.ps1         → manual overrides where regex gets it wrong
    →  data/character_abilities.json  (generated — do not edit by hand)
```

The passive trigger parser covers ~30 named trigger patterns (on_spawn, on_kill, on_turn, always, etc.) and writes entries with `"confidence": "likely"` for auto-inferred mechanics.

---

## Combat Sandbox

`sandbox` runs a full turn-based fight using real game mechanics:

- **Speed bar model**: fractional advancement, tie-breaking randomized per run
- **Energy model**: starting energy from passive database, +1 each end-of-turn
- **Ability selection**: AI picks Ultimate → Special → Basic based on energy availability
- **Passive triggers**: on_spawn, on_kill, on_turn, on_enemy_buff, on_team_debuff, always
- **Battlefield Effects (BFEs)**: persistent fight-long effects (e.g. Odin's All-Father's Fury — counters at end of every enemy turn)
- **Mind control variants**: Darkness stacks, Xavier passive, Emma Frost X-Men abilities — modeled as separate systems
- **Stat pipeline**: CSV (7Y Stark 1 base) → RS/Diamond scaling → GT21 gear bonus → ISO-8 → passive stat multipliers → combat

---

## Stat Pipeline

```
CSV (7Y, Stark Tech 1, GT21, Level 110, no passives)
    × RS + Diamond scaling (stat-progression.json)
    + GT21 flat CC/CD bonus (+30 CC, +20 CD)
    × ISO-8 stat bonuses
    × room primary stat bonus (room-rules.json)
    × passive stat multipliers (passives.json)
    + spawn barrier
    → combat stats
```

ISO-8 classes apply after tier scaling: HP/DMG/Armor/Focus/Resist are multiplicative; CritChance/CritDamage are additive to the CSV stat.

---

## Data Sources

| File | Contents |
|---|---|
| `data/hero-stat-list-*.csv` | Base stats for all ~360 characters at 7Y, GT21, Stark 1, no passives |
| `data/stat-progression.json` | Red Star and Diamond scaling multipliers |
| `data/teams.json` | Full trait lists for all characters (sourced from official MSF API) |
| `data/passives.json` | ~300-character passive database: stat multipliers, on-kill chains, spawn buffs, combat flow mechanics |
| `data/character_abilities.json` | Generated ability database: damage%, energy costs, effects per ability |
| `data/kit-mechanics.json` | Speed mechanic tags (self-populating) |
| `data/room-rules.json` | Season room rules — trait requirements, trait grants, ISO bonuses |
| `data/effects.json` | Buff/debuff definitions with damage modifiers |
| `data/config.json` | Stat filter thresholds, default tier |

---

## Tech Stack

- **PowerShell 5.1 / 7+** — single runtime, no external dependencies
- **~20,000 lines** across modules, data, and parse pipeline
- Color-coded CLI output (Red = errors, Yellow = flags, Green = confirmed, Cyan = headers)

---

## Notes

- Stats exported at Stark Tech 1; max (Stark 25) adds ×1.25 — symmetric in competitive play so it cancels for kill-threshold analysis
- `ConvertFrom-Csv` has a PS 5.1 bug with BOM/whitespace headers; all CSV loading uses manual `PSCustomObject` parsing
- The passive database distinguishes `on_kill_ability_repeat` (fires once per kill event) from `on_kill_passive` (fires per death) — they are separate systems that stack on the same kill
