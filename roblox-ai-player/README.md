# Roblox AI Player + Connector

An AI that plays Roblox **with you**, on a second account, in the same server.
You run a loadstring, there's **no in-game UI**, and you just **talk in Roblox
chat** — the AI (powered by **Claude or ChatGPT** in the connector) talks back
and actually does things: walks, jumps, follows you, touches pads, clicks
buttons, triggers ProximityPrompts, sits in seats, fires remotes, runs obbies,
and can even **write a script, run it in-game to test it, and fix it** from your
chat.

### What makes it strong

- **Rich perception.** Every half-second the client sends the brain a full world
  snapshot: your position/velocity/health, whether you're grounded, a raycast of
  what's *directly ahead* (obstacle vs. gap), nearby players, **checkpoints**,
  **ProximityPrompts**, **ClickDetectors**, **seats**, on-screen GUI **buttons**,
  and your **leaderstats**. The AI decides from what it can actually see.
- **Local reflexes (no round-trip).** Movement runs on the client's own
  `Heartbeat` loop: it auto-jumps gaps and obstacles it senses ahead, detects
  being stuck and strafes to recover, and reports `reachedTarget`. So it stays
  responsive even between the slower LLM planning ticks.
- **Autonomous play loop.** Say *"play"*, *"win"*, *"beat it"* or *"explore"* and
  it enters **auto mode**: the brain is re-consulted every couple of seconds
  **and immediately on events** (it died, got stuck, reached a target, finished a
  script) to pick the next move — a `moveTo` toward the next checkpoint, a prompt
  / click / touch, etc. — until the goal is done.
- **Touch UI & buy.** It sees your on-screen GUI buttons and your currency
  (leaderstats), presses buttons (`clickGui`), and **buys** in-game items
  (`buy` — clicks the shop/buy/confirm button, or fires a buy remote), watching
  your stats to confirm the purchase. (In-game economy only — it never triggers
  a real Robux / MarketplaceService purchase.)
- **Grind / farm.** Say *"grind"*, *"farm"*, *"collect"* or *"sell loop"* and the
  brain works out the repeating loop once (e.g. go to ore → mine it → go to
  seller → click Sell) and the connector **replays that cycle on its own** —
  cheap and resilient, so it keeps grinding between the occasional LLM re-plans
  and even if the LLM is briefly unavailable. *"stop"* ends it.
- **Survives teleports / redirects.** When a game teleports the bot to another
  place or experience (lobby → round, a hub that sends you into a game, etc.) it
  **re-injects itself in the new place, rejoins the same room, and resumes the
  same goal** — so it knows it's still playing and just keeps going. Set
  `SELF_URL` (below) to enable this; the connector remembers the mode/goal so the
  reconnected bot picks up where it left off.

```
   You (main account)            Connector (the "app" / brain)        AI (2nd account)
   run AIPlayer.lua  ───────────▶  server.js  ◀── Claude / ChatGPT      run AIPlayer.lua
   ROLE="human"                    rooms + brain                        ROLE="ai"
        │  you type in chat  ──────────┘                                     │
        └────────────────── same Roblox server ──────────────────────────────┘
```

## ⚠️ Read this first (honest limits)

- **There is no headless Roblox bot.** Roblox gives no API to spawn a player.
  The "AI account" must be a **real second Roblox account in a real Roblox
  client with an executor**, on your PC (multi-instance) or a second device/VPS.
  The connector is the *brain*; it cannot *be* the player by itself.
- **This breaks Roblox's Terms** (multi-accounting + automation + executors) and
  **can get both accounts banned.** Your call.
- **No bash, no permission prompts in game.** Once the loadstring runs, the
  executor runs the Lua directly. The AI moving/pressing/playing all happen
  in-game with nothing to "accept" — the connector only sends decisions.
- Obbies/games: it genuinely attempts them (pathfinding, jumps, checkpoints via
  `moveTo`/`race`, button/pad presses). Simple courses work well; **"complete
  any obby perfectly" is not guaranteed** — perception is limited to what the
  client reports. Tune `REALM`/waypoints and the prompt for hard ones.

## Parts

| Path | What it is |
|---|---|
| `connector/server.js` | The connector: WebSocket **and** HTTP-poll server, rooms, pairing, tick loop. |
| `connector/brain.js` | Brain: rule-based fallback (follow/come/race/stop/`/ai` cmds) **+ the autonomous plan loop** that drives the LLM in auto modes and on events. |
| `connector/llm.js` | The real brain: Claude (`claude-opus-5-5`) or ChatGPT, behind one interface. Gets the rich snapshot, returns `{say, actions, goal, script}`. |
| `client/AIPlayer.lua` | The loadstring you run on both accounts. No UI. Chat-driven. |

## 1. Run the connector

```bash
cd roblox-ai-player/connector
npm install
# pick ONE brain:
export AI_PROVIDER=claude  && export ANTHROPIC_API_KEY=sk-ant-...   # Claude
# or
export AI_PROVIDER=openai  && export OPENAI_API_KEY=sk-...          # ChatGPT
npm start      # listens on :8080  (ws://…/ws and http://…/join + /poll)
```

With no key it still runs in **rule-based mode** (follow / `/ai <command>`), just
without conversation. Host it anywhere that keeps a process alive and allows
WebSockets (Render, Railway, Fly, a VPS). Point the client at its public URL.

**No-key autopilot.** Even with no API key, saying `play` / `auto` / `explore`
turns on a built-in **autopilot**: it heads through checkpoints/stages in order,
pokes nearby ProximityPrompts, presses obvious *Play/Start/Claim* buttons, and
wanders to keep exploring — all on its own, no LLM. It's heuristic (not as smart
as the Claude/ChatGPT brain, which actually plans), but it self-drives for free.

Env vars: `PORT`, `AI_PROVIDER` (`claude`|`openai`|`none`), `ANTHROPIC_API_KEY`,
`OPENAI_API_KEY`, `CLAUDE_MODEL` (default `claude-opus-5-5`), `OPENAI_MODEL`
(default `gpt-4o-mini`), `TICK_MS` (reflex/decision tick, default 300),
`AUTONOMY_MS` (how often the LLM re-plans in auto mode, default 2500),
`CYCLE_MS` (how often a stored grind cycle advances one step, default 2200),
`STALE_MS` (drop a silent client after this, default 15000).

### Host it with a public URL (so your Roblox client can reach it)

Running it on `localhost` only works if Roblox is on the *same* machine. To use
it normally, host it so you get a public URL:

- **Render (one click):** this repo ships `render.yaml`. In Render → **New +** →
  **Blueprint** → pick the repo. Then open the service's **Environment** tab and
  set `ANTHROPIC_API_KEY` (or `OPENAI_API_KEY`). Your URL becomes
  `wss://<service>.onrender.com/ws`.
- **Docker (any VPS/host):** `connector/Dockerfile` is ready:
  ```bash
  cd roblox-ai-player/connector
  docker build -t roblox-ai-connector .
  docker run -p 8080:8080 -e AI_PROVIDER=claude -e ANTHROPIC_API_KEY=sk-ant-... roblox-ai-connector
  ```
- **Railway/Fly/etc.:** point them at `roblox-ai-player/connector`, start command
  `node server.js`, set the key env var.

Then set `CONNECTOR_URL` in the client to that public URL (use `wss://…/ws`, or
`https://…` to force the HTTP fallback).

## 2. Run the client on both accounts

Edit the CONFIG block at the top of `client/AIPlayer.lua` (or host it and load
it with `loadstring(game:HttpGet("<raw url>"))()`):

```lua
local CONNECTOR_URL = "ws://YOUR_HOST:8080/ws"  -- or http://YOUR_HOST:8080 (auto HTTP fallback)
local ROOM          = "myroom"                   -- SAME on both accounts
local ROLE          = "ai"                        -- "ai" on the bot, "human" on you
local AI_NAME       = "Buddy"
local SELF_URL      = ""                           -- raw URL you load this from; set it to survive teleports
```

Set `SELF_URL` to the same raw URL you pass to `loadstring(game:HttpGet(...))`.
When the game redirects the bot to another place, the client queues itself to
re-run there (via the executor's `queue_on_teleport`), reconnects to the same
`ROOM`, and the connector resumes its goal. If your executor lacks
`queue_on_teleport`, the startup log says so — most mainstream ones have it.

- **Main account:** `ROLE = "human"` — shares who/where you are so the AI can find and follow you.
- **Bot account:** `ROLE = "ai"` — the brain drives it.

Join the **same Roblox game** on both, run the loadstring on each. Then just
**chat** — e.g. *"come here"*, *"let's race"*, *"press play"*, *"follow me"*,
*"make a script that gives me a speed menu"*. The AI hears you, thinks, replies
in chat, and acts.

### Rule-based commands (work even with no LLM)

Type in chat: `come` · `follow` · `stop` · `jump` · `race` · `touch <name>` ·
`buy <item>` · `click <name>` · `press <name>` · `fire <remote>` · `say <text>`,
plus `play` / `win` / `beat` / `explore` / `auto` and `grind` / `farm` /
`collect` / `sell` to hand control to the autonomous loop (those need an LLM
configured — with no key it just idles in auto until you set a cycle).

## 3. "Make a script, test it, fix it"

Ask the AI (e.g. *"make me an auto-farm script"*). The brain writes Luau, the
client **runs it in the executor**, and reports back `ok`/`err`. If it errored,
the brain gets the error next turn and fixes it. For any on-screen menu it is
told to use a **UI library**:

- **Rayfield (Gen 2 / Sirius)** — recommended default:
  `loadstring(game:HttpGet("https://sirius.menu/rayfield"))()`
- **WindUI** — modern alternative.
- **Custom ScreenGui** — only if you ask for a hand-rolled UI.

### Push to GitHub (optional, not wired by default)

Having the connector **commit the finished script to GitHub** is a safe
extension: give the connector a repo + a token and add a small step that writes
the last good script and commits it. It's left off by default because it needs
**your** repo and token — ask and I'll wire `connector/github.js` with the repo
you want and a `GITHUB_TOKEN` env var.

## Executor requirements (works across the whole UNC range)

The client resolves every executor function across naming variants and from any
source (`getgenv`, the script env, or a raw global), reports what it found, and
**degrades gracefully** — so it runs on high-UNC executors (everything) *and*
low-UNC ones (almost nothing).

**Transport — it picks the best your executor has, in order:**

1. **WebSocket** — `WebSocket.connect` / `syn.websocket.connect` / `websocket` /
   `lua_websocket` (real-time, best).
2. **HTTP POST poll** — `request` / `http_request` / `syn.request` /
   `http.request` / `fluxus.request`.
3. **HTTP GET poll** — needs only `game:HttpGet`/`HttpGetAsync`. The request body
   is URL-encoded into `?b=…`, so even the most minimal executors can connect.

**Actions — each uses the best method available, else falls back:**

| Capability | High-UNC function | Low-UNC fallback |
|---|---|---|
| touch pads | `firetouchinterest` | walk onto the part (pathfind) |
| click GUI / buy | `firesignal`/`getconnections` → `VirtualInputManager` | (whichever exists) |
| ProximityPrompt | `fireproximityprompt` | walk to the prompt's part |
| ClickDetector | `fireclickdetector` | walk to the part |
| make/test scripts | `loadstring` | skipped (reported as unsupported) |

On startup it logs an `executor caps:` line listing what's supported, and sends
those **caps to the brain** so the AI won't ask for an action your executor
can't do (e.g. it uses `moveTo` instead of `touch` when `firetouchinterest` is
missing). Movement, follow, chat, and firing remotes work on **every** executor.
