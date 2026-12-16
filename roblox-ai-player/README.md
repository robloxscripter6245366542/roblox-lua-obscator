# Roblox AI Player + Connector

An AI that plays Roblox **with you**, on a second account, in the same server.
You run a loadstring, there's **no in-game UI**, and you just **talk in Roblox
chat** — the AI (powered by **Claude or ChatGPT** in the connector) talks back
and actually does things: walks, jumps, follows you, touches pads, clicks
buttons, fires remotes, runs obbies, and can even **write a script, run it
in-game to test it, and fix it** from your chat.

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
| `connector/brain.js` | Rule-based fallback brain (follow, come, race, stop, `/ai` commands). |
| `connector/llm.js` | The real brain: Claude (`claude-opus-5-5`) or ChatGPT, behind one interface. |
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

Env vars: `PORT`, `AI_PROVIDER` (`claude`|`openai`|`none`), `ANTHROPIC_API_KEY`,
`OPENAI_API_KEY`, `CLAUDE_MODEL` (default `claude-opus-5-5`), `OPENAI_MODEL`
(default `gpt-4o-mini`), `TICK_MS`.

## 2. Run the client on both accounts

Edit the CONFIG block at the top of `client/AIPlayer.lua` (or host it and load
it with `loadstring(game:HttpGet("<raw url>"))()`):

```lua
local CONNECTOR_URL = "ws://YOUR_HOST:8080/ws"  -- or http://YOUR_HOST:8080 (auto HTTP fallback)
local ROOM          = "myroom"                   -- SAME on both accounts
local ROLE          = "ai"                        -- "ai" on the bot, "human" on you
local AI_NAME       = "Buddy"
```

- **Main account:** `ROLE = "human"` — shares who/where you are so the AI can find and follow you.
- **Bot account:** `ROLE = "ai"` — the brain drives it.

Join the **same Roblox game** on both, run the loadstring on each. Then just
**chat** — e.g. *"come here"*, *"let's race"*, *"press play"*, *"follow me"*,
*"make a script that gives me a speed menu"*. The AI hears you, thinks, replies
in chat, and acts.

### Rule-based commands (work even with no LLM)

Type in chat: `come` · `follow` · `stop` · `jump` · `race` · `touch <name>` ·
`click <name>` · `press <name>` · `fire <remote>` · `say <text>`.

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

## Executor requirements

Best experience needs an executor with **`WebSocket.connect`** (or
`syn.websocket`). HTTP-only executors work too via the `/poll` fallback (needs
`request`/`http_request`/`syn.request`). For full action support it also uses,
when available: `firetouchinterest` (touch pads), `firesignal`/`getconnections`
or `VirtualInputManager` (click buttons), and `loadstring` (make/test scripts).
Everything is guarded, so missing functions degrade gracefully.
