// brain.js — decides what the AI character should do each tick.
//
// It is deliberately simple and rule-based so it works out of the box, with a
// clean place to drop in an LLM later (see decideWithLLM stub at the bottom).
//
// Input: the AI session's own state, the human it is paired with, and the
// latest command the human sent. Output: a list of action objects the Lua
// client knows how to execute (see client/AIPlayer.lua -> executeAction).

const DIST = (a, b) => {
  if (!a || !b) return Infinity;
  const dx = a.x - b.x, dy = a.y - b.y, dz = a.z - b.z;
  return Math.sqrt(dx * dx + dy * dy + dz * dz);
};

// Per-room / per-session scratch memory (mode, waypoint index, etc.)
const memory = new Map(); // sessionId -> { mode, raceIdx, lastJump }

function mem(sessionId) {
  let m = memory.get(sessionId);
  if (!m) {
    m = {
      mode: "follow", goal: null, raceIdx: 0, lastJump: 0, lastPlan: 0, planDue: false,
      cycle: null, cycleIdx: 0, lastCycle: 0, // repeatable routine for grind/farm
    };
    memory.set(sessionId, m);
  }
  return m;
}

// modes the LLM planner drives. decide() stays out of their way EXCEPT that in
// grind/farm it cheaply replays a stored cycle between (rarer) LLM re-plans.
const AUTO_MODES = { auto: true, explore: true, play: true, grind: true, farm: true };
// how often (ms) a stored grind cycle advances one step on the plain tick
const CYCLE_MS = Number(process.env.CYCLE_MS || 2200);

// Parse a free-text command from the human into a mode / one-shot action.
// Commands (typed by the human as "/ai <cmd>" in game, or sent from a UI):
//   come / here        -> walk to me
//   follow [me|name]   -> follow continuously (default)
//   stop / stay        -> stop moving
//   jump               -> jump once
//   race               -> run the room's waypoints in order
//   touch <name>       -> firetouchinterest the nearest part whose name matches
//   click <name>       -> click the GUI button whose text/name matches
//   fire <remote>      -> FireServer on a remote by name
//   say <text>         -> chat
function parseCommand(session, text) {
  const m = mem(session.id);
  const raw = (text || "").trim();
  const lower = raw.toLowerCase();
  const rest = (kw) => raw.slice(raw.toLowerCase().indexOf(kw) + kw.length).trim();

  if (!lower) return null;
  if (/^(come|here|cmere|come here)\b/.test(lower)) { m.mode = "come"; return null; }
  if (/^(stop|stay|wait|halt)\b/.test(lower)) { m.mode = "idle"; return [{ type: "stop" }]; }
  if (/^follow\b/.test(lower)) { m.mode = "follow"; return null; }
  if (/^race\b/.test(lower)) { m.mode = "race"; m.raceIdx = 0; return null; }
  if (/^(grind|farm|collect|sell)\b/.test(lower)) { m.mode = "grind"; m.goal = raw; m.cycle = null; m.cycleIdx = 0; m.planDue = true; return null; }
  if (/^(play|win|beat|explore|auto|go)\b/.test(lower)) { m.mode = "auto"; m.goal = raw; m.planDue = true; return null; }
  if (/^jump\b/.test(lower)) return [{ type: "jump" }];
  if (/^touch\b/.test(lower)) return [{ type: "touch", match: rest("touch") }];
  if (/^(buy|purchase)\b/.test(lower)) return [{ type: "buy", match: rest(lower.startsWith("purchase") ? "purchase" : "buy") }];
  if (/^click\b/.test(lower)) return [{ type: "clickGui", match: rest("click") }];
  if (/^press\b/.test(lower)) return [{ type: "clickGui", match: rest("press") }];
  if (/^fire\b/.test(lower)) return [{ type: "fireRemote", match: rest("fire"), args: [] }];
  if (/^say\b/.test(lower)) return [{ type: "chat", text: rest("say") }];
  return null;
}

// No-LLM AUTOPILOT: lets the bot self-drive in auto/explore/play modes with no
// API key. Heuristic, not clever: head through checkpoints in order, else poke
// the nearest ProximityPrompt / press an obvious start button / touch a nearby
// pad, else wander so it keeps exploring. Reflex auto-jump is on the client.
function autopilot(session, human, waypoints) {
  const m = mem(session.id);
  const self = session.state || {};
  const pos = self.pos;
  const now = Date.now();
  if (!pos) return [];
  if (!m.visited) m.visited = {};

  // 1) progress through checkpoints/stages in rough order
  const cps = Array.isArray(self.checkpoints) ? self.checkpoints : [];
  if (cps.length) {
    // pick the nearest checkpoint we haven't marked visited yet
    let best = null, bestD = Infinity;
    for (const c of cps) {
      if (!c || !c.pos || m.visited[c.name]) continue;
      const d = DIST(pos, c.pos);
      if (d < bestD) { best = c; bestD = d; }
    }
    if (best) {
      if (bestD < 8) { m.visited[best.name] = true; }      // reached it
      else { return [{ type: "moveTo", x: best.pos.x, y: best.pos.y, z: best.pos.z }]; }
    } else {
      m.visited = {}; // all seen — allow another lap / re-scan
    }
  }

  // 2) poke the nearest ProximityPrompt occasionally (doors, pickups, shops)
  if (Array.isArray(self.prompts) && self.prompts.length && now - (m.lastPoke || 0) > 1500) {
    m.lastPoke = now;
    const p = self.prompts[0];
    return [{ type: "prompt", match: (p && (p.text || p.action)) || "" }];
  }

  // 3) press an obvious "play/start/continue" GUI button if present
  if (Array.isArray(self.buttons) && now - (m.lastBtn || 0) > 2500) {
    const hit = self.buttons.find((b) => /\b(play|start|begin|continue|next|claim|spin|open)\b/i.test(String(b)));
    if (hit) { m.lastBtn = now; return [{ type: "clickGui", match: String(hit) }]; }
  }

  // 4) nothing obvious — wander to keep exploring (and occasionally jump)
  if (now - (m.lastWander || 0) > 2000) {
    m.lastWander = now;
    const ang = Math.random() * Math.PI * 2, r = 18 + Math.random() * 22;
    const out = [{ type: "moveTo", x: pos.x + Math.cos(ang) * r, y: pos.y, z: pos.z + Math.sin(ang) * r }];
    if (self.stuck) out.push({ type: "jump" });
    return out;
  }
  return [];
}

// Main per-tick decision. Returns an array of actions (possibly empty).
// opts.autopilot = true makes auto modes self-drive here (used when no LLM).
function decide(session, human, waypoints, opts) {
  const m = mem(session.id);
  const self = session.state || {};
  const selfPos = self.pos;
  const humanPos = human && human.state && human.state.pos;
  const now = Date.now();
  const actions = [];

  // grind/farm: if the planner has stored a repeatable cycle, replay it one
  // step at a time on a slow cadence — cheap, resilient grinding that keeps
  // going between (rare) LLM re-plans and even if the LLM is briefly down.
  if ((m.mode === "grind" || m.mode === "farm") && Array.isArray(m.cycle) && m.cycle.length) {
    if (now - (m.lastCycle || 0) >= CYCLE_MS) {
      m.lastCycle = now;
      const step = m.cycle[m.cycleIdx % m.cycle.length];
      m.cycleIdx = (m.cycleIdx + 1) % m.cycle.length;
      if (step && step.type) return [step];
    }
    return [];
  }

  // auto modes: with an LLM the planner sets targets (tick adds nothing); with
  // no LLM, the built-in autopilot self-drives so it still plays for free.
  if (AUTO_MODES[m.mode]) return opts && opts.autopilot ? autopilot(session, human, waypoints) : [];

  // auto-jump if the client reported it is stuck
  if (self.stuck && now - m.lastJump > 1200) {
    actions.push({ type: "jump" });
    m.lastJump = now;
  }

  switch (m.mode) {
    case "idle":
      break;

    case "come":
      if (humanPos) actions.push({ type: "moveTo", x: humanPos.x, y: humanPos.y, z: humanPos.z });
      if (humanPos && selfPos && DIST(selfPos, humanPos) < 6) m.mode = "follow"; // arrived -> resume following
      break;

    case "race":
      if (waypoints && waypoints.length) {
        const wp = waypoints[Math.min(m.raceIdx, waypoints.length - 1)];
        actions.push({ type: "moveTo", x: wp.x, y: wp.y, z: wp.z });
        if (selfPos && DIST(selfPos, wp) < 8) {
          if (m.raceIdx < waypoints.length - 1) m.raceIdx++;
          else m.mode = "follow"; // finished the course
        }
      } else {
        m.mode = "follow";
      }
      break;

    case "follow":
    default:
      // stay a few studs from the human so it plays alongside, not on top of
      if (human && human.state && human.username) {
        actions.push({ type: "follow", target: human.username, distance: 5 });
      } else if (humanPos) {
        actions.push({ type: "moveTo", x: humanPos.x, y: humanPos.y, z: humanPos.z });
      }
      break;
  }

  return actions;
}

// Apply actions that only change the AI's standing mode (come/follow/race/stop)
// to memory, and return the rest as one-shot actions to send to the client now.
// `say` (from the LLM) becomes a chat action at the front.
function applyActions(session, say, actions, goal) {
  const m = mem(session.id);
  const out = [];
  if (goal) m.goal = goal;
  if (say) out.push({ type: "chat", text: say });
  for (const a of actions || []) {
    switch (a.type) {
      case "come": m.mode = "come"; break;
      case "follow": m.mode = "follow"; break;
      case "race": m.mode = "race"; m.raceIdx = 0; break;
      case "auto": case "explore": case "play": m.mode = "auto"; break;
      case "grind": case "farm":
        m.mode = "grind";
        if (Array.isArray(a.cycle)) { m.cycle = a.cycle.filter((c) => c && typeof c.type === "string").slice(0, 8); m.cycleIdx = 0; m.lastCycle = 0; }
        break;
      case "setCycle":
        // define/replace the repeatable grind routine and switch to grind mode
        m.mode = "grind";
        m.cycle = Array.isArray(a.cycle) ? a.cycle.filter((c) => c && typeof c.type === "string").slice(0, 8) : null;
        m.cycleIdx = 0; m.lastCycle = 0;
        break;
      case "setGoal": if (a.goal) m.goal = a.goal; if (!AUTO_MODES[m.mode]) m.mode = "auto"; break;
      case "stop": m.mode = "idle"; m.cycle = null; out.push({ type: "stop" }); break;
      // one-shot actions the Lua client performs directly
      case "moveTo": case "jump": case "touch": case "clickGui": case "fireRemote":
      case "prompt": case "click": case "sit": case "respawn": case "chat": case "buy":
        out.push(a); break;
      default: break; // ignore unknown action types
    }
  }
  return out;
}

// Called when the AI hears a chat line. Uses the LLM if one is configured,
// otherwise falls back to the rule-based "/ai <cmd>" parser. Returns the list
// of actions to send to the Lua client now (mode changes are stored).
function buildCtx(session, human, extra) {
  const m = mem(session.id);
  return Object.assign({
    mode: m.mode, goal: m.goal,
    humanName: human && human.username,
    humanPos: human && human.state && human.state.pos,
    state: session.state || {},
    caps: session.caps || null,
    events: (session.events || []).slice(-6),
    lastScriptResult: session.lastScriptResult || null,
  }, extra || {});
}

function finish(session, out) {
  const actions = applyActions(session, out.say, out.actions, out.goal);
  if (out.script) {
    session.scriptSeq = (session.scriptSeq || 0) + 1;
    actions.push({ type: "runScript", id: session.scriptSeq, code: out.script });
  }
  return actions;
}

// AI heard a chat line — think about it (LLM) or fall back to a slash command.
async function onChat(session, human, text, speaker, llm) {
  if (llm && llm.PROVIDER !== "none") {
    const out = await llm.think(buildCtx(session, human, { kind: "chat", speaker, text }));
    if (out) return finish(session, out);
  }
  const oneShots = parseCommand(session, text);
  return oneShots || [];
}

// Autonomous planning tick/event — only when the AI is in an LLM-driven mode.
// Rate-limited by the caller; also fired on events (died/stuck/reachedTarget).
async function plan(session, human, llm) {
  const m = mem(session.id);
  if (!AUTO_MODES[m.mode] || !llm || llm.PROVIDER === "none") return [];
  const out = await llm.think(buildCtx(session, human, { kind: "plan" }));
  if (out) return finish(session, out);
  return [];
}

module.exports = { decide, parseCommand, applyActions, onChat, plan, mem, memory, DIST, AUTO_MODES };
