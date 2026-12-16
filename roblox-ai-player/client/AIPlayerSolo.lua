-- AIPlayerSolo.lua — a self-contained Roblox AI player.
--
--   loadstring(game:HttpGet("<raw url of this file>"))()
--
-- Two brains in one file:
--   * REAL AI  — if you give it an API key, it calls Claude or ChatGPT directly
--                from inside Roblox and the LLM decides every move (real AI).
--   * autopilot — if no key, a built-in heuristic plays obbies on its own.
-- Either way the fast reflexes (auto-jump gaps/obstacles, stuck recovery) run
-- locally so movement stays smooth between decisions.
--
-- ============ GIVE IT A REAL AI BRAIN (recommended) ============
-- Set your key BEFORE the loadstring (so the key is NEVER in any hosted file):
--
--   getgenv().AI_PROVIDER = "claude"            -- or "openai"
--   getgenv().AI_KEY      = "sk-ant-..."        -- your key
--   loadstring(game:HttpGet("<raw url>"))()
--
-- Costs money (your key, your account). A fast loop adds up — set
-- getgenv().AI_MODEL = "claude-haiku-5-5" (or "gpt-4o-mini") to keep it cheap.
-- NEVER paste your key into a public gist/repo — use getgenv() as above.
--
-- ToS note: executors + automation break Roblox's rules and can get you banned.

--========================== CONFIG ==========================--
local AUTOSTART  = true
local AI_PROVIDER = (getgenv and getgenv().AI_PROVIDER) or "none"   -- "claude" | "openai" | "none"
local AI_KEY      = (getgenv and getgenv().AI_KEY) or ""
local AI_MODEL    = (getgenv and getgenv().AI_MODEL) or ""           -- blank = provider default
local THINK_STEP  = 2.5    -- seconds between AI/heuristic decisions
local REACH       = 8      -- studs: "arrived"
local SCAN_RANGE  = 140    -- studs: how far to look
local CP_WORDS    = { "checkpoint", "stage", "flag", "finish", "end", "goal", "win", "pad", "portal" }
local BTN_WORDS   = { "play", "start", "begin", "continue", "next", "claim", "spawn", "respawn" }
--============================================================--

local Players     = game:GetService("Players")
local RunService  = game:GetService("RunService")
local Pathfinding = game:GetService("PathfindingService")
local HttpService = game:GetService("HttpService")
local LP = Players.LocalPlayer
local function log(...) print("[AIPlayerSolo]", ...) end

-- ---- executor helpers (all optional; guarded) ----
local genv = (type(getgenv) == "function" and getgenv()) or nil
local fenv = (type(getfenv) == "function" and getfenv()) or nil
local function lookup(n)
  local ok, v
  if genv then ok, v = pcall(function() return genv[n] end); if ok and v ~= nil then return v end end
  if fenv then ok, v = pcall(function() return fenv[n] end); if ok and v ~= nil then return v end end
  ok, v = pcall(function() return (getfenv and getfenv(0) or _G)[n] end); if ok and v ~= nil then return v end
  ok, v = pcall(function() return _G[n] end); if ok and v ~= nil then return v end
  return nil
end
local function resolve(...) for _, n in ipairs({ ... }) do local v = lookup(n); if v ~= nil then return v end end return nil end
local _firetouch  = resolve("firetouchinterest", "fireTouchInterest")
local _fireprompt = resolve("fireproximityprompt", "fireProximityPrompt")
local _firesignal = resolve("firesignal", "fireSignal")
local _getconns   = resolve("getconnections", "get_signal_cons", "getConnections")
local _syn, _http, _fluxus = resolve("syn"), resolve("http"), resolve("fluxus")
local _request = resolve("request", "http_request", "httprequest", "httpRequest")
  or (_syn and _syn.request) or (_http and _http.request) or (_fluxus and _fluxus.request)
local VIM = (function() local ok, v = pcall(function() return game:GetService("VirtualInputManager") end) return ok and v or nil end)()

-- ---- character ----
local function parts()
  local c = LP.Character
  if not c then return nil end
  return c, c:FindFirstChildOfClass("Humanoid"), c:FindFirstChild("HumanoidRootPart")
end
local rayParams = RaycastParams.new()
rayParams.FilterType = Enum.RaycastFilterType.Exclude
local function refreshFilter()
  local list = {}
  for _, p in ipairs(Players:GetPlayers()) do if p.Character then list[#list + 1] = p.Character end end
  rayParams.FilterDescendantsInstances = list
end

-- ---- movement + reflexes ----
local target = nil
local lastJump, lastStrafe, stuckSince, lastDist = 0, 0, 0, math.huge
local stuck = false
local function grounded(hum) return hum and hum.FloorMaterial ~= Enum.Material.Air end
local function senseAhead()
  local _, _, hrp = parts(); if not hrp then return nil end
  local look = hrp.CFrame.LookVector; local flat = Vector3.new(look.X, 0, look.Z)
  if flat.Magnitude < 0.1 then return nil end
  flat = flat.Unit; local o = hrp.Position
  local obstacle = workspace:Raycast(o, flat * 4.5, rayParams)
  local gap = not workspace:Raycast(o + flat * 5 + Vector3.new(0, 1, 0), Vector3.new(0, -12, 0), rayParams)
  return { obstacle = obstacle ~= nil, gap = gap }
end
local function doJump(hum) if os.clock() - lastJump > 0.6 then hum.Jump = true; lastJump = os.clock() end end
local function navigate()
  local _, hum, hrp = parts()
  if not hum or not hrp or not target then return end
  hum:MoveTo(target)
  local dist = (Vector3.new(hrp.Position.X, 0, hrp.Position.Z) - Vector3.new(target.X, 0, target.Z)).Magnitude
  local s = senseAhead()
  if s and (s.obstacle or s.gap) and grounded(hum) then doJump(hum) end
  if dist > 4 and math.abs(dist - lastDist) < 0.25 then
    if stuckSince == 0 then stuckSince = os.clock() end
    if os.clock() - stuckSince > 0.7 then
      stuck = true
      if grounded(hum) then doJump(hum) end
      if os.clock() - lastStrafe > 0.8 then
        lastStrafe = os.clock()
        local side = (os.clock() % 1.6 < 0.8) and 1 or -1
        hum:MoveTo(hrp.Position + hrp.CFrame.RightVector * (6 * side))
      end
    end
  else stuckSince = 0; stuck = false end
  lastDist = dist
end
local function pathTo(dest)
  local _, hum, hrp = parts()
  if not hum or not hrp or not dest then return end
  local ok, path = pcall(function()
    local p = Pathfinding:CreatePath({ AgentCanJump = true, AgentRadius = 2, AgentHeight = 5, WaypointSpacing = 4 })
    p:ComputeAsync(hrp.Position, dest); return p
  end)
  if ok and path and path.Status == Enum.PathStatus.Success then
    for _, wp in ipairs(path:GetWaypoints()) do
      if wp.Action == Enum.PathWaypointAction.Jump then hum.Jump = true end
      target = wp.Position
      local t0 = os.clock()
      repeat task.wait(0.1) local _, _, h = parts()
      until not h or (Vector3.new(h.Position.X, 0, h.Position.Z) - Vector3.new(wp.Position.X, 0, wp.Position.Z)).Magnitude < 5 or os.clock() - t0 > 4
    end
  else target = dest end
end

-- ---- interaction (match-based, for both brains) ----
local function matchesAny(name, words) name = string.lower(name or ""); for _, w in ipairs(words) do if string.find(name, w, 1, true) then return true end end return false end
local function nearestByClass(class, isA, match)
  match = string.lower(match or "")
  local _, _, hrp = parts(); local best, bestD = nil, math.huge
  for _, d in ipairs(workspace:GetDescendants()) do
    local ok = isA and d:IsA(class) or d.ClassName == class
    if ok then
      local ref = d:IsA("BasePart") and d or (d.Parent and d.Parent:IsA("BasePart") and d.Parent) or nil
      local nm = string.lower((d.Name or "") .. " " .. (d:IsA("ProximityPrompt") and ((d.ObjectText or "") .. " " .. (d.ActionText or "")) or ""))
      if (match == "" or string.find(nm, match, 1, true)) and ref and hrp then
        local dd = (ref.Position - hrp.Position).Magnitude
        if dd < bestD and dd < SCAN_RANGE then best, bestD = d, dd end
      end
    end
  end
  return best
end
local function touchByMatch(m)
  local p = nearestByClass("BasePart", true, m); local _, _, hrp = parts()
  if not p or not hrp then return end
  if _firetouch then pcall(function() _firetouch(hrp, p, 0); task.wait(0.05); _firetouch(hrp, p, 1) end) else task.spawn(pathTo, p.Position) end
end
local function promptByMatch(m)
  local p = nearestByClass("ProximityPrompt", true, m); if not p then return end
  if _fireprompt then pcall(_fireprompt, p, 0) else local r = p.Parent if r and r:IsA("BasePart") then task.spawn(pathTo, r.Position) end end
end
local function findButton(m)
  m = string.lower(m or ""); local pg = LP:FindFirstChild("PlayerGui"); if not pg then return nil end
  for _, d in ipairs(pg:GetDescendants()) do
    if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
      local label = string.lower((d:IsA("TextButton") and d.Text ~= "" and d.Text) or d.Name)
      if m == "" or string.find(label, m, 1, true) then return d end
    end
  end
  return nil
end
local function clickButton(btn)
  if type(btn) == "string" then btn = findButton(btn) end
  if not btn then return end
  if _firesignal then pcall(function() _firesignal(btn.MouseButton1Click) end); pcall(function() _firesignal(btn.Activated) end); return end
  if _getconns then local ok = pcall(function() for _, c in ipairs(_getconns(btn.MouseButton1Click)) do c:Fire() end end) if ok then return end end
  if VIM then
    local pos, size = btn.AbsolutePosition, btn.AbsoluteSize
    local x, y = pos.X + size.X / 2, pos.Y + size.Y / 2 + 36
    pcall(function() VIM:SendMouseButtonEvent(x, y, 0, true, game, 0); task.wait(0.05); VIM:SendMouseButtonEvent(x, y, 0, false, game, 0) end)
  end
end
local function buyByMatch(m)
  local b = (m and m ~= "" and findButton(m)) or findButton("buy") or findButton("purchase") or findButton("confirm")
  if b then clickButton(b) end
end
local function say(text)
  if not text or text == "" then return end
  pcall(function()
    local TCS = game:GetService("TextChatService")
    if TCS.ChatVersion == Enum.ChatVersion.TextChatService then
      local ch = TCS:FindFirstChild("TextChannels"); ch = ch and ch:FindFirstChild("RBXGeneral")
      if ch then ch:SendAsync(text) end
    end
  end)
end

-- ---- perception snapshot (for the LLM, and the heuristic) ----
local visited = {}
local function round(n) return n and math.floor(n * 10) / 10 or nil end
local function vec(p) return p and { x = round(p.X), y = round(p.Y), z = round(p.Z) } or nil end
local function snapshot()
  local _, hum, hrp = parts(); local st = { checkpoints = {}, prompts = {}, buttons = {}, stats = {} }
  if hrp then st.pos = vec(hrp.Position) end
  if hum then st.health = round(hum.Health); st.grounded = grounded(hum); st.sit = hum.Sit end
  st.stuck = stuck
  if hrp then
    local seen = {}
    for _, d in ipairs(workspace:GetDescendants()) do
      local ref = d:IsA("BasePart") and d or (d.Parent and d.Parent:IsA("BasePart") and d.Parent) or nil
      local within = ref and (ref.Position - hrp.Position).Magnitude < SCAN_RANGE
      if within then
        if d:IsA("BasePart") and matchesAny(d.Name, CP_WORDS) and not seen[d.Name] and #st.checkpoints < 12 then
          seen[d.Name] = true
          st.checkpoints[#st.checkpoints + 1] = { name = d.Name, pos = vec(d.Position), done = visited[d:GetFullName()] == true }
        elseif d:IsA("ProximityPrompt") and d.Enabled and #st.prompts < 10 then
          st.prompts[#st.prompts + 1] = (d.ObjectText ~= "" and d.ObjectText) or d.ActionText or d.Name
        end
      end
    end
  end
  local pg = LP:FindFirstChild("PlayerGui")
  if pg then for _, d in ipairs(pg:GetDescendants()) do
    if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible and #st.buttons < 16 then
      st.buttons[#st.buttons + 1] = (d:IsA("TextButton") and d.Text ~= "" and d.Text) or d.Name
    end
  end end
  local ls = LP:FindFirstChild("leaderstats")
  if ls then for _, v in ipairs(ls:GetChildren()) do st.stats[v.Name] = tostring(v.Value) end end
  return st
end

-- ---- execute one action (both brains emit these) ----
local function doAction(a)
  if type(a) ~= "table" or not a.type then return end
  local t = a.type
  if t == "moveTo" and a.x then task.spawn(pathTo, Vector3.new(a.x, a.y, a.z))
  elseif t == "jump" then local _, hum = parts() if hum then hum.Jump = true end
  elseif t == "touch" then touchByMatch(a.match)
  elseif t == "prompt" then promptByMatch(a.match)
  elseif t == "clickGui" then clickButton(a.match)
  elseif t == "buy" then buyByMatch(a.match)
  elseif t == "say" then say(a.text)
  elseif t == "respawn" then local _, hum = parts() if hum then hum.Health = 0 end
  elseif t == "wander" then local _, _, hrp = parts() if hrp then local ang, r = math.random() * math.pi * 2, 20 + math.random() * 20; target = hrp.Position + Vector3.new(math.cos(ang) * r, 0, math.sin(ang) * r) end
  elseif t == "finish" then log("AI says the course is finished 🎉") end
end

-- ======================= REAL AI (LLM) BRAIN =======================
local SYS = [[You are an AI playing a Roblox game (often an obby) as the local player.
You receive a JSON world snapshot (your pos/health/grounded/stuck, nearby checkpoints with coords and done flags, ProximityPrompts, on-screen buttons, leaderstats).
Reply with ONLY JSON, no prose: {"say":"<short, optional>","actions":[<Action>...]}
Actions: {"type":"moveTo","x":N,"y":N,"z":N} walk to coords (use the next undone checkpoint's pos);
{"type":"jump"}; {"type":"touch","match":"<part>"}; {"type":"prompt","match":"<text>"};
{"type":"clickGui","match":"<button text>"}; {"type":"buy","match":"<item>"}; {"type":"wander"};
{"type":"say","text":"..."}; {"type":"respawn"}; {"type":"finish"} when the course/goal is done.
Pick 1-2 good actions. Reflex auto-jump is handled for you; focus on where to go next and what to press.]]

local function extractJson(s)
  if type(s) ~= "string" then return nil end
  local i, j = string.find(s, "{"), nil
  for k = #s, 1, -1 do if string.sub(s, k, k) == "}" then j = k; break end end
  if not i or not j or j < i then return nil end
  local ok, v = pcall(function() return HttpService:JSONDecode(string.sub(s, i, j)) end)
  return ok and v or nil
end
local function httpPost(url, headers, bodyTable)
  if not _request then return nil end
  local ok, res = pcall(_request, { Url = url, Method = "POST", Headers = headers, Body = HttpService:JSONEncode(bodyTable) })
  if not ok or not res then return nil end
  return res.Body or res.body
end
local function askClaude(snap)
  local model = AI_MODEL ~= "" and AI_MODEL or "claude-opus-5-5"
  local raw = httpPost("https://api.anthropic.com/v1/messages",
    { ["content-type"] = "application/json", ["x-api-key"] = AI_KEY, ["anthropic-version"] = "2023-06-01" },
    { model = model, max_tokens = 400, system = SYS, messages = { { role = "user", content = HttpService:JSONEncode(snap) } } })
  if not raw then return nil end
  local ok, data = pcall(function() return HttpService:JSONDecode(raw) end); if not ok then return nil end
  local text = data and data.content and data.content[1] and data.content[1].text
  if not text and data and data.error then log("Claude error:", data.error.message or "?") end
  return extractJson(text)
end
local function askOpenAI(snap)
  local model = AI_MODEL ~= "" and AI_MODEL or "gpt-4o-mini"
  local raw = httpPost("https://api.openai.com/v1/chat/completions",
    { ["content-type"] = "application/json", ["Authorization"] = "Bearer " .. AI_KEY },
    { model = model, response_format = { type = "json_object" },
      messages = { { role = "system", content = SYS }, { role = "user", content = HttpService:JSONEncode(snap) } } })
  if not raw then return nil end
  local ok, data = pcall(function() return HttpService:JSONDecode(raw) end); if not ok then return nil end
  local text = data and data.choices and data.choices[1] and data.choices[1].message and data.choices[1].message.content
  if not text and data and data.error then log("OpenAI error:", data.error.message or "?") end
  return extractJson(text)
end
local function thinkLLM()
  local snap = snapshot()
  -- mark checkpoints we've physically reached so the AI knows progress
  local _, _, hrp = parts()
  if hrp then for _, c in ipairs(snap.checkpoints) do if c.pos and not c.done then
    if (Vector3.new(c.pos.x, c.pos.y, c.pos.z) - hrp.Position).Magnitude < REACH then c.done = true end
  end end end
  local out = (AI_PROVIDER == "claude" and askClaude(snap)) or (AI_PROVIDER == "openai" and askOpenAI(snap)) or nil
  if not out then return false end
  if type(out.actions) == "table" then for _, a in ipairs(out.actions) do pcall(doAction, a) end end
  if type(out.say) == "string" and out.say ~= "" then say(out.say) end
  return true
end

-- ======================= HEURISTIC AUTOPILOT (no key) =======================
local function nearestCheckpoint()
  local _, _, hrp = parts(); if not hrp then return nil end
  local best, bestD = nil, math.huge
  for _, d in ipairs(workspace:GetDescendants()) do
    if d:IsA("BasePart") and matchesAny(d.Name, CP_WORDS) and not visited[d:GetFullName()] then
      local dd = (d.Position - hrp.Position).Magnitude
      if dd < bestD and dd < SCAN_RANGE then best, bestD = d, dd end
    end
  end
  return best, bestD
end
local function thinkHeuristic()
  local _, hum, hrp = parts(); if not hum or not hrp then return end
  local cp, d = nearestCheckpoint()
  if cp then
    if d < REACH then visited[cp:GetFullName()] = true; log("reached", cp.Name)
      if matchesAny(cp.Name, { "finish", "end", "win", "goal" }) then log("FINISHED 🎉") end
    else task.spawn(pathTo, cp.Position); return end
  end
  local p = nearestByClass("ProximityPrompt", true, ""); if p then promptByMatch(""); return end
  local pg = LP:FindFirstChild("PlayerGui")
  if pg then for _, b in ipairs(pg:GetDescendants()) do
    if (b:IsA("TextButton") or b:IsA("ImageButton")) and b.Visible then
      local label = (b:IsA("TextButton") and b.Text ~= "" and b.Text) or b.Name
      if matchesAny(label, BTN_WORDS) then clickButton(b); return end
    end
  end end
  doAction({ type = "wander" })
end

-- ---- control via your own chat ----
local running = AUTOSTART
pcall(function() LP.Chatted:Connect(function(msg)
  msg = string.lower(msg)
  if msg == "stop" then running = false; target = nil; log("stopped")
  elseif msg == "go" or msg == "play" or msg == "start" then running = true; log("playing")
  elseif msg == "reset" then visited = {}; log("checkpoints reset") end
end) end)

-- ---- pick the brain ----
local useLLM = (AI_PROVIDER == "claude" or AI_PROVIDER == "openai") and AI_KEY ~= ""
if useLLM and not _request then
  log("AI key set but this executor has no HTTP request function — falling back to heuristic autopilot.")
  useLLM = false
end
log(useLLM and ("REAL AI brain: " .. AI_PROVIDER) or "heuristic autopilot (no API key — set getgenv().AI_KEY for a real AI brain)")

-- ---- main loops ----
refreshFilter()
RunService.Heartbeat:Connect(function() pcall(navigate) end)
task.spawn(function() while true do pcall(refreshFilter) task.wait(2) end end)
task.spawn(function()
  while true do
    if running then
      if useLLM then if not thinkLLM() then pcall(thinkHeuristic) end  -- fall back if a call fails
      else pcall(thinkHeuristic) end
    end
    task.wait(THINK_STEP)
  end
end)

log("running. Chat 'stop' to pause, 'go' to resume, 'reset' to re-run checkpoints.")
