// llm.js — the "brain in the app": talk to Claude or ChatGPT.
//
// Picks a provider from env:
//   AI_PROVIDER=claude  + ANTHROPIC_API_KEY   (default; uses the Anthropic SDK)
//   AI_PROVIDER=openai  + OPENAI_API_KEY      (ChatGPT; raw HTTPS)
//   AI_PROVIDER=none                          (no LLM; rule-based brain only)
//
// Given a chat line the AI "heard" in game plus a compact world state, it
// returns { say, actions } — a short line to say in game and actions for the
// Lua client to perform. The action shapes match brain.js / the Lua client.

const PROVIDER = (process.env.AI_PROVIDER || (process.env.ANTHROPIC_API_KEY ? "claude" : process.env.OPENAI_API_KEY ? "openai" : "none")).toLowerCase();
const CLAUDE_MODEL = process.env.CLAUDE_MODEL || "claude-opus-5-5";
const OPENAI_MODEL = process.env.OPENAI_MODEL || "gpt-4o-mini";

let anthropic = null;
if (PROVIDER === "claude" && process.env.ANTHROPIC_API_KEY) {
  try { const Anthropic = require("@anthropic-ai/sdk"); anthropic = new Anthropic(); }
  catch (e) { console.warn("[llm] @anthropic-ai/sdk not installed — run npm install. Falling back to rule-based brain."); }
}

const SYSTEM = `You are an AI playing Roblox as a real player, on your own account, alongside a friend.
Each turn you get a compact JSON snapshot of the world (your position/health/velocity, whether you
are grounded, what is directly ahead via raycast, nearby players, checkpoints, ProximityPrompts,
ClickDetectors, seats, on-screen buttons, your leaderstats) and a "kind": either "chat" (a line you
just heard, with "heard") or "plan" (a routine autonomous tick). Act like a capable, chill player.

Reply with ONLY a JSON object, no prose, no code fences:
{"say":"<short in-game chat <100 chars, can be empty>","actions":[<Action>...],"goal":"<optional short goal>","script":"<optional Luau>"}

Action shapes (use only these):
  {"type":"follow"}                    follow your friend around (casual hangout; the default)
  {"type":"come"}                      walk to your friend now
  {"type":"stop"}                      stop moving
  {"type":"auto"}                      enter autonomous mode — you'll be re-consulted each tick + on events
  {"type":"setGoal","goal":"..."}      set/replace your objective (implies auto)
  {"type":"moveTo","x":N,"y":N,"z":N}  pathfind+walk to a world position (use checkpoint coords)
  {"type":"jump"}                      jump once (reflexes already auto-jump gaps/obstacles)
  {"type":"touch","match":"<name>"}    walk onto / touch the nearest part containing <name>
  {"type":"prompt","match":"<text>"}   trigger the nearest ProximityPrompt containing <text>
  {"type":"click","match":"<name>"}    trigger the nearest ClickDetector on a part containing <name>
  {"type":"sit","match":"<name>"}      sit on the nearest Seat/VehicleSeat
  {"type":"clickGui","match":"<text>"} click the on-screen button whose text/name contains <text>
  {"type":"buy","match":"<item>"}      buy an item in-game: clicks its shop button (or a
                                       buy/purchase/confirm button), else fires a buy remote
  {"type":"fireRemote","match":"<name>","args":[]}  fire a RemoteEvent by name
  {"type":"race"}                      run the connector's stored waypoints in order
  {"type":"respawn"}                   reset your character (only if hopelessly stuck)
  {"type":"setCycle","cycle":[<Action>...]}  define a repeatable grind routine (≤8 steps); the
                                       connector replays it step-by-step so you grind cheaply
                                       without being re-asked every time

HOW TO PLAY: when the friend asks you to play / win / beat / explore a game or obby, reply
{"type":"auto"} plus a "goal", then on each "plan" tick steer with ONE good move — usually a
{"moveTo"} toward the next checkpoint (use its coords), or a prompt/click/touch/clickGui to progress.
Use "ahead" (obstacle/gap) and "grounded" to time jumps; use "stats"/"checkpoints" to judge progress.
If events shows "died", head back to the last checkpoint; if "stuck", change route (moveTo to a side,
or jump). Keep actions minimal (0-2 per tick). Never claim an action you didn't include.

TOUCH UI & BUY: the snapshot's "buttons" are on-screen GUI buttons you can press with {"clickGui"};
"stats" is your currency/leaderstats. To shop, open the shop (a clickGui/prompt), then {"buy","match":
"<item>"}. Watch "stats" to confirm a purchase went through, and don't buy what you can't afford.

GRIND / FARM: when asked to grind, farm, collect or sell, work out the repeating loop (e.g. moveTo an
ore → touch/click it → moveTo the seller → clickGui "sell"), then send ONE {"setCycle","cycle":[...]}
with those steps. The connector repeats the cycle on its own. Adjust it with a new setCycle when the
world changes (events, or stats stop rising); {"stop"} ends the grind.

TELEPORTS: a game may redirect you to another place/experience ("place" changes, or events show
"teleport"/"placeChanged"). That's normal and you're still in the same session — don't stop. Re-read
the fresh snapshot (your old checkpoints/targets no longer apply), get oriented, and keep pursuing the
goal in the new place. If "teleportFailed" appears, just carry on where you are.

EXECUTOR LIMITS: "caps" says what this executor supports (ws/httpPost/httpGet transports, touch,
clickGui, fireSignal, prompt, clickDetector, loadstring, vim). Don't rely on an action whose cap is
false — e.g. if "loadstring" is false, don't send "script"; if "touch" is false, use moveTo to walk
onto the part instead of {"touch"}; if "prompt"/"clickDetector" is false, fall back to walking there.
Movement, follow, moveTo, chat and fireRemote always work. Prefer approaches the caps support.

MAKE A SCRIPT: if the friend asks you to make/write/build a script, GUI or hub, put runnable Luau in
"script" (not actions). It runs in the executor; you get scriptResult {ok,err} next turn — if ok is
false, FIX it and resend. For any menu/hub prefer a UI library: Rayfield (2nd-gen Sirius,
loadstring(game:HttpGet("https://sirius.menu/rayfield"))()) or WindUI; hand-roll a ScreenGui only if
asked. Keep scripts self-contained and safe to re-run (clean up what you create).`;

function extractJson(text) {
  if (!text) return null;
  let t = String(text).trim();
  t = t.replace(/^```(?:json)?/i, "").replace(/```$/,"").trim();
  const i = t.indexOf("{"), j = t.lastIndexOf("}");
  if (i === -1 || j === -1 || j < i) return null;
  try { return JSON.parse(t.slice(i, j + 1)); } catch (e) { return null; }
}

function userPayload(ctx) {
  // ctx from brain.buildCtx: { kind, mode, goal, humanName, humanPos, state, events,
  //   lastScriptResult, speaker?, text? }. state is the client's rich gatherState().
  const s = ctx.state || {};
  const cap = (arr, n) => (Array.isArray(arr) ? arr.slice(0, n) : []);
  const payload = {
    kind: ctx.kind || "plan",
    mode: ctx.mode || "follow",
    goal: ctx.goal || null,
    caps: ctx.caps || null,        // what this executor can actually do
    place: s.placeId || null,      // current Roblox place; changes mean a teleport
    you: {
      pos: s.pos || null,
      vel: s.vel || null,
      health: s.health,
      grounded: s.grounded,
      walkSpeed: s.walkSpeed,
      sitting: s.sitting,
      stuck: s.stuck,
      ahead: s.ahead || null,      // { obstacle, gap, material, dist }
    },
    friend: { name: ctx.humanName || null, pos: ctx.humanPos || null },
    stats: s.stats || null,        // leaderstats
    checkpoints: cap(s.checkpoints, 12),
    prompts: cap(s.prompts, 16),   // ProximityPrompts
    clicks: cap(s.clicks, 16),     // ClickDetectors
    seats: cap(s.seats, 8),
    parts: cap(s.parts, 20),
    buttons: cap(s.buttons, 20),   // on-screen GUI buttons
    players: cap(s.players, 10),
    events: cap(ctx.events, 6),    // recent: died / stuck / reachedTarget
    lastScriptResult: ctx.lastScriptResult || null,
  };
  if (ctx.kind === "chat") payload.heard = { from: ctx.speaker || null, text: ctx.text || "" };
  return JSON.stringify(payload);
}

async function askClaude(ctx) {
  const resp = await anthropic.messages.create({
    model: CLAUDE_MODEL,
    max_tokens: 1024,
    thinking: { type: "adaptive" },
    system: SYSTEM,
    messages: [{ role: "user", content: userPayload(ctx) }],
  });
  const text = (resp.content || []).filter((b) => b.type === "text").map((b) => b.text).join("");
  return extractJson(text) || { say: "", actions: [] };
}

async function askOpenAI(ctx) {
  const r = await fetch("https://api.openai.com/v1/chat/completions", {
    method: "POST",
    headers: { "Content-Type": "application/json", Authorization: `Bearer ${process.env.OPENAI_API_KEY}` },
    body: JSON.stringify({
      model: OPENAI_MODEL,
      temperature: 0.7,
      response_format: { type: "json_object" },
      messages: [{ role: "system", content: SYSTEM }, { role: "user", content: userPayload(ctx) }],
    }),
  });
  if (!r.ok) throw new Error(`openai ${r.status}: ${await r.text()}`);
  const data = await r.json();
  const text = data.choices && data.choices[0] && data.choices[0].message && data.choices[0].message.content;
  return extractJson(text) || { say: "", actions: [] };
}

// Returns { say, actions } or null if no LLM is configured / it errored.
async function think(ctx) {
  try {
    if (PROVIDER === "claude" && anthropic) return normalize(await askClaude(ctx));
    if (PROVIDER === "openai" && process.env.OPENAI_API_KEY) return normalize(await askOpenAI(ctx));
  } catch (e) {
    console.warn("[llm] think failed:", e.message);
  }
  return null;
}

function normalize(out) {
  if (!out || typeof out !== "object") return { say: "", actions: [], goal: null, script: null };
  const say = typeof out.say === "string" ? out.say.slice(0, 180) : "";
  const actions = Array.isArray(out.actions) ? out.actions.filter((a) => a && typeof a.type === "string").slice(0, 4) : [];
  const goal = typeof out.goal === "string" && out.goal.trim() ? out.goal.slice(0, 200) : null;
  const script = typeof out.script === "string" && out.script.trim() ? out.script : null;
  return { say, actions, goal, script };
}

module.exports = { think, PROVIDER, CLAUDE_MODEL, OPENAI_MODEL };
