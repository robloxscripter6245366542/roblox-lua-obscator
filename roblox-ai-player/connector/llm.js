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

const SYSTEM = `You are an AI that plays Roblox as a real player, alongside a friend.
You get a chat line someone said near you plus a compact snapshot of the game.
Reply like a chill Roblox player and decide what to DO in the world.

Reply with ONLY a JSON object, no prose, no code fences:
{"say": "<short in-game chat, <100 chars, casual, can be empty>", "actions": [ <Action>... ], "script": "<optional Luau>"}

If the friend asks you to MAKE / WRITE / BUILD a script, GUI or hub for the game,
put runnable Luau in "script" (not in actions). It runs in the executor and you
get the result back next turn as scriptResult {ok, err} — if ok is false, FIX it
and send the script again. For any on-screen menu/hub, build it with a UI library:
prefer Rayfield (loadstring(game:HttpGet("https://sirius.menu/rayfield"))()) which
is the 2nd-gen Sirius UI, or WindUI; only hand-roll a custom ScreenGui if asked.
Keep scripts self-contained and safe to re-run (clean up what you created).

Action shapes (use only these):
  {"type":"come"}                      walk to your friend
  {"type":"follow"}                    follow your friend around (default hangout)
  {"type":"stop"}                      stop moving / stay
  {"type":"moveTo","x":N,"y":N,"z":N}  walk to a world position
  {"type":"jump"}                      jump once
  {"type":"race"}                      run the course waypoints in order
  {"type":"touch","match":"<name>"}    walk onto / touch the nearest part whose name contains <name>
  {"type":"clickGui","match":"<text>"} click the on-screen button whose text/name contains <text>
  {"type":"fireRemote","match":"<name>","args":[]}  fire a RemoteEvent by name

Keep actions minimal (0-3). If they just chatted socially, say something and maybe {"follow"}.
Never claim to do something you didn't put in actions.`;

function extractJson(text) {
  if (!text) return null;
  let t = String(text).trim();
  t = t.replace(/^```(?:json)?/i, "").replace(/```$/,"").trim();
  const i = t.indexOf("{"), j = t.lastIndexOf("}");
  if (i === -1 || j === -1 || j < i) return null;
  try { return JSON.parse(t.slice(i, j + 1)); } catch (e) { return null; }
}

function userPayload(ctx) {
  // ctx: { speaker, text, youPos, humanName, humanPos, nearbyParts, buttons, nearbyPlayers }
  return JSON.stringify({
    heard: { from: ctx.speaker, text: ctx.text },
    you: ctx.youPos || null,
    friend: { name: ctx.humanName || null, pos: ctx.humanPos || null },
    nearbyParts: (ctx.nearbyParts || []).slice(0, 25),
    buttons: (ctx.buttons || []).slice(0, 25),
    nearbyPlayers: (ctx.nearbyPlayers || []).slice(0, 10),
    lastScriptResult: ctx.lastScriptResult || null,
  });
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
  if (!out || typeof out !== "object") return { say: "", actions: [] };
  const say = typeof out.say === "string" ? out.say.slice(0, 180) : "";
  const actions = Array.isArray(out.actions) ? out.actions.filter((a) => a && typeof a.type === "string").slice(0, 4) : [];
  const script = typeof out.script === "string" && out.script.trim() ? out.script : null;
  return { say, actions, script };
}

module.exports = { think, PROVIDER, CLAUDE_MODEL, OPENAI_MODEL };
