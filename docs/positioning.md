# MSF Positioning & Adjacency

## The W Formation

Teams sit in a W shape. Positions are numbered 1–5:

```
1   3   5   ← Front Row
 \ / \ /
  2   4     ← Back Row
```

**Adjacency links (W formation):**

| Position | Adjacent to |
|---|---|
| 1 | 2 |
| 2 | 1, 3 |
| 3 | 2, 4 |
| 4 | 3, 5 |
| 5 | 4 |

**Key implication:** Positions 2, 3, and 4 are high-traffic chain targets. Positions 1 and 5 are endpoints — adjacent to only one other character.

---

## Attack Types and Adjacency

### AoE (Area of Effect)
Hits **all valid targets**. Ignores adjacency entirely. No positioning strategy affects AoE reach.
- Examples: Storm's Ice Storm, Daimon's Ultimate

### Blast / Adjacent
Hits **primary target + automatically hits adjacent positions**. No proc required.
- Targeting position 3 (center): hits 2 and 4 automatically → **3 targets**
- Targeting position 1 or 5 (endpoints): hits only 1 adjacent → **2 targets**
- Targeting position 2 or 4: hits adjacent on both sides → **3 targets**

Best offensive use: aim blasts at center positions (3, 2, or 4) to maximize coverage.

### Chain
Hits primary target, then **has a chance to continue** to an adjacent position. Chains can proceed in either direction along the W. Chain breaks if:
- The proc fails
- Maximum extra hit count is reached
- The next slot is **empty** (dead enemy) or **Stealthed**

Stealth/Invisible characters **block chain progression** — attacks cannot continue past them.

---

## Minion Overlay — The M Formation

When summoned minions fill the field, they occupy an M shape that overlays the W:

```
  B   D   ← Front Minion Row
 / \ / \
A   C   E ← Back Minion Row
```

Combined W + M creates a full grid with dramatically more adjacency links:

```
1 — B — 3 — D — 5
|╲/|╲/|╲/|╲/|
|/╲|/╲|/╲|/╲|
A — 2 — C — 4 — E
```

**Center positions (3, C, B, D, 2, 4) are now adjacent to up to 5 other slots.** A blast aimed at position 3 or C hits 6 targets.

Minions expand offensive firepower but also create new chain/blast vulnerability paths for your own team.

---

## Defensive Positioning Strategy

| Goal | Recommendation |
|---|---|
| Protect a tank/taunter from chain traffic | Place in **position 1 or 5** (only 1 adjacency) |
| Break enemy chains | Place a Stealth character **behind the tank** (slot 2 if tank is at 1, slot 4 if at 5) |
| Maximize AoE character's coverage | Position is irrelevant — AoE hits all |
| Protect a squishy support | Place at **1 or 5**, or hide behind a Stealth character |
| Maximize blast damage output | Place the blaster at **3** (center) to ensure 2+4 are always in range |

---

## Implications for Team Suggestions

When recommending an offensive team, always note the **optimal starting positions**:

- **Taunters / Tanks**: Position 1 or 5 — minimizes adjacent hit surface
- **High-burst Blasters / AoE nukers**: Position 3 or 2/4 — maximize blast coverage
- **Stealth characters**: Behind the tank (position 2 if tank is at 1) — chain blocker
- **Supports / healers**: Position 1 or 5 behind a tank, or shielded by Stealth
- **Counterattack characters** (Black Knight, Nova Sam): Position 2 or 4 so blasts from
  center enemies hit them and trigger counterattack chains

### Ability targeting notes

- "Attack primary and adjacent targets" = Blast — target count depends on position
- "Chain to X targets within 2 spaces" = Chain — can traverse multiple adjacency hops
- "Attack all enemies" = AoE — ignore positioning
- "Attack primary target" = Single target — no adjacency effect

---

## Quick Reference

```
W Formation — adjacency count per slot:
  Slot 1: 1 adjacent   (endpoint)
  Slot 2: 2 adjacent   (high traffic)
  Slot 3: 2 adjacent   (center — blast hits 2+4)
  Slot 4: 2 adjacent   (high traffic)
  Slot 5: 1 adjacent   (endpoint)

Blast at slot 3 = hits 3 targets (2, 3, 4)
Blast at slot 2 = hits 3 targets (1, 2, 3)
Blast at slot 4 = hits 3 targets (3, 4, 5)
Blast at slot 1 = hits 2 targets (1, 2)
Blast at slot 5 = hits 2 targets (4, 5)

Chain can travel: 1↔2↔3↔4↔5 (stops at Stealth or empty slot)
AoE: hits all 5 regardless of position
```
