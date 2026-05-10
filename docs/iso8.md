# ISO-8 Reference

**Class definitions:** `data/iso-classes.json` — fully populated. 5 classes: Striker, Raider, Skirmisher, Fortifier, Healer.
**Per-character assignments:** `data/iso-assignments.json` — pending. Until available, use manual `-Iso` flag or note ISO class in `-UserInput`.

## ISO Class Summary (Vulnerable focus)

| Class | Vulnerable role | Application trigger | Room 3 stacks/hit |
|---|---|---|---|
| Raider | Stacker | On active ability **crit** (+1); 50% chance Bonus Attack on hit (+1) | 2 |
| Skirmisher | Heavy stacker | On **any** primary hit (+2); flips 2 positives to Bleed if target Vulnerable | 2 |
| Striker | Consumer | On primary hit if target Vulnerable: Bonus Attack + clear 1 stack; 2+ stacks = Max HP damage | 3 |
| Fortifier | Clearer | Clears ALL Vulnerable from self on turn; gains Minor Defense Up | 1 |
| Healer | Soft clearer | Clears 2 Vulnerable from all allies on Ultimate | 1 |

**Vulnerable is NOT only applied on crit.** Raider uses crits; Skirmisher applies on every primary hit regardless of crit.

Room 3 (Blood Transfusion): +100% damage per Vulnerable stack on attacker, cleared end of turn.

## Two-Form Characters

Apocalypse and Mephisto have base and Empowered forms in `character_abilities.md`. The Empowered form is triggered mid-combat. Use Empowered passive for combat flow analysis (Layer 8) once the transformation condition is met.

## ISO Bonuses (applied after tier scaling)

HP / DMG / Armor / Focus / Resist: multiplicative
CritChance / CritDamage: additive to CSV stat

ISO class suffix in CLI: `Name-3D-Raider`, `Name-7R5D-Striker`, `Name-Skirmisher`
Valid classes: `Striker | Raider | Skirmisher | Fortifier | Healer`
