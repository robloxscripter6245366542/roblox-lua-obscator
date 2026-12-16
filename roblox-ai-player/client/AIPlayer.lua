-- AIPlayer.lua — the loadstring you run in your executor. NO in-game UI.
--
--   loadstring(game:HttpGet("<raw url of this file>"))()
--
-- An AI that actually plays Roblox with you. It perceives the world (raycasts,
-- gaps, checkpoints, prompts, health), has fast local reflexes (auto-jump over
-- obstacles/gaps, stuck recovery, obby traversal), and a brain in the connector
-- (Claude / ChatGPT) that plans and talks. You just chat in game.
--
-- Run on TWO accounts in the same server, same ROOM:
--   * ROLE = "human" on your main account
--   * ROLE = "ai"    on a second account (the brain drives it)
--
-- ToS note: automating a second account with an executor breaks Roblox's rules
-- and can get both accounts banned. Use at your own risk.

--========================== CONFIG ==========================--
local CONNECTOR_URL = "ws://127.0.0.1:8080/ws" -- ws://host:port/ws OR http://host:port (auto HTTP fallback)
local ROOM          = "myroom"
local ROLE          = "ai"                      -- "ai" on the bot, "human" on you
local AI_NAME       = "Buddy"
-- SELF_URL: the raw URL you loadstring this file from. Set it so the AI survives
-- TELEPORTS — when a game redirects you to another place/experience it re-injects
-- itself there and rejoins the SAME room, so it keeps playing without you. Leave
-- "" only if your executor auto-re-runs scripts on teleport.
local SELF_URL      = ""
--============================================================--

local Players = game:GetService("Players")
local RunService = game:GetService("RunService")
local HttpService = game:GetService("HttpService")
local Pathfinding = game:GetService("PathfindingService")
local ReplicatedStorage = game:GetService("ReplicatedStorage")
local TextChatService = game:GetService("TextChatService")

local LP = Players.LocalPlayer
local function log(...) print("[AIPlayer]", ...) end
local sendRaw = function(_) end -- set by the transport once connected

-- ===================== EXECUTOR CAPABILITY LAYER =====================
-- Works across the whole UNC range: high-UNC executors expose everything,
-- low-UNC ones expose almost nothing. We resolve each function from wherever
-- it lives (getgenv, the script env, or a raw global), across naming variants,
-- and degrade gracefully when something is missing.
local genv = (type(getgenv) == "function" and getgenv()) or nil
local fenv = (type(getfenv) == "function" and getfenv()) or nil

local function lookup(name)
  local ok, v
  if genv then ok, v = pcall(function() return genv[name] end); if ok and v ~= nil then return v end end
  if fenv then ok, v = pcall(function() return fenv[name] end); if ok and v ~= nil then return v end end
  ok, v = pcall(function() return (getfenv and getfenv(0) or _G)[name] end); if ok and v ~= nil then return v end
  ok, v = pcall(function() return _G[name] end); if ok and v ~= nil then return v end
  return nil
end

-- resolve(...) -> first global that exists under any of the given alias names
local function resolve(...)
  for _, name in ipairs({ ... }) do local v = lookup(name); if v ~= nil then return v end end
  return nil
end

-- executor helpers (all optional; every call site is guarded)
local _firetouch  = resolve("firetouchinterest", "fireTouchInterest")
local _firesignal = resolve("firesignal", "fireSignal")
local _getconns   = resolve("getconnections", "get_signal_cons", "getConnections")
local _fireprompt = resolve("fireproximityprompt", "fireProximityPrompt")
local _fireclick  = resolve("fireclickdetector", "fireClickDetector")
local _loadstring = resolve("loadstring")                       -- some low-UNC lack it
local VIM = (function() local ok, v = pcall(function() return game:GetService("VirtualInputManager") end) return ok and v or nil end)()

-- HTTP request fn (POST-capable), across every executor dialect
local _syn    = resolve("syn")
local _http   = resolve("http")
local _fluxus = resolve("fluxus")
local _request = resolve("request", "http_request", "httprequest", "httpRequest")
  or (_syn and _syn.request) or (_http and _http.request) or (_fluxus and _fluxus.request)

-- WebSocket connect fn, across every executor dialect
local function wsConnect()
  local w = resolve("WebSocket", "websocket", "Websocket")
  if type(w) == "table" and type(w.connect) == "function" then return w.connect end
  if _syn and _syn.websocket and _syn.websocket.connect then return _syn.websocket.connect end
  local lc = resolve("lua_websocket"); if type(lc) == "table" and lc.connect then return lc.connect end
  return nil
end

-- queue a script to re-run after a teleport (so the AI survives redirects to
-- another place / experience). Named differently across executors.
local _queueteleport = resolve("queue_on_teleport", "queueonteleport")
  or (_syn and _syn.queue_on_teleport) or (_fluxus and _fluxus.queue_on_teleport)

-- worst-case GET-only transport (truly minimal executors): HttpGet/HttpGetAsync
local _httpget = (function()
  local ok = pcall(function() return game.HttpGetAsync end)
  if ok then return function(u) return game:HttpGetAsync(u) end end
  local ok2 = pcall(function() return game.HttpGet end)
  if ok2 then return function(u) return game:HttpGet(u) end end
  return nil
end)()

-- what this executor can do — logged for you and sent to the brain so it won't
-- ask for actions this executor physically can't perform
local CAPS = {
  ws = wsConnect() ~= nil,
  httpPost = _request ~= nil,
  httpGet = _httpget ~= nil,
  touch = _firetouch ~= nil,
  clickGui = (_firesignal ~= nil) or (_getconns ~= nil) or (VIM ~= nil),
  fireSignal = (_firesignal ~= nil) or (_getconns ~= nil),
  prompt = _fireprompt ~= nil,
  clickDetector = _fireclick ~= nil,
  loadstring = _loadstring ~= nil,
  vim = VIM ~= nil,
  queueTeleport = _queueteleport ~= nil,
}

--========================== CHARACTER ==========================--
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

--========================== MOVEMENT + REFLEXES ==========================--
local target = nil         -- Vector3 we walk toward (or nil)
local targetPlayer = nil   -- player name to follow
local followDist = 6
local lastJump, lastStrafe, stuckSince, lastProgress, lastDistToTarget = 0, 0, 0, 0, math.huge
local stuck = false

-- look ahead for an obstacle or a gap so we can jump in time
local function senseAhead()
  local _, _, hrp = parts()
  if not hrp then return nil end
  local look = hrp.CFrame.LookVector
  local flatLook = Vector3.new(look.X, 0, look.Z)
  if flatLook.Magnitude < 0.05 then return { obstacle = false, gap = false } end
  flatLook = flatLook.Unit
  local origin = hrp.Position
  local obstacle = workspace:Raycast(origin - Vector3.new(0, 1.5, 0), flatLook * 4.5, rayParams)
  -- gap: no floor a few studs ahead
  local aheadDown = workspace:Raycast(origin + flatLook * 5 + Vector3.new(0, 1, 0), Vector3.new(0, -14, 0), rayParams)
  return { obstacle = obstacle ~= nil, gap = aheadDown == nil, flatLook = flatLook }
end

local function grounded(hum)
  return hum and hum.FloorMaterial ~= Enum.Material.Air
end

local function doJump(hum)
  if os.clock() - lastJump > 0.5 then hum.Jump = true lastJump = os.clock() end
end

-- the per-frame controller: walk toward target with reflexes
local function navigate()
  local _, hum, hrp = parts()
  if not hum or not hrp or hum.Health <= 0 then return end

  if targetPlayer then
    local p = Players:FindFirstChild(targetPlayer)
    local ohrp = p and p.Character and p.Character:FindFirstChild("HumanoidRootPart")
    if ohrp then target = ohrp.Position end
  end
  if not target then return end

  local here = Vector3.new(hrp.Position.X, 0, hrp.Position.Z)
  local goal = Vector3.new(target.X, 0, target.Z)
  local dist = (here - goal).Magnitude

  -- arrived?
  if targetPlayer then
    if dist <= followDist then return end
  elseif dist < 3.5 then
    target = nil
    stuckSince = 0
    sendRaw({ type = "event", event = "reachedTarget" })
    return
  end

  hum:MoveTo(Vector3.new(target.X, hrp.Position.Y, target.Z))

  -- reflex: jump over obstacles and gaps while grounded
  if grounded(hum) then
    local s = senseAhead()
    if s and (s.obstacle or s.gap) then doJump(hum) end
  end

  -- stuck detection + recovery
  if dist < lastDistToTarget - 0.25 then
    lastProgress = os.clock()
    stuck = false
  elseif os.clock() - lastProgress > 1.2 then
    stuck = true
    if grounded(hum) then doJump(hum) end
    -- strafe sideways to get around whatever's blocking
    if os.clock() - lastStrafe > 0.8 then
      lastStrafe = os.clock()
      local side = (os.clock() % 1.6 < 0.8) and 1 or -1
      local right = hrp.CFrame.RightVector * (6 * side)
      hum:MoveTo(hrp.Position + right)
    end
  end
  lastDistToTarget = dist
end

-- pathfind for one-shot moveTo over complex terrain (best-effort; falls back)
local function pathTo(dest)
  local _, hum, hrp = parts()
  if not hum or not hrp then return end
  local ok, path = pcall(function()
    local p = Pathfinding:CreatePath({ AgentCanJump = true, AgentRadius = 2, AgentHeight = 5, WaypointSpacing = 4 })
    p:ComputeAsync(hrp.Position, dest)
    return p
  end)
  if ok and path and path.Status == Enum.PathStatus.Success then
    targetPlayer = nil
    for _, wp in ipairs(path:GetWaypoints()) do
      if wp.Action == Enum.PathWaypointAction.Jump then hum.Jump = true end
      target = wp.Position
      local t0 = os.clock()
      repeat task.wait(0.1) local _, _, h = parts()
      until not h or (Vector3.new(h.Position.X,0,h.Position.Z) - Vector3.new(wp.Position.X,0,wp.Position.Z)).Magnitude < 5 or os.clock() - t0 > 4
    end
    target = nil
  else
    targetPlayer = nil
    target = dest
  end
end

--========================== INTERACTION ==========================--
local function say(text)
  if not text or text == "" then return end
  pcall(function()
    if TextChatService.ChatVersion == Enum.ChatVersion.TextChatService then
      local ch = TextChatService:FindFirstChild("TextChannels")
      ch = ch and ch:FindFirstChild("RBXGeneral")
      if ch then ch:SendAsync(text) end
    else
      local ev = ReplicatedStorage:FindFirstChild("DefaultChatSystemChatEvents")
      ev = ev and ev:FindFirstChild("SayMessageRequest")
      if ev then ev:FireServer(text, "All") end
    end
  end)
end

local function nearestMatch(className, matchStr, isA)
  matchStr = string.lower(matchStr or "")
  local _, _, hrp = parts()
  local best, bestD = nil, math.huge
  for _, d in ipairs(workspace:GetDescendants()) do
    local ok = isA and d:IsA(className) or d.ClassName == className
    if ok then
      local nm = string.lower(d.Name)
      if matchStr == "" or string.find(nm, matchStr, 1, true) then
        local ref = d:IsA("BasePart") and d or (d.Parent and d.Parent:IsA("BasePart") and d.Parent) or nil
        local dd = (hrp and ref) and (ref.Position - hrp.Position).Magnitude or 0
        if dd < bestD then best, bestD = d, dd end
      end
    end
  end
  return best
end

local function touchPart(matchStr)
  local part = nearestMatch("BasePart", matchStr, true)
  local _, _, hrp = parts()
  if not part or not hrp then return end
  if _firetouch then
    pcall(function() _firetouch(hrp, part, 0); task.wait(0.05); _firetouch(hrp, part, 1) end)
  else
    task.spawn(pathTo, part.Position)
  end
end

local function findButton(matchStr)
  matchStr = string.lower(matchStr or "")
  local pg = LP:FindFirstChild("PlayerGui")
  if not pg then return nil end
  for _, d in ipairs(pg:GetDescendants()) do
    if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
      local name = string.lower(d.Name)
      local txt = d:IsA("TextButton") and string.lower(d.Text) or ""
      if string.find(name, matchStr, 1, true) or (txt ~= "" and string.find(txt, matchStr, 1, true)) then return d end
    end
  end
  return nil
end

local function clickButton(matchStr)
  local btn = findButton(matchStr)
  if not btn then return end
  if _firesignal then
    pcall(function() _firesignal(btn.MouseButton1Click) end)
    pcall(function() _firesignal(btn.Activated) end)
    return
  end
  if _getconns then
    local ok = pcall(function() for _, c in ipairs(_getconns(btn.MouseButton1Click)) do c:Fire() end end)
    if ok then return end
  end
  if VIM then
    local pos, size = btn.AbsolutePosition, btn.AbsoluteSize
    local x, y = pos.X + size.X / 2, pos.Y + size.Y / 2 + 36
    pcall(function()
      VIM:SendMouseButtonEvent(x, y, 0, true, game, 0); task.wait(0.05)
      VIM:SendMouseButtonEvent(x, y, 0, false, game, 0)
    end)
  end
end

local function fireRemote(matchStr, args)
  matchStr = string.lower(matchStr or "")
  for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
    if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) and string.find(string.lower(d.Name), matchStr, 1, true) then
      pcall(function()
        if d:IsA("RemoteEvent") then d:FireServer(table.unpack(args or {})) else d:InvokeServer(table.unpack(args or {})) end
      end)
      return
    end
  end
end

-- buy/purchase an in-game item. Tries, in order: a GUI button whose text/name
-- matches the item; a "buy/purchase/confirm" button if the item name misses;
-- and a buy/purchase RemoteEvent (item name passed as the arg). In-game economy
-- only — this never prompts a real Robux (MarketplaceService) purchase.
local function buyItem(matchStr)
  local btn = matchStr and matchStr ~= "" and findButton(matchStr) or nil
  if not btn then
    for _, w in ipairs({ "buy", "purchase", "confirm", "equip", "redeem" }) do
      btn = findButton(w); if btn then break end
    end
  end
  if btn then clickButton(btn:IsA("TextButton") and btn.Text ~= "" and btn.Text or btn.Name); return end
  -- no button found: try a purchase remote, passing the item name along
  for _, name in ipairs({ matchStr, "buy", "purchase", "shop" }) do
    if name and name ~= "" then
      for _, d in ipairs(ReplicatedStorage:GetDescendants()) do
        if (d:IsA("RemoteEvent") or d:IsA("RemoteFunction")) then
          local ln = string.lower(d.Name)
          if string.find(ln, "buy", 1, true) or string.find(ln, "purchase", 1, true) then
            pcall(function()
              if d:IsA("RemoteEvent") then d:FireServer(matchStr) else d:InvokeServer(matchStr) end
            end)
            return
          end
        end
      end
    end
  end
end

local function useProximityPrompt(matchStr)
  local prompt = nearestMatch("ProximityPrompt", matchStr, true)
  if not prompt then return end
  if _fireprompt then pcall(_fireprompt, prompt, 0)
  else local pp = prompt.Parent if pp and pp:IsA("BasePart") then task.spawn(pathTo, pp.Position) end end
end

local function useClickDetector(matchStr)
  local cd = nearestMatch("ClickDetector", matchStr, true)
  if not cd then return end
  if _fireclick then pcall(_fireclick, cd, 1)
  else local pp = cd.Parent if pp and pp:IsA("BasePart") then task.spawn(pathTo, pp.Position) end end
end

local function sitOn(matchStr)
  local seat = nearestMatch("Seat", matchStr, true) or nearestMatch("VehicleSeat", matchStr, true)
  if seat then task.spawn(pathTo, seat.Position) end
end

-- run a script the brain wrote, in the executor, and report the result back
local function runGenScript(code, id)
  if type(code) ~= "string" or code == "" then return end
  if type(_loadstring) ~= "function" then
    sendRaw({ type = "scriptResult", id = id, ok = false, err = "no loadstring in this executor" }) return
  end
  local chunk, compileErr = _loadstring(code)
  if not chunk then sendRaw({ type = "scriptResult", id = id, ok = false, err = "compile: " .. tostring(compileErr) }) return end
  task.spawn(function()
    local ok, err = pcall(chunk)
    sendRaw({ type = "scriptResult", id = id, ok = ok, err = ok and nil or tostring(err) })
    log(ok and ("script #" .. tostring(id) .. " ran ok") or ("script #" .. tostring(id) .. " errored: " .. tostring(err)))
  end)
end

local function execute(a)
  if type(a) ~= "table" or not a.type then return end
  local t = a.type
  if t == "chat" then say(a.text)
  elseif t == "runScript" then runGenScript(a.code, a.id)
  elseif t == "jump" then local _, hum = parts() if hum then hum.Jump = true end
  elseif t == "stop" then target = nil targetPlayer = nil
  elseif t == "moveTo" then task.spawn(pathTo, Vector3.new(a.x, a.y, a.z))
  elseif t == "follow" then targetPlayer = a.target or targetPlayer followDist = a.distance or followDist
  elseif t == "touch" then touchPart(a.match)
  elseif t == "clickGui" then clickButton(a.match)
  elseif t == "buy" then buyItem(a.match)
  elseif t == "fireRemote" then fireRemote(a.match, a.args)
  elseif t == "prompt" then useProximityPrompt(a.match)
  elseif t == "click" then useClickDetector(a.match)
  elseif t == "sit" then sitOn(a.match)
  elseif t == "respawn" then local _, hum = parts() if hum then hum.Health = 0 end
  end
end

--========================== PERCEPTION ==========================--
local lastHeavy, cache = 0, {}
local function round(n) return n and math.floor(n * 10) / 10 or nil end
local function vec(p) return p and { x = round(p.X), y = round(p.Y), z = round(p.Z) } or nil end

local function gatherState()
  local _, hum, hrp = parts()
  local st = {}
  if hrp then st.pos = vec(hrp.Position); st.vel = vec(hrp.AssemblyLinearVelocity) end
  if hum then
    st.health = round(hum.Health); st.maxHealth = round(hum.MaxHealth)
    st.grounded = grounded(hum); st.walkSpeed = hum.WalkSpeed; st.sitting = hum.Sit
  end
  st.stuck = stuck
  st.hasTarget = target ~= nil or targetPlayer ~= nil
  st.placeId = game.PlaceId; st.jobId = game.JobId -- so the brain tracks which place it's in
  -- look-ahead
  local s = senseAhead()
  if s then st.ahead = { obstacle = s.obstacle, gap = s.gap } end

  -- nearby players
  local pl = {}
  for _, p in ipairs(Players:GetPlayers()) do
    local ph = p ~= LP and p.Character and p.Character:FindFirstChild("HumanoidRootPart")
    if ph and hrp then pl[#pl + 1] = { name = p.Name, dist = math.floor((ph.Position - hrp.Position).Magnitude), pos = vec(ph.Position) } end
  end
  st.players = pl

  -- leaderstats (score / goals)
  local ls = LP:FindFirstChild("leaderstats")
  if ls then local t = {} for _, v in ipairs(ls:GetChildren()) do t[v.Name] = tostring(v.Value) end st.stats = t end

  -- heavy world scan at most every 1.5s
  if tick() - lastHeavy > 1.5 and hrp then
    lastHeavy = tick()
    local parts_, prompts, clicks, seats, checkpoints = {}, {}, {}, {}, {}
    local seen = {}
    for _, d in ipairs(workspace:GetDescendants()) do
      local ref = d:IsA("BasePart") and d or (d.Parent and d.Parent:IsA("BasePart") and d.Parent) or nil
      local within = ref and (ref.Position - hrp.Position).Magnitude < 90
      if d:IsA("BasePart") and within and d.Name ~= "" and not seen[d.Name] then
        seen[d.Name] = true; if #parts_ < 25 then parts_[#parts_ + 1] = d.Name end
        local lname = string.lower(d.Name)
        if (string.find(lname, "checkpoint") or string.find(lname, "stage") or string.find(lname, "finish") or string.find(lname, "end") or string.find(lname, "goal")) and #checkpoints < 10 then
          checkpoints[#checkpoints + 1] = { name = d.Name, pos = vec(d.Position) }
        end
      elseif d:IsA("ProximityPrompt") and within and #prompts < 12 then
        prompts[#prompts + 1] = { text = d.ObjectText ~= "" and d.ObjectText or d.Name, action = d.ActionText }
      elseif d:IsA("ClickDetector") and within and #clicks < 12 then
        clicks[#clicks + 1] = (d.Parent and d.Parent.Name) or "click"
      elseif (d:IsA("Seat") or d:IsA("VehicleSeat")) and within and #seats < 8 then
        seats[#seats + 1] = d.Name
      end
    end
    local btns, pg = {}, LP:FindFirstChild("PlayerGui")
    if pg then for _, d in ipairs(pg:GetDescendants()) do
      if (d:IsA("TextButton") or d:IsA("ImageButton")) and d.Visible then
        btns[#btns + 1] = (d:IsA("TextButton") and d.Text ~= "" and d.Text) or d.Name
        if #btns >= 25 then break end
      end
    end end
    cache = { parts = parts_, prompts = prompts, clicks = clicks, seats = seats, checkpoints = checkpoints, buttons = btns }
  end
  st.parts = cache.parts; st.prompts = cache.prompts; st.clicks = cache.clicks
  st.seats = cache.seats; st.checkpoints = cache.checkpoints; st.buttons = cache.buttons
  return st
end

--========================== TRANSPORT ==========================--
local isWS = string.sub(CONNECTOR_URL, 1, 3) == "ws:" or string.sub(CONNECTOR_URL, 1, 4) == "wss:"
local sessionId = nil

local function onServerMessage(obj)
  if type(obj) ~= "table" then return end
  if obj.type == "welcome" then
    sessionId = obj.sessionId
    log("connected as", ROLE, "room", ROOM, obj.paired and ("· paired with " .. obj.paired) or "· waiting for partner")
  elseif obj.type == "act" then
    for _, a in ipairs(obj.actions or {}) do pcall(execute, a) end
  end
end

-- chat relay (AI hears the room and forwards it to the brain)
local function hookChat()
  if ROLE ~= "ai" then return end
  local function relay(from, text)
    if not text or text == "" or from == LP.Name then return end
    sendRaw({ type = "chat", from = from, text = text })
  end
  pcall(function()
    if TextChatService.ChatVersion == Enum.ChatVersion.TextChatService then
      TextChatService.MessageReceived:Connect(function(m)
        local from = "someone"
        if m.TextSource then local p = Players:GetPlayerByUserId(m.TextSource.UserId) if p then from = p.Name end end
        relay(from, m.Text)
      end)
    end
  end)
  local function hookPlayer(p) p.Chatted:Connect(function(msg) relay(p.Name, msg) end) end
  for _, p in ipairs(Players:GetPlayers()) do if p ~= LP then pcall(hookPlayer, p) end end
  Players.PlayerAdded:Connect(function(p) pcall(hookPlayer, p) end)
end

-- report death so the brain can react / retry
local function hookDeath()
  local function hook(char)
    local hum = char:FindFirstChildOfClass("Humanoid") or char:WaitForChild("Humanoid", 5)
    if hum then hum.Died:Connect(function() sendRaw({ type = "event", event = "died" }) end) end
  end
  if LP.Character then pcall(hook, LP.Character) end
  LP.CharacterAdded:Connect(function(c) pcall(hook, c) end)
end

-- survive TELEPORTS: when the game redirects the bot to another place/experience,
-- re-inject this script there so it reconnects to the SAME room and keeps playing.
local function teleportLoader()
  -- the exact code to run after arriving in the new place
  if SELF_URL ~= "" then
    return "loadstring(game:HttpGet('" .. SELF_URL .. "'))()"
  end
  return nil
end

local function queueSelfForTeleport()
  if not _queueteleport then return false end
  local code = teleportLoader()
  if not code then return false end
  local ok = pcall(_queueteleport, code)
  return ok
end

local function hookTeleport()
  -- queue now so it's registered before any teleport fires
  local armed = queueSelfForTeleport()
  -- tell the brain a teleport is happening (and re-arm, in case it clears on use)
  pcall(function()
    LP.OnTeleport:Connect(function(state)
      if state == Enum.TeleportState.Started or state == Enum.TeleportState.InProgress then
        pcall(sendRaw, { type = "event", event = "teleport", info = { to = nil, from = game.PlaceId } })
        queueSelfForTeleport()
      elseif state == Enum.TeleportState.Failed then
        pcall(sendRaw, { type = "event", event = "teleportFailed" })
      end
    end)
  end)
  if armed then log("teleport persistence armed (will rejoin room after redirects)")
  elseif _queueteleport and SELF_URL == "" then log("teleport: set SELF_URL to survive redirects (executor supports it)")
  elseif not _queueteleport then log("teleport: this executor can't re-inject after redirects (no queue_on_teleport)") end
end

-- WebSocket transport with auto-reconnect
local function startWS()
  local connect = wsConnect()
  if not connect then return false end
  local function open()
    local ok, ws = pcall(connect, CONNECTOR_URL)
    if not ok or not ws then log("WebSocket connect failed:", tostring(ws)); return false end
    sendRaw = function(obj) pcall(function() ws:Send(HttpService:JSONEncode(obj)) end) end
    -- OnMessage / OnClose signal names vary a little between executors; guard both.
    pcall(function() (ws.OnMessage or ws.onMessage):Connect(function(data)
      local ok2, obj = pcall(function() return HttpService:JSONDecode(data) end)
      if ok2 then onServerMessage(obj) end
    end) end)
    pcall(function() (ws.OnClose or ws.onClose):Connect(function()
      log("socket closed — reconnecting in 3s")
      sendRaw = function(_) end
      task.wait(3)
      if not open() then log("reconnect failed") end
    end) end)
    ws:Send(HttpService:JSONEncode({ type = "hello", role = ROLE, room = ROOM, username = LP.Name, placeId = game.PlaceId, caps = CAPS }))
    return true
  end
  return open()
end

-- shared: the http(s) base URL (derived from CONNECTOR_URL, ws:// -> http://)
local function httpBase()
  local base = CONNECTOR_URL
  if isWS then base = (string.sub(base, 1, 4) == "wss:" and "https" or "http") .. string.sub(base, string.find(base, ":")) end
  return (base:gsub("/ws$", ""):gsub("/$", ""))
end

-- POST transport (executors with request / http_request / syn.request / fluxus.request)
local function httpReq(method, path, bodyTable)
  if not _request then return nil end
  local ok, res = pcall(_request, { Url = httpBase() .. path, Method = method, Headers = { ["Content-Type"] = "application/json" }, Body = bodyTable and HttpService:JSONEncode(bodyTable) or nil })
  if not ok or not res then return nil end
  local b = res.Body or res.body
  if b then local okj, j = pcall(function() return HttpService:JSONDecode(b) end) if okj then return j end end
  return nil
end

-- GET-only transport primitive: body JSON is URL-encoded into a ?b= query param
-- so even executors that ONLY expose HttpGet/HttpGetAsync can talk to the server
local function httpGet(path, bodyTable)
  if not _httpget then return nil end
  local url = httpBase() .. path
  if bodyTable then url = url .. "?b=" .. HttpService:UrlEncode(HttpService:JSONEncode(bodyTable)) end
  local ok, body = pcall(_httpget, url)
  if not ok or type(body) ~= "string" then return nil end
  local okj, j = pcall(function() return HttpService:JSONDecode(body) end)
  return okj and j or nil
end

local chatQueue, outEvents = {}, {}
-- one poll loop shared by both HTTP transports; `send` is the request primitive
local function runHttpLoop(send, label)
  local join = send("/join", { role = ROLE, room = ROOM, username = LP.Name, placeId = game.PlaceId, caps = CAPS })
  if not join or not join.sessionId then log("HTTP join failed (" .. label .. ") — check CONNECTOR_URL / executor http support"); return false end
  sessionId = join.sessionId
  log("connected (" .. label .. ") as", ROLE, "room", ROOM, join.paired and ("· paired with " .. join.paired) or "")
  sendRaw = function(obj)
    if obj.type == "chat" then chatQueue[#chatQueue + 1] = { from = obj.from, text = obj.text }
    else outEvents[#outEvents + 1] = obj end
  end
  task.spawn(function()
    while sessionId do
      local body = { sessionId = sessionId, username = LP.Name, state = gatherState() }
      if #chatQueue > 0 then body.chat = chatQueue chatQueue = {} end
      if #outEvents > 0 then body.events = outEvents outEvents = {} end
      local res = send("/poll", body)
      if res and res.messages then for _, m in ipairs(res.messages) do onServerMessage(m) end end
      task.wait(0.4)
    end
  end)
  return true
end

local function startHTTP()      -- POST (preferred when available)
  return runHttpLoop(function(path, body) return httpReq("POST", path, body) end, "http")
end
local function startHTTPGet()   -- GET-only (lowest common denominator)
  return runHttpLoop(function(path, body) return httpGet(path, body) end, "http-get")
end

--========================== MAIN ==========================--
-- capability summary so you can see what your executor supports
do
  local on = {}
  for k, v in pairs(CAPS) do if v then on[#on + 1] = k end end
  table.sort(on)
  log("executor caps:", table.concat(on, ", "))
  if not CAPS.ws and not CAPS.httpPost and not CAPS.httpGet then
    log("WARNING: no WebSocket, no request(), no HttpGet — this executor cannot reach the connector.")
  end
end

-- Connect using the best transport this executor supports, degrading down to a
-- GET-only loop for the lowest-UNC executors.
local transport = nil
if isWS and startWS() then transport = "ws"
elseif startHTTP() then transport = "http"
elseif startHTTPGet() then transport = "http-get"
end
if not transport then log("could not connect to connector at " .. CONNECTOR_URL); return end

hookChat()
hookDeath()
hookTeleport()

RunService.Heartbeat:Connect(function() pcall(navigate) end)
task.spawn(function() while true do pcall(refreshFilter) task.wait(2) end end)

-- long-stuck event (so the brain can replan a route)
task.spawn(function()
  while true do
    task.wait(2.5)
    if stuck and (target or targetPlayer) then sendRaw({ type = "event", event = "stuck" }) end
  end
end)

-- state uplink (WebSocket only; both HTTP loops send state in their poll)
if transport == "ws" then
  task.spawn(function()
    while true do
      if sessionId and sendRaw then sendRaw({ type = "state", username = LP.Name, state = gatherState() }) end
      task.wait(0.5)
    end
  end)
end

log("running. Role=" .. ROLE .. "  Room=" .. ROOM .. "  — chat in game to talk; try 'play', 'win', 'explore', 'follow me'.")
