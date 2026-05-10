# Future: Python Server + Discord Bot

Architectural notes for extending the MSF tool from a local PowerShell CLI to a hosted service.

---

## What Needs Claude API vs. What Doesn't

**Pure data lookups — no Claude needed:**
- `abilities <character>` — parse `data/character_abilities.md` directly
- `stat <character>` — query CSV
- `search <name>` — fuzzy match in `teams.json`
- `speed [-room N]` — sorted stat lookup
- `room <N>` — read `room-rules.json`

**Needs Claude API:**
- `offense` — the 8-layer reasoning chain requires intelligence, not just retrieval
- Any "why" or "compare" analysis questions

---

## Python Server Architecture (FastAPI)

```
FastAPI app
├── /abilities/{name}     → read character_abilities.md directly (regex parse)
├── /stat/{name}          → query CSV
├── /speed                → query CSV + kit-mechanics.json
├── /room/{n}             → read room-rules.json
└── /offense              → Claude API call with data files as system prompt
```

### Claude API integration for /offense

```python
import anthropic
from pathlib import Path

client = anthropic.Anthropic()  # ANTHROPIC_API_KEY env var

PASSIVES = Path("data/passives.json").read_text()
ABILITIES = Path("data/character_abilities.md").read_text()
ROOM_RULES = Path("data/room-rules.json").read_text()
CLAUDE_MD = Path("CLAUDE.md").read_text()

# Use prompt caching — data files are large, caching saves ~90% on repeated calls
system = [
    {"type": "text", "text": CLAUDE_MD, "cache_control": {"type": "ephemeral"}},
    {"type": "text", "text": f"<passives_database>{PASSIVES}</passives_database>",
     "cache_control": {"type": "ephemeral"}},
    {"type": "text", "text": f"<character_abilities>{ABILITIES}</character_abilities>",
     "cache_control": {"type": "ephemeral"}},
]

async def analyze_offense(room: int, opponent: str, user_notes: str = "") -> str:
    response = client.messages.create(
        model="claude-opus-4-6",
        max_tokens=4000,
        system=system,
        messages=[{
            "role": "user",
            "content": f"offense -Room {room} -Opponent \"{opponent}\" -UserInput \"{user_notes}\""
        }]
    )
    return response.content[0].text
```

---

## Discord Bot Architecture (discord.py)

```python
import discord
from discord import app_commands

bot = discord.Client(intents=discord.Intents.default())
tree = app_commands.CommandTree(bot)

@tree.command(name="abilities", description="Show character abilities")
async def abilities(interaction: discord.Interaction, character: str):
    result = get_abilities(character)  # pure data lookup, instant
    await interaction.response.send_message(f"```{result}```")

@tree.command(name="offense", description="Analyze offensive team for a room")
async def offense(interaction: discord.Interaction, room: int, opponents: str):
    await interaction.response.defer()  # REQUIRED — Claude takes 5–15 seconds
    result = await analyze_offense(room, opponents)
    # Discord 2000 char limit — chunk if needed
    if len(result) > 1900:
        chunks = [result[i:i+1900] for i in range(0, len(result), 1900)]
        await interaction.followup.send(chunks[0])
        for chunk in chunks[1:]:
            await interaction.channel.send(chunk)
    else:
        await interaction.followup.send(result)
```

### Discord constraints to remember
- **3-second response timeout** — always `defer()` before any slow operation, then `followup.send()`
- **2000 character message limit** — chunk long offense analyses or use embeds
- Slash commands must be registered once per guild (or globally)

---

## Full Stack

```
Discord ←→ discord.py bot ←→ FastAPI server
                                   ├── data/ (JSON/CSV/MD files — read directly)
                                   └── Anthropic API (offense only)
```

The FastAPI server and Discord bot can run in the same Python process or be split.

---

## Hosting Options

Any Python host works: VPS (Hetzner, DigitalOcean), Railway, Fly.io, or local machine.
The bot needs a persistent WebSocket connection to Discord — must stay running 24/7 if always-on is needed.

---

## Cost Estimate

- `offense` call: ~8K tokens input (after caching) + ~2K output
- Opus 4.6 pricing: $5/$25 per 1M tokens → ~$0.09 per analysis
- For personal use (few calls/day): negligible cost
- Prompt caching saves ~90% on the large context files after the first call

---

## Implementation Notes

- PowerShell modules stay as-is — Python layer reads data files directly or calls Claude
- `passives.json` + `character_abilities.md` + `CLAUDE.md` = the system prompt / knowledge base
- Simple lookups (abilities, stat, speed) can be implemented with pure Python JSON/CSV parsing
- No need to call PowerShell subprocess from Python unless reusing existing PS logic exactly
