// server.js — the "connector" an AI-player Roblox client connects to.
//
// Two transports, same protocol, so it works with any executor:
//   * WebSocket  (ws://host:PORT/ws)   — for executors with WebSocket.connect
//   * HTTP poll  (POST /join, /poll)   — for executors with only HttpGet/request
//
// Roles:
//   * "human" — your main account. Streams state + relays your "/ai ..." cmds.
//   * "ai"    — a second account's client. The brain drives it to play with you.
//
// Pair up by sharing a ROOM code: run the loadstring on both accounts with the
// same room. The brain (brain.js) decides the AI's actions every tick and the
// Lua client executes them.

const http = require("http");
const { decide, parseCommand, onChat, plan, mem, AUTO_MODES } = require("./brain");
const llm = require("./llm");

// with no LLM key, the brain's built-in autopilot self-drives auto/explore/play
const DECIDE_OPTS = { autopilot: llm.PROVIDER === "none" };

const PORT = process.env.PORT || 8080;
const TICK_MS = Number(process.env.TICK_MS || 300);
const STALE_MS = Number(process.env.STALE_MS || 15000);
// how often the LLM re-plans in autonomous modes (ms). Kept well above TICK_MS
// so the client's own reflexes handle moment-to-moment movement between plans.
const AUTONOMY_MS = Number(process.env.AUTONOMY_MS || 2500);
const MAX_EVENTS = 20;

let WebSocketServer = null;
try { ({ WebSocketServer } = require("ws")); }
catch (e) { console.warn("[connector] 'ws' not installed — WebSocket disabled, HTTP poll still works. Run: npm install"); }

// ---------------------------------------------------------------------------
// state
// ---------------------------------------------------------------------------
const rooms = new Map(); // roomCode -> { humans:Map, ais:Map, waypoints:[] }
const sessions = new Map(); // sessionId -> session

function room(code) {
  let r = rooms.get(code);
  if (!r) { r = { humans: new Map(), ais: new Map(), waypoints: [] }; rooms.set(code, r); }
  return r;
}

let seq = 0;
function makeSession({ role, roomCode, username, placeId, ws }) {
  const id = `s_${Date.now().toString(36)}_${(seq++).toString(36)}`;
  const s = {
    id, role: role === "ai" ? "ai" : "human",
    roomCode: String(roomCode || "lobby"),
    username: username || (role === "ai" ? "AI" : "Player"),
    placeId: placeId || 0,
    ws: ws || null,
    state: {}, outbox: [], lastSeen: Date.now(),
  };
  sessions.set(id, s);
  const r = room(s.roomCode);
  (s.role === "ai" ? r.ais : r.humans).set(id, s);
  // resume the goal after a teleport/reconnect: a new AI in a room that just had
  // one inherits its mode/goal/cycle, so it keeps playing without being re-told.
  if (s.role === "ai" && r.resume) {
    const m = mem(s.id);
    m.mode = r.resume.mode || m.mode;
    m.goal = r.resume.goal || m.goal;
    m.cycle = r.resume.cycle || m.cycle;
    m.cycleIdx = 0; m.planDue = true;
    if (m.mode && m.mode !== "follow") console.log(`[connector] ai "${s.username}" resumed mode=${m.mode}${m.goal ? ' goal="' + m.goal + '"' : ""}`);
  }
  console.log(`[connector] +${s.role} "${s.username}" room=${s.roomCode} id=${id}`);
  return s;
}

function dropSession(id) {
  const s = sessions.get(id);
  if (!s) return;
  const r = rooms.get(s.roomCode);
  if (r) { r.humans.delete(id); r.ais.delete(id); }
  sessions.delete(id);
  console.log(`[connector] -${s.role} "${s.username}" id=${id}`);
}

function pairedHuman(s) {
  const r = rooms.get(s.roomCode);
  if (!r) return null;
  for (const h of r.humans.values()) return h; // first human in the room
  return null;
}

function send(s, obj) {
  if (s.ws && s.ws.readyState === 1) {
    try { s.ws.send(JSON.stringify(obj)); return; } catch (e) {}
  }
  s.outbox.push(obj); // http-poll clients drain this
  if (s.outbox.length > 50) s.outbox.splice(0, s.outbox.length - 50);
}

// Apply one inbound message from a client. Returns actions to send back now
// (used by the HTTP poll path); WS clients get actions on the tick loop.
function handleMessage(s, msg) {
  s.lastSeen = Date.now();
  switch (msg && msg.type) {
    case "state": {
      const prevPlace = s.placeId;
      s.state = msg.state || {};
      if (msg.username) s.username = msg.username;
      // track place/job so a teleport (redirect to another experience) is visible
      if (s.state.placeId) s.placeId = s.state.placeId;
      if (s.state.jobId) s.jobId = s.state.jobId;
      if (s.role === "ai" && prevPlace && s.placeId && prevPlace !== s.placeId) {
        if (!s.events) s.events = [];
        s.events.push({ event: "placeChanged", info: { from: prevPlace, to: s.placeId }, at: Date.now() });
        if (s.events.length > MAX_EVENTS) s.events.splice(0, s.events.length - MAX_EVENTS);
        mem(s.id).planDue = true;
        console.log(`[connector] ai "${s.username}" place ${prevPlace} -> ${s.placeId}`);
      }
      break;
    }
    case "command": {
      // a human relays "/ai <text>" — apply it to every AI in the room
      const r = rooms.get(s.roomCode);
      if (r) for (const ai of r.ais.values()) {
        const oneShots = parseCommand(ai, msg.text);
        if (oneShots) for (const a of oneShots) send(ai, { type: "act", actions: [a] });
      }
      break;
    }
    case "chat": {
      // the AI client relays a chat line it heard in game. Think about it
      // (LLM or rule-based) and send back something to say + do.
      const speaker = msg.from || "someone";
      if (s.role !== "ai") break;                       // only AIs act on heard chat
      if (speaker === s.username) break;                 // ignore our own messages
      const human = pairedHuman(s);
      onChat(s, human, msg.text || "", speaker, llm)
        .then((actions) => { if (actions && actions.length) send(s, { type: "act", actions }); })
        .catch((e) => console.warn("[connector] onChat error:", e.message));
      break;
    }
    case "waypoints": {
      const r = room(s.roomCode);
      if (Array.isArray(msg.points)) r.waypoints = msg.points;
      break;
    }
    case "scriptResult": {
      // the client ran a script the brain wrote; remember the outcome so the
      // next think() can fix it, and log it. A fresh result is worth replanning.
      s.lastScriptResult = { id: msg.id, ok: !!msg.ok, err: msg.err || null, at: Date.now() };
      if (s.role === "ai") mem(s.id).planDue = true;
      console.log(`[connector] scriptResult #${msg.id} ok=${s.lastScriptResult.ok}${msg.err ? " err=" + msg.err : ""}`);
      break;
    }
    case "event": {
      // the client reports a gameplay event (died / stuck / reachedTarget / ...).
      // Keep a short ring buffer the planner reads, and nudge a replan now.
      if (s.role !== "ai") break;
      if (!s.events) s.events = [];
      s.events.push({ event: msg.event || "event", info: msg.info || null, at: Date.now() });
      if (s.events.length > MAX_EVENTS) s.events.splice(0, s.events.length - MAX_EVENTS);
      mem(s.id).planDue = true;
      break;
    }
    case "bye":
      dropSession(s.id);
      break;
  }
}

// Run the LLM planner for one AI if it's in an autonomous mode and either due
// on the clock or nudged by an event. Guards against overlapping async calls.
function maybePlan(ai) {
  if (llm.PROVIDER === "none") return;
  const m = mem(ai.id);
  if (!AUTO_MODES[m.mode]) return;
  if (ai._planning) return;                        // one in flight already
  const now = Date.now();
  if (!m.planDue && now - (m.lastPlan || 0) < AUTONOMY_MS) return;
  m.planDue = false;
  m.lastPlan = now;
  ai._planning = true;
  plan(ai, pairedHuman(ai), llm)
    .then((actions) => { if (actions && actions.length) send(ai, { type: "act", actions }); })
    .catch((e) => console.warn("[connector] plan error:", e.message))
    .finally(() => { ai._planning = false; });
}

// ---------------------------------------------------------------------------
// tick: drive every AI
// ---------------------------------------------------------------------------
setInterval(() => {
  const now = Date.now();
  for (const s of [...sessions.values()]) {
    if (now - s.lastSeen > STALE_MS) { dropSession(s.id); continue; }
  }
  for (const r of rooms.values()) {
    for (const ai of r.ais.values()) {
      const human = pairedHuman(ai);
      // rule-based reflexes / follow / race every tick…
      const actions = decide(ai, human, r.waypoints, DECIDE_OPTS);
      if (actions && actions.length) send(ai, { type: "act", actions });
      // …and the LLM planner on its own slower cadence when in an auto mode.
      maybePlan(ai);
      // keep a snapshot so a teleport/reconnect in this room resumes the goal
      const m = mem(ai.id);
      if (m.mode && m.mode !== "follow" && m.mode !== "idle") {
        r.resume = { mode: m.mode, goal: m.goal, cycle: m.cycle };
      }
    }
  }
}, TICK_MS);

// ---------------------------------------------------------------------------
// HTTP (health, info, join, poll)
// ---------------------------------------------------------------------------
function readJson(req, cb) {
  let body = "";
  req.on("data", (c) => { body += c; if (body.length > 1e6) req.destroy(); });
  req.on("end", () => { try { cb(body ? JSON.parse(body) : {}); } catch (e) { cb(null); } });
  req.on("error", () => cb(null));
}
function json(res, code, obj) {
  const s = JSON.stringify(obj);
  res.writeHead(code, { "Content-Type": "application/json", "Access-Control-Allow-Origin": "*" });
  res.end(s);
}

// Shared handling for the two client request shapes, so POST and GET-only
// clients hit exactly the same room/session logic.
function doJoin(b, res) {
  if (!b) return json(res, 400, { error: "bad json" });
  const s = makeSession({ role: b.role, roomCode: b.room, username: b.username, placeId: b.placeId });
  if (b.caps && typeof b.caps === "object") s.caps = b.caps;
  const human = pairedHuman(s);
  json(res, 200, { sessionId: s.id, role: s.role, room: s.roomCode, paired: human ? human.username : null });
}
function doPoll(b, res) {
  if (!b || !b.sessionId) return json(res, 400, { error: "missing sessionId" });
  const s = sessions.get(b.sessionId);
  if (!s) return json(res, 410, { error: "unknown session, rejoin" });
  if (b.state) handleMessage(s, { type: "state", state: b.state, username: b.username });
  if (b.command) handleMessage(s, { type: "command", text: b.command });
  if (b.waypoints) handleMessage(s, { type: "waypoints", points: b.waypoints });
  if (b.chat) {
    const lines = Array.isArray(b.chat) ? b.chat : [b.chat];
    for (const c of lines) handleMessage(s, { type: "chat", from: c.from, text: c.text });
  }
  if (Array.isArray(b.events)) for (const ev of b.events) handleMessage(s, ev);
  if (s.role === "ai") {
    const human = pairedHuman(s);
    const r = room(s.roomCode);
    const actions = decide(s, human, r.waypoints, DECIDE_OPTS);
    if (actions && actions.length) s.outbox.push({ type: "act", actions });
  }
  const out = s.outbox.splice(0, s.outbox.length);
  json(res, 200, { ok: true, messages: out, paired: (pairedHuman(s) || {}).username || null });
}
// pull the JSON body out of a GET request's ?b=<url-encoded json> query param
function queryBody(req) {
  const q = (req.url || "").split("?")[1] || "";
  for (const pair of q.split("&")) {
    const i = pair.indexOf("=");
    if (i > 0 && pair.slice(0, i) === "b") {
      try { return JSON.parse(decodeURIComponent(pair.slice(i + 1))); } catch (e) { return null; }
    }
  }
  return {};
}

const server = http.createServer((req, res) => {
  const url = (req.url || "/").split("?")[0];

  if (req.method === "GET" && url === "/healthz") return json(res, 200, { ok: true });
  // GET-only transport (lowest-UNC executors): body arrives as ?b=<json>
  if (req.method === "GET" && url === "/join") return doJoin(queryBody(req), res);
  if (req.method === "GET" && url === "/poll") return doPoll(queryBody(req), res);
  if (req.method === "GET" && url === "/") {
    const aiCount = [...sessions.values()].filter((s) => s.role === "ai").length;
    const humanCount = [...sessions.values()].filter((s) => s.role === "human").length;
    res.writeHead(200, { "Content-Type": "text/html" });
    return res.end(`<!doctype html><meta charset=utf-8><title>Roblox AI connector</title>
<style>body{font:15px system-ui;max-width:640px;margin:48px auto;padding:0 16px;color:#111}code{background:#f0f0f3;padding:2px 6px;border-radius:6px}</style>
<h1>Roblox AI connector</h1><p>Online. Rooms: ${rooms.size} · humans: ${humanCount} · AIs: ${aiCount}.</p>
<p>Point the loadstring's <code>CONNECTOR_URL</code> at this host. WebSocket at <code>/ws</code>, HTTP poll at <code>/join</code> + <code>/poll</code>.</p>`);
  }

  if (req.method === "OPTIONS") {
    res.writeHead(204, { "Access-Control-Allow-Origin": "*", "Access-Control-Allow-Headers": "*", "Access-Control-Allow-Methods": "POST,GET,OPTIONS" });
    return res.end();
  }

  if (req.method === "POST" && url === "/join") return readJson(req, (b) => doJoin(b, res));
  if (req.method === "POST" && url === "/poll") return readJson(req, (b) => doPoll(b, res));

  json(res, 404, { error: "not found" });
});

// ---------------------------------------------------------------------------
// WebSocket
// ---------------------------------------------------------------------------
if (WebSocketServer) {
  const wss = new WebSocketServer({ server, path: "/ws" });
  wss.on("connection", (ws, req) => {
    let s = null;
    ws.on("message", (data) => {
      let msg; try { msg = JSON.parse(data.toString()); } catch (e) { return; }
      if (!s) {
        if (msg.type !== "hello") { ws.send(JSON.stringify({ type: "error", error: "send hello first" })); return; }
        s = makeSession({ role: msg.role, roomCode: msg.room, username: msg.username, placeId: msg.placeId, ws });
        if (msg.caps && typeof msg.caps === "object") s.caps = msg.caps;
        const human = pairedHuman(s);
        ws.send(JSON.stringify({ type: "welcome", sessionId: s.id, role: s.role, room: s.roomCode, paired: human ? human.username : null }));
        return;
      }
      handleMessage(s, msg);
    });
    ws.on("close", () => { if (s) dropSession(s.id); });
    ws.on("error", () => { if (s) dropSession(s.id); });
  });
}

server.listen(PORT, () => {
  console.log(`[connector] listening on :${PORT}  (ws:${WebSocketServer ? " on /ws" : " disabled"}, http poll on /join + /poll, tick ${TICK_MS}ms)`);
  console.log(`[connector] brain: ${llm.PROVIDER}${llm.PROVIDER === "claude" ? " (" + llm.CLAUDE_MODEL + ")" : llm.PROVIDER === "openai" ? " (" + llm.OPENAI_MODEL + ")" : " — rule-based, set ANTHROPIC_API_KEY or OPENAI_API_KEY for a real brain"}`);
});
