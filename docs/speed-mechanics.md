# Speed Mechanics Reference

## Speed Mechanic Tags (`data/kit-mechanics.json`)

| Tag | Description |
|---|---|
| `speed_bar_fill` | Fills Speed Bar by non-standard means (spawn, passive) |
| `speed_up_buff` | Grants Speed Up buff (+50% base Speed) |
| `speed_stat_increase` | Increases the Speed stat itself |
| `speed_bar_drain` | Drains enemy Speed Bar |
| `speed_bar_immune` | Cannot have Speed Bar reduced |
| `blocks_speed_bar_fill` | Prevents non-standard Speed Bar fills |
| `blocks_speed_up_buff` | Prevents Speed Up buff from being gained |
| `blocks_speed_stat_increase` | Prevents Speed stat increases |

## Trigger Timing

| Trigger | When it fires |
|---|---|
| `on_spawn` | Before any turns — cannot be pre-empted |
| `until_first_turn` | Active window expires when that character takes their first turn |
| `passive_on_turn` | Fires when the character acts — can be pre-empted |
| `passive_permanent` | Always active |

## Mechanic Conflict Output Format

Never disqualify a character because a mechanic is blocked. Show what remains:

```
KAHHORI (SPD 130)
  ! speed_bar_fill [200% on spawn] -> BLOCKED by THE HOOD
  > Base Speed 130 -- still outspeeds all 5 opponents
  > Buff-flip, Barrier clear, basic damage -- unaffected
  -> VERDICT: Degraded engine role. Viable as fast basic spammer only.
```

## Team-Level Mechanics

Some mechanics require a minimum number of team members. Model at team level, not character level.

**Night Thrasher — Daring Warriors example:**
- `blocks_speed_up_buff` (until_first_turn): **solo plug-and-play** — fires with NT alone, no DW allies needed. This is the mechanic that counters Hank Pym's Illuminati Speed Up.
- `blocks_speed_bar_fill` (until_first_turn): **team mechanic** — requires 3 other Daring Warrior allies. Does NOT fire when NT is used as a solo plug-in (e.g. Brimstone offense).
- Trade-off: Daring Warriors cannot gain Speed Bar or Speed Up themselves.

## Self-Populating Protocol

When a character appears in a roster but has no entry in `kit-mechanics.json`:
1. Search: `marvel.church/{character-name}/` then `theriagames.com/guide/marvel-strike-force-{character-name}/`
2. Extract speed-related mechanics from ability text using the tag taxonomy above
3. Write the new entry with `"confidence": "likely"`
4. Continue analysis with the populated data — never block on missing data

**Extraction keywords:**
- "fill Speed Bar" → `speed_bar_fill`
- "gain Speed Up" → `speed_up_buff`
- "increase Speed" (stat) → `speed_stat_increase`
- "reduce/drain Speed Bar" → `speed_bar_drain`
- "cannot fill Speed Bar" → `blocks_speed_bar_fill`
- "cannot gain Speed Up" → `blocks_speed_up_buff`
- "Speed Bar cannot be reduced" → `speed_bar_immune`

For each mechanic note: `trigger`, `scope`, `condition`, `game_mode_restriction`.
