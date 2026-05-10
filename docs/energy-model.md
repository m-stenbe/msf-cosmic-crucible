# Energy Model Reference

## Rules

**Starting energy** is shown in `character_abilities.md` as `## Name (X)` — X is that character's starting energy. Ability cost is shown inline as `Ability Name (X)`. Starting energy is also stored per-character in `passives.json` as `starting_energy`.

**Energy gain:** +1 at own turn end (EOT). Assume 1 per turn unless ability text explicitly grants extra.

**Turn availability:**
- **Turn 1:** `starting_energy ≥ ability_cost` → available immediately on first action
- **Turn 2:** `starting_energy + 1 ≥ ability_cost` → needs one EOT gain
- **0-cost abilities** (Blastaar, starting energy 0): always available every turn, unlimited use

**Sequential use — the correct default assumption:**
Almost every character can use one ability on Turn 1 and a DIFFERENT ability on Turn 2, regardless of what was used on Turn 1. If a character has both a Special and an Ultimate within Turn 1/Turn 2 range (evaluated independently), assume they can fire both on consecutive turns. The mechanics that make this work in practice (EOT gain rate, passive energy generation, kit synergies) are usually sufficient — do NOT model the sequential energy drain unless a specific ability costs 9+ with no offsetting energy sources.

Characters that can NOT do this are the exception, not the rule. They usually have:
- Ultra-high costs (9+) with no energy proc in kit, OR
- Both abilities at max cost with no energy generation mechanic

**Key implication:** Most competitive characters have high starting energy — ultimates available turn 1 is common, not exceptional. Never assume "Ultimate = turn 2" without checking `starting_energy`. Matches are typically decided within each character's first two actions (Special + Ultimate or Ultimate + Special).

## Starting Energy — Common Characters

| Character | Start | Special turn | Ultimate turn |
|---|---|---|---|
| Blastaar | 0 | Turn 1 (free) | Turn 1 (free) |
| Magik | 2 | Turn 1 (cost 2) | Turn 2+ |
| Emma Frost | 3 | Turn 1 | Turn 2+ |
| Strange (Heartless) | 3 | varies | Turn 2+ |
| Scientist Supreme | 3 | Turn 1 | Turn 2+ |
| Wolfsbane | 3 | Turn 1 | Turn 2+ |
| Hank Pym | 4 | Turn 1 (cost 4) | Turn 2+ |
| Cannonball | 4 | Turn 1 | Turn 2+ |
| Sebastian Shaw | 4 | Turn 1 | Turn 2+ |
| Kang | 4 | Turn 1 | Turn 2+ |
| Iron Patriot | 5 | **Turn 1** (cost 5) | Turn 2 |
| Sentry | 5 | **Turn 1** (cost 5) | Turn 2+ |
| Yo-Yo | 5 | Turn 1 | Turn 2+ |
| Groot | 5 | Turn 1 (cost 3) | Turn 1 (cost 5) |
| Havok | 5 | **Turn 1** (cost 5) | **Turn 1** (cost 5) |
| Jean Grey | 5 | Turn 1 | Turn 2+ |
| Mordo | 5 | Turn 1 | Turn 2+ |
| Juggernaut | 6 | **Turn 1** (cost 6) | — |
| Blue Marvel | 6 | Turn 1 | Turn 2+ |
| Warlock | 6 | Turn 1 | Turn 2+ |
| Storm | 6 | Turn 1 | Turn 2+ |
| Howard the Duck | 6 | Turn 1 (cost 3) | **Turn 1** (cost 6) |
| Nova (Sam) | 6 | **Turn 1** (cost 4) | **Turn 1** (cost 6) |
| Lilandra | 6 | Turn 1 (cost 4) | **Turn 1** (cost 6) |
| The Hood | 7 | **Turn 1** (cost 7) | **Turn 2** (cost 8, needs +1) |
| Sword Master | 7 | **Turn 1** (cost 4) | **Turn 1** (cost 7) — both T1; Special also available T2 after Ultimate T1 |
| Polaris | 7 | Turn 1 | Turn 2+ |
| Night Thrasher | 8 | Turn 1 | Turn 1 |
| Daimon Hellstrom | 8 | Turn 1 | Turn 1 |
| Azazel | 8 | Turn 1 | **Turn 1** (cost 8) |
| Satana | 8 | **Turn 1** (cost 5) | **Turn 1** (cost 8) |
| Apocalypse | 8 | Turn 1 | Turn 1 |
| Franklin Richards | 8 | Turn 1 | Turn 1 |
| Reed Richards | 8 | Turn 1 | Turn 1 |
| Professor Xavier | 8 | Turn 1 | Turn 1 |
| Hellverine | 9 | **Turn 1** (cost 4) | **Turn 1** (cost 9) |
| Thunderstrike | 10 | Turn 1 | Turn 1 |
| Eclipse | 4 | **Turn 1** (cost 4) | Turn 2+ (cost 6) |
| Daredevil | 5 | **Turn 1** (cost 4) | **Turn 1** (cost 5) |
| Jessica Jones | 5 | **Turn 1** (cost 4) | **Turn 1** (cost 5) |
| Speedball | 5 | **Turn 1** (cost 5) | Turn 2+ (cost 8) |
