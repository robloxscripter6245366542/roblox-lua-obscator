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
  if (!m) { m = { mode: "follow", raceIdx: 0, lastJump: 0 }; memory.set(sessionId, m); }
  return m;
}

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
  if (/^jump\b/.test(lower)) return [{ type: "jump" }];
  if (/^touch\b/.test(lower)) return [{ type: "touch", match: rest("touch") }];
  if (/^click\b/.test(lower)) return [{ type: "clickGui", match: rest("click") }];
  if (/^press\b/.test(lower)) return [{ type: "clickGui", match: rest("press") }];
  if (/^fire\b/.test(lower)) return [{ type: "fireRemote", match: rest("fire"), args: [] }];
  if (/^say\b/.test(lower)) return [{ type: "chat", text: rest("say") }];
  return null;
}

// Main per-tick decision. Returns an array of actions (possibly empty).
function decide(session, human, waypoints) {
  const m = mem(session.id);
  const self = session.state || {};
  const selfPos = self.pos;
  const humanPos = human && human.state && human.state.pos;
  const now = Date.now();
  const actions = [];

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
function applyActions(session, say, actions) {
  const m = mem(session.id);
  const out = [];
  if (say) out.push({ type: "chat", text: say });
  for (const a of actions || []) {
    switch (a.type) {
      case "come": m.mode = "come"; break;
      case "follow": m.mode = "follow"; break;
      case "race": m.mode = "race"; m.raceIdx = 0; break;
      case "stop": m.mode = "idle"; out.push({ type: "stop" }); break;
      case "moveTo": case "jump": case "touch": case "clickGui": case "fireRemote": case "chat":
        out.push(a); break;
      default: break; // ignore unknown action types
    }
  }
  return out;
}

// Called when the AI hears a chat line. Uses the LLM if one is configured,
// otherwise falls back to the rule-based "/ai <cmd>" parser. Returns the list
// of actions to send to the Lua client now (mode changes are stored).
async function onChat(session, human, text, speaker, llm) {
  if (llm && llm.PROVIDER !== "none") {
    const self = session.state || {};
    const ctx = {
      speaker, text,
      youPos: self.pos,
      humanName: human && human.username,
      humanPos: human && human.state && human.state.pos,
      nearbyParts: self.parts, buttons: self.buttons, nearbyPlayers: self.players,
      lastScriptResult: session.lastScriptResult || null, // so it can fix a failed script
    };
    const out = await llm.think(ctx);
    if (out) {
      const actions = applyActions(session, out.say, out.actions);
      if (out.script) {
        session.scriptSeq = (session.scriptSeq || 0) + 1;
        actions.push({ type: "runScript", id: session.scriptSeq, code: out.script });
      }
      return actions;
    }
  }
  // no LLM (or it errored): treat the text as a slash command
  const oneShots = parseCommand(session, text);
  return oneShots || [];
}

module.exports = { decide, parseCommand, applyActions, onChat, mem, memory, DIST };
