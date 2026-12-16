-- AIPlayerSolo.lua — a SELF-CONTAINED Roblox obby autopilot.
--
--   loadstring(game:HttpGet("<raw url of this file>"))()
--   -- or just paste this whole file into your executor and Execute.
--
-- No connector, no server, no API key, no internet. The "brain" runs inside
-- this script: it perceives the world (checkpoints, gaps, prompts, buttons),
-- walks the course in order, auto-jumps obstacles and gaps, recovers when
-- stuck, pokes ProximityPrompts, presses Play/Start buttons, and wanders when
-- there's nothing obvious — all client-side on your own character.
--
-- ToS note: executors + automation break Roblox's rules and can get you banned.
-- Use at your own risk.

--========================== CONFIG ==========================--
local AUTOSTART   = true      -- start playing immediately
local STEP        = 1.4       -- seconds between autopilot decisions
local REACH       = 8         -- studs: "arrived" at a checkpoint
local SCAN_RANGE  = 120       -- studs: how far to look for things
-- words that mark progress points (case-insensitive, substring match)
local CP_WORDS    = { "checkpoint", "stage", "flag", "finish", "end", "goal", "win", "pad", "kill" }
-- GUI buttons it will auto-press (to start/continue a game)
local BTN_WORDS   = { "play", "start", "begin", "continue", "next", "claim", "spawn", "respawn" }
-- chat these to control it in-game (your own chat): "stop" / "go" / "reset"
--============================================================--

local Players     = game:GetService("Players")
local RunService  = game:GetService("RunService")
local Pathfinding = game:GetService("PathfindingService")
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

local function grounded(hum)
  return hum and hum.FloorMaterial ~= Enum.Material.Air
end

-- look ahead for an obstacle (something in front) or a gap (no floor ahead)
local function senseAhead()
  local _, hum, hrp = parts()
  if not hrp then return nil end
  local look = hrp.CFrame.LookVector
  local flat = Vector3.new(look.X, 0, look.Z)
  if flat.Magnitude < 0.1 then return nil end
  flat = flat.Unit
  local origin = hrp.Position
  local obstacle = workspace:Raycast(origin, flat * 4.5, rayParams)
  local gap = not workspace:Raycast(origin + flat * 5 + Vector3.new(0, 1, 0), Vector3.new(0, -12, 0), rayParams)
  return { obstacle = obstacle ~= nil, gap = gap }
end

local function doJump(hum) if os.clock() - lastJump > 0.6 then hum.Jump = true; lastJump = os.clock() end end

local function navigate()
  local _, hum, hrp = parts()
  if not hum or not hrp or not target then return end
  hum:MoveTo(target)
  local dist = (Vector3.new(hrp.Position.X, 0, hrp.Position.Z) - Vector3.new(target.X, 0, target.Z)).Magnitude
  -- reflex: jump obstacles/gaps ahead
  local s = senseAhead()
  if s and (s.obstacle or s.gap) and grounded(hum) then doJump(hum) end
  -- stuck detection + recovery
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
  else
    stuckSince = 0; stuck = false
  end
  lastDist = dist
end

local function pathTo(dest)
  local _, hum, hrp = parts()
  if not hum or not hrp or not dest then return end
  local ok, path = pcall(function()
    local p = Pathfinding:CreatePath({ AgentCanJump = true, AgentRadius = 2, AgentHeight = 5, WaypointSpacing = 4 })
    p:ComputeAsync(hrp.Position, dest)
    return p
  end)
  if ok and path and path.Status == Enum.PathStatus.Success then
    for _, wp in ipairs(path:GetWaypoints()) do
      if wp.Action == Enum.PathWaypointAction.Jump then hum.Jump = true end
      target = wp.Position
      local t0 = os.clock()
      repeat task.wait(0.1) local _, _, h = parts()
      until not h or (Vector3.new(h.Position.X, 0, h.Position.Z) - Vector3.new(wp.Position.X, 0, wp.Position.Z)).Magnitude < 5 or os.clock() - t0 > 4
    end
  else
    target = dest -- no path: walk straight at it and let reflexes handle terrain
  end
end

-- ---- interaction ----
local function matchesAny(name, words)
  name = string.lower(name or "")
  for _, w in ipairs(words) do if string.find(name, w, 1, true) then return true end end
  return false
end

local function nearestPrompt()
  local _, _, hrp = parts(); if not hrp then return nil end
  local best, bestD = nil, math.huge
  for _, d in ipairs(workspace:GetDescendants()) do
    if d:IsA("ProximityPrompt") and d.Enabled then
      local ref = d.Parent and d.Parent:IsA("BasePart") and d.Parent
      if ref then local dd = (ref.Position - hrp.Position).Magnitude if dd < bestD and dd < SCAN_RANGE then best, bestD = d, dd end end
    end
  end
  return best
end

local function pokePrompt(p)
  if not p then return false end
  if _fireprompt then pcall(_fireprompt, p, 0); return true end
  local ref = p.Parent and p.Parent:IsA("BasePart") and p.Parent
  if ref then task.spawn(pathTo, ref.Position) end
  return false
end

local function findPlayButton()
  local pg = LP:FindFirstChild("PlayerGui"); if not pg then return nil end
  for _, d in ipairs(pg:GetDescendants()) do
    if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
      local label = (d:IsA("TextButton") and d.Text ~= "" and d.Text) or d.Name
      if matchesAny(label, BTN_WORDS) then return d end
    end
  end
  return nil
end

local function clickButton(btn)
  if not btn then return end
  if _firesignal then pcall(function() _firesignal(btn.MouseButton1Click) end); pcall(function() _firesignal(btn.Activated) end); return end
  if _getconns then local ok = pcall(function() for _, c in ipairs(_getconns(btn.MouseButton1Click)) do c:Fire() end end) if ok then return end end
  if VIM then
    local pos, size = btn.AbsolutePosition, btn.AbsoluteSize
    local x, y = pos.X + size.X / 2, pos.Y + size.Y / 2 + 36
    pcall(function() VIM:SendMouseButtonEvent(x, y, 0, true, game, 0); task.wait(0.05); VIM:SendMouseButtonEvent(x, y, 0, false, game, 0) end)
  end
end

-- ---- perception: find the course's progress points ----
local visited = {}
local function nearestCheckpoint()
  local _, _, hrp = parts(); if not hrp then return nil end
  local best, bestD = nil, math.huge
  for _, d in ipairs(workspace:GetDescendants()) do
    if d:IsA("BasePart") and d.Name ~= "" and matchesAny(d.Name, CP_WORDS) then
      local key = d:GetFullName()
      if not visited[key] then
        local dd = (d.Position - hrp.Position).Magnitude
        if dd < bestD and dd < SCAN_RANGE then best, bestD = d, dd end
      end
    end
  end
  return best, bestD
end

-- ---- autopilot ----
local running = AUTOSTART
local function autopilotStep()
  if not running then return end
  local _, hum, hrp = parts()
  if not hum or not hrp then return end

  -- 1) progress through checkpoints/stages in order
  local cp, d = nearestCheckpoint()
  if cp then
    if d < REACH then
      visited[cp:GetFullName()] = true
      log("reached", cp.Name)
      if matchesAny(cp.Name, { "finish", "end", "win", "goal" }) then log("FINISHED the course 🎉") end
    else
      task.spawn(pathTo, cp.Position)
      return
    end
  end

  -- 2) poke a nearby ProximityPrompt (doors, pickups, portals)
  local p = nearestPrompt()
  if p then pokePrompt(p); return end

  -- 3) press an obvious Play/Start button
  local b = findPlayButton()
  if b then clickButton(b); return end

  -- 4) nothing obvious — wander to find the next part of the course
  local ang, r = math.random() * math.pi * 2, 18 + math.random() * 24
  target = hrp.Position + Vector3.new(math.cos(ang) * r, 0, math.sin(ang) * r)
  if stuck and grounded(hum) then doJump(hum) end
end

-- ---- control via your own chat: "stop" / "go" / "reset" ----
pcall(function()
  LP.Chatted:Connect(function(msg)
    msg = string.lower(msg)
    if msg == "stop" then running = false; target = nil; log("stopped")
    elseif msg == "go" or msg == "play" or msg == "start" then running = true; log("playing")
    elseif msg == "reset" then visited = {}; log("checkpoints reset") end
  end)
end)

-- ---- main loops ----
refreshFilter()
RunService.Heartbeat:Connect(function() pcall(navigate) end)
task.spawn(function() while true do pcall(refreshFilter) task.wait(2) end end)
task.spawn(function() while true do pcall(autopilotStep) task.wait(STEP) end end)

log("running. It will auto-play the obby. Chat 'stop' to pause, 'go' to resume, 'reset' to re-run checkpoints.")
